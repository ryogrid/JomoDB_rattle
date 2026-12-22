# JomoDB_rattle

A port of [JomoDB](https://github.com/ryogrid/JomoDB) — a simple
embedded on-disk key-value store — from C++23 to the
[rattle](https://github.com/ryogrid/rattle) programming language.

JomoDB stores key/value pairs in a single namespace on top of a
concurrent B-link tree whose nodes are 4 KiB pages, managed by a
Clock-eviction buffer pool. All access happens inside transactions
(SS2PL No-Wait: Strong Strict Two-Phase Locking with No-Wait
conflict resolution), and a write-ahead log provides crash
recovery. The database consists of exactly two files: the database
file and its append-only WAL file (`<dbfile>.wal`, never truncated).

## Status

The port is complete and the full test suite passes (see
Tests below). In [`TODO.md`](TODO.md) every item is done:
Tier B (literal brand) phases 0-6 have landed in code and
phase 7 is the final wording and evidence pass recorded
here, in `docs/VERIFICATION.md`, and in
`docs/verification-build-output.txt`, with the exact
boundaries below.

- **Plain rattle with contracts; verification complete for
  the library and the CLI, including the Tier 1 IO claim and
  Tier 2 occupancy ensures.**
  The code is written in plain (non-dialect) rattle with
  `requires`/`ensures` contracts on the public API and internal
  components, and every contract is discharged: the verified
  Bazel build below succeeds with no open goals and no axioms,
  and no function in the library or the CLI is
  `#[unconfined]` — every system call either makes is proved
  to have one of the shapes in the IO claim
  (`design/07-io-claims.md`), terminal I/O included, and the
  Tier 2 occupancy ensures of section 6 there are proved:
  WAL/page write cover, same-session sync-after-cover at the
  disk layer, the log manager's union-cover watermark
  invariant, commit `durable_end` cover with
  `synced_shadow >= durable_end` via the phase-4
  `flush_exact` bound, write-back flushing the exact page
  LSN before the page write, exact provenance
  with validate compare/learn, and Tx pinned-shadow
  temporal ensures with scan ascending/in-range order —
  with the precise boundaries `docs/VERIFICATION.md`
  states (literal commit/write-back/begin-end identity in
  agree/AuthMaster fragment form, no WAL byte contents, no
  tree-layer abstract map alone, and the recovery fold in
  the phase-6 base-relative / rebuild-complete form
  below). The one
  deliberate REPL behaviour change: the prompt is printed by
  default and suppressed with `--no-prompt` (`is_terminal` has
  no claimed form), where the original printed it only on a
  terminal. The `no-verification` branch
  preserves the pre-verification state. `build.sh` remains an
  `--unproved` build (same sources, no proof checking).
  Contracts insert no runtime checks, so the implementation
  performs every check the contracts name (explicit bounds-checking
  discipline, `design/01-architecture.md` section 8); the proofs
  are what guarantee those checks suffice — in particular that
  plain rattle's unchecked arithmetic and indexing never wrap
  or go out of bounds on any path the contracts cover.
- **Behavioural parity** with the C++ implementation: same API
  semantics, error taxonomy, isolation level (SS2PL No-Wait,
  phantoms possible), durability, recovery, and REPL — with
  one deliberate exception forced by the IO claim: `Drop`
  performs no I/O (see Library API notes). Explicit
  `rollback`/`shutdown` are the claimed paths.
- **On-disk byte compatibility** with the C++ build (decision D1):
  page, meta, and WAL layouts are identical, and databases are
  interchangeable between implementations — demonstrated by the
  cross-implementation suite in `tests/compat.sh` (create / read /
  write / recover / rebuild in both directions).
- No FFI; rattle standard library only. The original's `bench/`
  is explicitly not ported.

## Building

Requires a rattle tree (compiler + standard library crates).
This port was developed and tested against the rattle source tree
at commit `3237c1496bb7566637d2bacf51c67d8c984d4e56`
("Initial release", https://github.com/anthropics/rattle);
the compiler has no version number or `--version` flag, so the
commit hash is the version identifier. `build.sh` resolves the
tree from the environment:

```sh
./build.sh
```

| Variable         | Meaning            | Default                          |
| ---------------- | ------------------ | -------------------------------- |
| `RATTLE_HOME`    | rattle tree root   | `/home/ryo/work/rattle/rattle`   |
| `RATTLE`         | compiler path      | `$RATTLE_HOME/build/rattle`      |
| `RATTLE_LIBRARY` | std crates dir     | `$RATTLE_HOME/library`           |

This builds the two binary crates, each linking the `jomodb`
library crate in, with `rattle build --unproved -O3`:

- `target/jomodb-cli` — the REPL
- `target/jomodb-test-helper` — test driver

### Verified build (Bazel)

The Bazel build discharges the contracts: `bazel build` succeeds
only when every goal is proved. It needs Bazel 9.3.1 (see
`.bazelversion`; use bazelisk) and a rattle tree. `MODULE.bazel`
points at the tree with an **absolute** `local_path_override`
(`/home/ryo/work/rattle/rattle`); edit that path if your tree is
elsewhere.

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
bazelisk run //crates/jomodb:jomodb.dev -- --only page-   # open goals
```

(`bazel` works too if Bazel 9.3.1 is installed directly;
bazelisk fetches the version pinned in `.bazelversion`.)

`crates/jomodb` (library) and `crates/jomodb-cli` (REPL) are
the verification targets, with `specs/` and `proofs/` (AnTT)
beside each crate; both build with every goal discharged and
no axioms. `crates/jomodb-test-helper` is deliberately
`proved = False`: it is a test driver, not part of the verified
surface. It is declared in its own Bazel package, so
`bazelisk build //crates/jomodb:all` builds only proved
targets.

What the IO claim proves, and what it does not: every system
call the library or the CLI makes is one of the listed shapes
— opens of `<dbfile>`, `<dbfile>.wal`, `<dbfile>.rebuild` with
the stated flags, rename only `.rebuild` over the database
file, removal only of `.rebuild`, positioned reads/writes,
fsync, ftruncate, fstat, close, clock reads in the abort
backoff, and the CLI's terminal shapes (session start,
sequential read on fd 0, write on fd 1, raw write on fd 2 for
stderr) — on descriptors obtained from those opens or the
standard streams. One claim covers the whole program, so the
terminal shapes are admitted in the claim the library threads
even though the library itself makes none of those calls.
Tier 2 occupancy ensures (`design/07-io-claims.md` section 6)
add session-history facts: disk-layer write cover and
same-session sync-after-cover, the log manager's union-cover
watermark invariant, commit `durable_end` cover, and
write-back page cover. Phase 4 stage (a) adds the
`flush_exact` watermark bound: a successful flush implies
`synced >= target` (a short sync errors and poisons), a
successful writing commit leaves `synced_shadow >=
durable_end`, and write-back flushes the exact page LSN
before the page write. They do not prove byte contents or
physical durability; the literal same-session statement
proved above the disk layer is exactly the agree-fragment
commit/write-back form and the AuthMaster begin/end form
below (`design/10` section 6.2), not a statement about
bytes synced. That a write
reached the disk, that `sync_all` made it durable, or that
another process is not touching the files still rests on the
design (`design/03-concurrency-and-recovery.md`) and the
crash tests.

**What is proved, in one paragraph.** Every contract in the
library and CLI is discharged with no axioms and no
`#[unconfined]`: safety of the unchecked arithmetic/indexing,
the Tier 1 IO call-shape claim and Tier 2 occupancy ensures
above, the pure-function layer (byte load/store and page/log
codec round-trips, CRC-32C equal to its specification with
the `"123456789"` test vector, `compare_bytes` a total
order, log analysis giving the longest valid prefix with
committed/loser classification and the true maximum tx id),
the No-Wait lock grant rule and holder transitions exactly
over holder lists, key-lock deadlock freedom in
decision-level form (every request resolves grant-or-deny
exactly once, so no key-lock wait-for edge forms;
internal mutex/latch/condvar deadlock freedom is
claimed in the conditional form of design/12
section 5 — abstract wait-for acyclicity plus
rank-token contract enforcement for every internal
lock class, Phases A/B1-B3, with frame sub-potential,
condvar predicate progress, and scheduler progress as
named bridge/liveness assumptions and
livelock/starvation excluded), transaction lock bookkeeping, no dirty
reads in exact-provenance form — every pinning
access (`get`, `put`/`delete_` before-image and
read-your-writes, each key `scan_range` returns) observes a
value classified committed-or-own with the exact provenance
value stored in the stripe `AuthKey` assertion/mirror and
runtime-compared by `validate` (learned provenance is
retained in the stripe deposit after holder-entry
removal; first learn after reopen is the boundary below) — pinned-key stability while
a transaction holds Shared or Exclusive on a key, and the
Tx pinned-shadow temporal ensures: successive operations on
one handle compose through its pinned view, with scan
returning ascending, in-range, duplicate-free entries
matching the shadow; phantoms remain possible for keys a
scan does not return. Composition over interleavings is
also proved as an induction over an abstract single-key
trace model, and scan completeness/order, the whole-tree
invariant, Theorem B recovery, redo idempotence and
rollback correctness are proved over an abstract model
(`design/11-abstract-model.md`); in both cases the
model-to-program correspondence is informal, not
machine-checked. The Tier B counted assertion algebra (`design/10`
sections 3-6) is plumbed into the running system through
phase 6: public brand API and sealed `pub(crate)` surface,
session fragments, AuthMaster begin/end (master as the
transaction-id source; exhaustion answers `Corrupt` and
never wraps, a failed `begin` consumes no id), stripe
`AuthKey`/pin fragments with the `TxView` pinned mirror,
registry tied page assertions, and the recovery fold.
Literal identity proved: a successful writing commit
leaves the handle agree fragment `synced >= durable_end`
with name equal to the brand element name; a successful
write-back first leaves its scratch agree fragment
`synced >= page_lsn` (same name) before the page joins the
historical written-pages set (meeting `write_page` calls
since wiring; pre-wiring plain initialization writes are
not in it) and an `AgreeDbWritten(page)` fragment is
issued; begin/end slot transitions are AuthMaster
statements. In detail: stripe `AuthKey` fragments
and pin fragments (grant/denial/re-lock/upgrade/release,
validate learn/compare, every mark), the registry fragment
with tied leaf/internal/orphan page assertions (writer and
recovery ties, load/claim tied reset, separator-only posting
ties, split activation, root publication), and the recovery
fold on real code. Where an exchange succeeds, the
lock-table transition is stated in exchange form, learned
provenance is retained in the stripe deposit after the
runtime holder entry is removed (relearn-after-removal is
retired for learned keys for the life of the `Db`), tied
cells agree with known provenance, and the abstract map is
`map_lookup`/`own_lookup` over the composed assertions as
observed at Tx pinning validation. Normal recovery is
base-relative (`recovered = fold_images base_map
(recovery_apps segment)`; `base_map` is not enumerated) and
torn-page rebuild is complete over the empty map
(`rebuilt = fold_images empty_map (rebuild_apps
whole_prefix)`). Exact conditional fallback throughout: if
an exchange cannot be made (absent fragment, mirror or
agreement disagreement, unknown/non-target page, candidate
or partition failure, bound/level/epoch overflow, or
publication disagreement after a successful runtime swap),
the runtime operation proceeds with its exact stated result,
mirrors/fragments are unchanged by the failed exchange, a
writer/undo bundle is dropped where applicable, and no
Tier B exchange claim attaches to that operation; the
public-API ensures above still hold. Not claimed:
first-learn equality to the recovered base map for an
untouched, untied key (no open scan, no segment-key
deposits; `auth_keys` publishes empty, and a load/claim
reset clears tied state, so learn is claimed only under the
tied-lookup check), untied deposit cells/separators or
range disjointness for range-unknown pages, locate
image-range/level as a guard ensures, a tree-layer abstract
map alone, enumeration of the normal-recovery base map,
WAL-byte segment identity, byte contents, and physical
durability. A poisoned commit marks its writes
committed-or-poisoned but carries no durability ensures and
its values are not claimed observable; pinning observations
on a poisoned `Db` are excluded from the no-dirty-reads
claim.
Remaining stronger functional claims are marked
`TODO(proof)` in the sources.

## REPL

```sh
./target/jomodb-cli [--no-prompt] <dbfile>
```

Opens (creating if needed) the database and starts an interactive
session. The `jomodb> ` prompt is printed before each read;
`--no-prompt` suppresses it for scripted use (the original
printed it only when stdin was a terminal, which has no
claimed form — `design/07-io-claims.md` Phase 3). A database
path that cannot satisfy the open precondition (NUL byte, or
too long with the `.rebuild` suffix) is refused up front with
`[InvalidArgument] invalid argument` and exit status 1. Commands: `begin`, `put <key> <value...>`, `get <key>`,
`del <key>`, `scan [start [end]]`, `commit`, `rollback`, `help`,
`quit`/`exit`. There is no implicit transaction; data commands
require an explicit `begin`.

```
$ ./target/jomodb-cli demo.db
JomoDB REPL — opened demo.db (created)
jomodb> begin
ok
jomodb> put apple red
ok
jomodb> put banana yellow
ok
jomodb> get apple
red
jomodb> scan
apple = red
banana = yellow
(2 entries)
jomodb> commit
ok
jomodb> quit
bye
```

## Library API

Crate `jomodb` mirrors the C++ header one-for-one
(`design/04-api-and-repl.md`):

```rust
#![targets("x86_64-linux")]

use std::algebra::Element;
use std::marker::Brand;
use jomodb::{is_db_path, Db, DbAlgebra, DbBrand, Error,
             Options};

// Confined, claimed entry point (design/07-io-claims.md): the
// claim ghost is named through this crate's specs, which
// re-export the library's AllExpected/Kept as the CLI's do.
fn main() -> u8
    always io { specs.Kept specs.AllExpected io.log }
{
    if !is_db_path("demo.db") {
        return 1;
    }
    // One brand per Db instance: the caller element is
    // created here, its ghost part instantiated to
    // initial_part in this crate's proofs/Invariants, and
    // Brand is instantiated from this element in the
    // with_elem-style wrapper (see the CLI). A second
    // instance, a reopen, or a retry after a failed open
    // each need a fresh brand in verified code.
    let elem = Element::<DbAlgebra>::new();
    let db = run::<Brand>(elem);

    let mut tx = db.begin().unwrap();
    tx.put("apple", b"red").unwrap();
    tx.put("banana", b"yellow").unwrap();
    tx.commit().unwrap();

    let mut tx = db.begin().unwrap();
    match tx.get("apple") {
        Ok(value) => assert_eq!(value, b"red"),
        Err(e) if e.error == Error::NotFound => { /* missing */ }
        Err(e) => panic!("get failed: {}", e.error.name()),
    }
    // Entries are ascending by key.
    assert_eq!(tx.scan_range("", "").unwrap().len(), 2);
    tx.rollback().unwrap();

    db.shutdown().unwrap();
    0
}
```

Notes:

- Keys are `&str` (non-empty, ≤ 1024 bytes); values are byte
  strings (≤ 1978 bytes always pass the per-operation limit —
  but see the mixed-workload caveat in design/02 section 6: once
  a larger value has been admitted, a ≤ 1978-byte put can still
  fail split placement; more is allowed when the target leaf
  permits). `scan_range(start, end)` is half-open `[start, end)`;
  an empty bound is unbounded on that side.
- All fallible calls return `Result<T, ErrorState>`; `Error`
  enumerates `NotFound`, `TxAborted`, `TxNotActive`, `DbClosed`,
  `InvalidArgument`, `KeyTooLarge`, `ValueTooLarge`, `BufferFull`,
  `Io`, `Corrupt`. Only success, `NotFound`, and validation errors
  leave the transaction alive.
- `Db` is a cheap-to-clone, thread-safe handle; `Tx` is move-only,
  `Send` but not `Sync`. Distinct transactions are the unit of
  parallelism; a lock conflict aborts the requester immediately
  (No-Wait).
- **Drop performs no I/O** (the IO claim leaves it no
  precondition to discharge; `design/07-io-claims.md` section
  4). Dropping a read-only `Tx` releases its locks; dropping a
  writing `Tx` leaves its undo pending — write set and key
  locks retained, so its uncommitted writes stay unobservable
  (a reader aborts on the lock conflict) — for `shutdown()`'s
  force-abort, or for recovery if the `Db` is dropped first.
  Call `rollback()` for immediate undo. Dropping the last `Db`
  handle without `shutdown()` is crash-equivalent: files
  close, dirty pages and unflushed WAL buffer bytes are lost,
  no Checkpoint is written, and the next open recovers from
  the WAL. Committed transactions are unaffected (commit
  flushed the WAL).
- `shutdown()` is the only termination operation: it aborts active
  transactions, writes back dirty pages, appends a Checkpoint
  record, and closes the files. It is idempotent on success and
  retryable on failure.
- In proved code the I/O-performing entry points carry claim
  preconditions: `Db::<B>::open(path, options, elem)`
  requires the Tier 1 claim ghost, `always io`, an
  `IsDbPath` precondition on the path (no NUL byte, room
  for the `.rebuild` suffix under the path-length limit;
  `jomodb::is_db_path` checks a runtime path and its
  contract discharges the precondition), and the brand
  requires: `elem.part` is exactly
  `specs.encode_part specs.initial_part` and `elem.name`
  is `B`'s ghost `element_name`. `Tx` operations and
  `Db::shutdown` likewise carry `requires claim` (and
  `always io` where the abort backoff clock can run).
  Unproved callers (`build.sh`, the test helper) are
  unaffected at runtime.
- `Db::open` takes `Options { frame_count }` for the
  buffer-pool size (default 1024 frames = 4 MiB); the old
  `open`/`open_with_options` pair is replaced by the one
  branded `open(path, options, elem)`.
- The public surface is sealed (`design/10` section
  7.3): only `Db<B>`, `Tx<B>`, `DbBrand`, `DbAlgebra`,
  `Options`, `Entry`, `Error`, `ErrorState`, `OsError`,
  `Result`, `is_db_path`, and the version/limit constants
  are exported; internal modules are `pub(crate)` and
  there is no public inject method. `DbAlgebra` is
  non-generic (the element type is
  `Element<DbAlgebra>`): a generic `DbAlgebra<B>` cannot
  yet be proved with the current toolchain, so the brand
  tie is the `open` requires above plus the owner
  invariants.

## Tests

```sh
./tests/run-all.sh
```

Runs, in order: the sealing audit
(`tests/sealing-audit.sh`), the unit suite (304 checks:
page surgery, CRC
vectors, buffer pool, tree model tests, lock/log/tx/db,
recovery), the REPL transcript suite, the crash harness
(`kill -9` loop plus torn-page rebuild and gate cases), a
concurrency stress run, and the cross-implementation compatibility
suite against the C++ build (skipped with `SKIP_COMPAT=1` or when
the C++ tree is unavailable). `CRASH_ITERATIONS`, `STRESS_THREADS`,
and `STRESS_OPS` tune the harness. A full run takes roughly half
a minute.

## Design documents

- [`design/00-overview.md`](design/00-overview.md) — goals, scope,
  porting strategy
- [`design/01-architecture.md`](design/01-architecture.md) — crate
  layout, threading/latching, ownership mapping, contract policy
- [`design/02-storage-format.md`](design/02-storage-format.md) —
  page/meta/WAL byte layouts
- [`design/03-concurrency-and-recovery.md`](design/03-concurrency-and-recovery.md)
  — SS2PL, buffer pool, WAL, recovery, rebuild, shutdown
- [`design/04-api-and-repl.md`](design/04-api-and-repl.md) — public
  API and REPL specification
- [`design/05-build-and-test.md`](design/05-build-and-test.md) —
  build script and test strategy
- [`design/06-open-decisions.md`](design/06-open-decisions.md) —
  decisions D1–D9 and their outcomes
- [`design/07-io-claims.md`](design/07-io-claims.md) — the IO
  claim: Tier 1 call shapes and Tier 2 occupancy ensures
  (both proved for the library and the CLI; section 6 states
  the durability boundary)
- [`design/08-repeatable-read.md`](design/08-repeatable-read.md)
  — the repeatable-read claim stated precisely (pinned
  keys, phantoms explicit), pinned-key stability
  (section 2.1), abstract trace induction (section 2.2),
  and the final Tier B boundary (section 3)
- [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)
  — no dirty reads via per-key provenance: exact
  provenance with validate compare/learn, deposit
  retention for learned keys, first-learn boundary
- [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md)
  — brand/token redesign connecting the abstract map to
  the code: Tier B phases 0-6 landed, phase 7 final
  wording/evidence; exact claims section 6.2, residuals
  section 6.3
- [`design/11-abstract-model.md`](design/11-abstract-model.md)
  — abstract-model theorems (scan, whole-tree invariant,
  Theorem B recovery, redo idempotence, rollback
  correctness); model-to-code bridge informal
- [`docs/VERIFICATION.md`](docs/VERIFICATION.md) — what the
  formal verification proves, and what it does not
- [`docs/verification-build-output.txt`](docs/verification-build-output.txt)
  — captured verified-build output (clean build, proof artifacts,
  negative control), machine names redacted

The original design documents (`jomodb-design/` in the JomoDB
repository) remain normative for behaviour.

## Known limitations

Inherited from the original design, plus port-specific notes:

- Single namespace; no SQL, secondary indexes, replication,
  networking, or periodic checkpoints. The WAL is append-only and
  never truncated, so it grows without bound.
- No page merge on delete and no freed-page reuse; the database
  file grows monotonically.
- Isolation is REPEATABLE READ level: scans lock only returned
  keys, so phantoms are possible; there is no snapshot
  (`design/08-repeatable-read.md` states the claim exactly;
  pinned-key stability, exact-provenance no-dirty-reads,
  pinned-shadow temporal ensures, and the Tier B
  exchange-form statements are proved in the conditional
  form stated above; a literal interleaving-level theorem
  over other threads' steps is not — see "Verified
  build").
- One `Db` per process; files are not locked against other
  processes.
- Contracts are proved (verified build above) but insert no
  runtime checks; plain rattle arithmetic/indexing is unchecked,
  so safety rests on the proofs plus the explicit bounds-checking
  discipline. The library's and CLI's I/O is confined under
  the Tier 1 call-shape claim with Tier 2 occupancy ensures
  (see "Verified build"); ordering, byte contents and the
  physical durability are not proved
  (`design/07-io-claims.md` section 6 boundary), and the
  stronger functional properties marked `TODO(proof)`
  (tree-layer abstract map alone, locate image range as a
  guard ensures) are not proved; the recovery fold is
  proved in the phase-6 form stated above.
- Paths are `&str`; a non-UTF-8 filesystem path cannot be named
  through the API.
- x86_64 Linux only (`#![targets("x86_64-linux")]`).

## License

MIT, same as the original JomoDB. See [`LICENSE`](LICENSE).
