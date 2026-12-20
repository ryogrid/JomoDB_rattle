# 05. Build and Test

## 1. Toolchain facts (verified)

- Rattle compiler: `/home/ryo/work/rattle/rattle/build/rattle`
  (on Ryo's machine; the build script takes its path from
  `$RATTLE` with that as the default).
- Standard library crates live under
  `/home/ryo/work/rattle/rattle/library`: `core`, `os`, `access`,
  `global`, `heap`, `alloc`, `std`.
- Source files are `.rt`, **plain rattle** (decision D8): crate
  roots carry `#![targets("x86_64-linux")]`, no
  `#![dialect(Rust)]` anywhere. Contracts
  (`requires`/`ensures`) are written per `01-architecture.md`
  section 8; builds are `--unproved` (contracts compile, are not
  proved, and insert no runtime checks — verified on the target
  toolchain). Plain-rattle facts the build relies on:
  `#[derive(Drop)]` on droppable structs/enums, `Mutex::lock()`
  returns the guard directly, `println!` only in `#[unconfined]`
  functions, arithmetic/indexing unchecked at runtime.
- `std` provides positioned I/O (`FileExt::read_at`/`write_at`),
  `sync_all`, `set_len`, `rename`, directory fsync, threads,
  `Mutex`/`RwLock`/`Condvar`, atomics, `HashMap`, `Instant`.
- Panic is abort; no unwinding. No `mmap`, no process spawning from
  rattle code. FFI would need the image pipeline and is not used.

## 2. Build script

`build.sh` at the repository root builds the **two binary
crates**, each invocation linking the `jomodb` library crate in
(`rattle build` links an executable; there is no library-only
build, so the library is compiled as part of each binary — budget
for std + library recompilation per invocation, measured in
Phase 0). The compiler invocation shape (verified against the
rattle tree) is:

```
rattle build --unproved [-O3] \
  --library-crates core,os,access,global,heap,alloc,std \
  --crate-name NAME --output OUT \
  core=<lib>/core/src/lib.rt \
  os=<lib>/os/src/lib.rt,core \
  access=<lib>/access/src/lib.rt,os,core \
  global=<lib>/global/src/lib.rt,core \
  heap=<lib>/heap/src/lib.rt,access,os,core \
  alloc=<lib>/alloc/src/lib.rt,global,core \
  std=<lib>/std/src/lib.rt,access,alloc,global,heap,os,core \
  <own crates with their dependencies>
```

where `<lib>` is `$RATTLE_LIBRARY` (default
`/home/ryo/work/rattle/rattle/library`). Own crates are declared the
same way, e.g.:

```
  jomodb=crates/jomodb/src/lib.rt,std,core \
  jomodb_cli=crates/jomodb-cli/src/main.rt,jomodb,std,core
```

`build.sh` responsibilities:

- Resolve `RATTLE` and `RATTLE_LIBRARY` from the environment with
  the defaults above; fail with a clear message if the compiler is
  not executable.
- Build `jomodb-cli` and `jomodb-test-helper` (each with `jomodb`
  linked in) into `build/` (`build/jomodb-cli`,
  `build/jomodb-test-helper`). Debug build by default; `./build.sh
  --release` adds `-O3`.
- Be idempotent and quiet on success (print the produced paths).
- No network access, no package fetching: the only inputs are this
  repository and the rattle tree.

There is no Cargo, no CMake, and no CI configuration in scope for
the port itself (adding CI later is a separate decision; the build
script is the single entry point either way).

## 3. Test strategy

Parity is demonstrated by porting the original's test *intent*, in
three layers. Rattle cannot spawn processes, so anything that needs
a second process (crash tests, REPL transcripts, cross-implementation
checks) is driven by shell scripts under `tests/` that invoke the
built binaries (decision D6).

### 3.1 Unit/integration tests inside the library

Expressed as `jomodb-test-helper` subcommands (decision D9),
available from Phase 0 so every phase's unit tests run the same
way; no reliance on `#[test]` support. The helper links the
library crate and may use `#[cfg(test)]`-style internal access
only through a documented test-only surface (see fault injection
below). Coverage, mirroring the original suites:

- **Page format**: cell insert/delete/compact, split page surgery,
  header encode/decode round-trip, checksum verification, high-key
  handling, internal pseudo-cell convention.
- **CRC-32C**: known vectors (`"123456789"` → `0xE3069283`, empty,
  32 zero bytes, 32 `0xFF` bytes).
- **Buffer pool**: Clock eviction order, pin protection,
  `BufferFull` when all frames pinned, dirty write-back under the
  WAL rule (page LSN ordering observable via a mock/spy disk or via
  file contents after forced eviction).
- **Tree**: insert/search/delete/scan over randomized key sets
  against a `HashMap`/sorted-map model, splits at every level,
  move-right correctness, separator posting, scan bounds
  (empty start/end, `start >= end` empty success, over-long bound
  `KeyTooLarge`).
- **Transactions/locking**: S/X compatibility matrix, No-Wait abort
  of the requester, upgrade rule, strictness (locks held to end),
  scan returned-key locking with phantoms possible (assert the
  phantom is *observable*, pinning the accepted gap), `NotFound`
  and validation errors do not abort, split-placement
  `ValueTooLarge` does, finished-Tx errors, `DbClosed` precedence,
  drop-rolls-back, shutdown force-abort of an idle registered Tx.
- **WAL/recovery**: record encode/decode round-trip, torn-tail
  tolerance (truncate WAL at every byte offset of the last record
  and recover), checkpoint-start replay equivalence with full
  replay, per-key undo (including the runtime-aborted-loser
  interleaving that motivated it), exactly-one-file `Corrupt`,
  poisoned Db after injected I/O failure. Fault injection is a
  **test-only hook in the library**: a `#[cfg]`-gated (or
  options-gated, default-off) failure counter in the disk/WAL
  layer that the helper arms to fail the Nth write/sync — chmod
  on an open fd does not stop writes, and there is no internal
  trait to mock, so the hook is designed in from Phase 4 and
  compiled out / inert in the CLI build. It is the one deliberate
  test-only surface; it must not be reachable through the public
  API of a release build.
- **Size limits**: key 1024 ok / 1025 `KeyTooLarge`; value 1978
  always ok; per-operation limit boundary `V = 4026 - K - HK`
  accepted, `+1` rejected, for representative K/HK.

### 3.2 Crash harness (shell-driven)

`tests/crash.sh` drives `jomodb-test-helper` modes:

- `helper write-loop <dbfile> <n>`: commits transactions
  `k<i> = v<i>` in a loop, printing each committed index (flushed)
  to stdout. The script starts it, waits, `kill -9`s it at a random
  point, then runs `helper verify <dbfile>`: every index the writer
  reported committed must be present with the right value; at most
  the in-flight transaction may be missing; no partial/garbage
  entries. Repeat for many iterations and seeds.
- `helper torn-page <dbfile>`: after a clean shutdown with known
  contents, the script corrupts bytes inside a data page (and, in
  separate runs, the meta page and the root page) with `dd`, then
  reopens via the helper and verifies the committed state is
  rebuilt from the WAL. Also: corrupt with an emptied WAL ⇒ open
  must refuse with `Corrupt` (rebuild gate).
- REPL kill test: pipe a script into `jomodb-cli`, `kill -9`
  mid-transaction, restart, verify uncommitted change absent and
  committed data intact (the design-08 acceptance behaviour).

### 3.3 Concurrency stress

`helper stress <dbfile> <threads> <ops>`: N threads, each with its
own `Tx` per operation batch, random put/get/delete/scan over a
shared key space, tolerating `TxAborted` (retry) and asserting:
no lost committed updates for disjoint-key writers, scan results
always sorted and within bounds, final state equals the model of
committed operations for the disjoint-key phase, and no deadlock
(watchdog timeout in the shell script). A second mode hammers a
single hot key to exercise No-Wait aborts and lock-table striping.

### 3.4 REPL transcript tests

`tests/repl.sh` feeds the acceptance session from
`04-api-and-repl.md` section 2 (plus error-path scripts: data
command without `begin`, double `begin`, unknown command, usage
errors, `help` verbatim, banner created vs recovered, validation
error keeping the transaction active) into `jomodb-cli` on a
fresh database and diffs stdout against the expected transcript
verbatim (prompts suppressed with `--no-prompt`; the prompt
is printed by default since `design/07-io-claims.md` Phase 3
removed the `is_terminal` check).

### 3.5 Cross-implementation byte compatibility (D1 evidence)

If the C++ build is available on the test machine (it is, on Ryo's
machine), `tests/compat.sh`:

1. Create a database with the C++ `jomodb-cli`, insert known data,
   shut down cleanly; open with the rattle CLI, verify contents,
   insert more, shut down; reopen with the C++ CLI, verify all.
2. Same, but kill -9 the C++ writer mid-transaction and recover
   with the rattle build (and vice versa).
3. Torn-page rebuild across implementations: corrupt a page in a
   C++-written database, rebuild with the rattle build, verify.

If D1 is decided against byte compatibility, this section is
dropped and the format documents are updated to say so explicitly.

## 4. Running the tests

```
./build.sh            # or ./build.sh --release
./tests/run-all.sh    # unit suite + repl + crash + stress (+ compat if available)
```

`run-all.sh` uses `mktemp -d` scratch space, cleans up after
itself, prints one line per suite with pass/fail, and exits nonzero
on any failure. Crash/stress iteration counts are parameters with
modest defaults (the full soak is opt-in via environment variable),
so the default run finishes in minutes, not hours.

## 5. Review gates

Per the working agreement: design documents and code receive agent
review before commit. Concretely: these design docs are reviewed
before Phase 0; each phase's diff is reviewed before its commit;
the final README claims (parity, compatibility) must match what
the test suites actually demonstrate at that point — no claim
without a suite behind it.
