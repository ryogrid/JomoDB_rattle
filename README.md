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

The port is complete: all phases in [`TODO.md`](TODO.md) are
implemented and the full test suite passes (see Tests below).

- **Plain rattle with contracts; verification complete.** The
  code is written in plain (non-dialect) rattle with
  `requires`/`ensures` contracts on the public API and internal
  components, and every contract in the library and the CLI is
  discharged: the verified Bazel build below succeeds with no
  open goals and no axioms. The `no-verification` branch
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
  phantoms possible), durability, recovery, and REPL.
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

`crates/jomodb` (library) and `crates/jomodb-cli` are the
verification targets, with `specs/` and `proofs/` (AnTT) beside
each crate; both build with every goal discharged and no
axioms. `crates/jomodb-test-helper` is deliberately
`proved = False`: it is a test driver, not part of the verified
surface.

One caveat on what "proved" covers: functions that perform I/O
(file access, WAL append, locking waits, the REPL) are
`#[unconfined]`, because confinement would forbid the effects
themselves. Their contracts are still stated and discharged —
argument validation, error classification, state transitions,
bounds — but the proofs say nothing about the outside world:
that a write reached the disk, that `sync_all` made it durable,
or that another process is not touching the files. Durability
and recovery behaviour rest on the design
(`design/03-concurrency-and-recovery.md`) and the crash tests,
not on the proofs. Stronger functional claims (abstract-map
semantics, lock grant rule, WAL round-trip) are likewise not
yet stated; they are marked `TODO(proof)` in the sources.

## REPL

```sh
./target/jomodb-cli <dbfile>
```

Opens (creating if needed) the database and starts an interactive
session. Commands: `begin`, `put <key> <value...>`, `get <key>`,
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

use jomodb::{Db, Error};

#[unconfined]
fn main() {
    let db = Db::open("demo.db").unwrap();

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
    for entry in tx.scan_range("", "").unwrap() {
        // entry.key: String, entry.value: Vec<u8>, ascending order
        println!("{} = {}", entry.key, String::from_utf8_lossy(&entry.value));
    }
    tx.rollback().unwrap();

    db.shutdown().unwrap();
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
  `Send` but not `Sync`, and rolls back on drop if still active.
  Distinct transactions are the unit of parallelism; a lock
  conflict aborts the requester immediately (No-Wait).
- `shutdown()` is the only termination operation: it aborts active
  transactions, writes back dirty pages, appends a Checkpoint
  record, and closes the files. It is idempotent on success and
  retryable on failure.
- `Db::open_with_options` takes `Options { frame_count }` for the
  buffer-pool size (default 1024 frames = 4 MiB).

## Tests

```sh
./tests/run-all.sh
```

Runs, in order: the unit suite (238 checks: page surgery, CRC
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
- [`docs/VERIFICATION.md`](docs/VERIFICATION.md) — what the
  formal verification proves, and what it does not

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
  keys, so phantoms are possible; there is no snapshot.
- One `Db` per process; files are not locked against other
  processes.
- Contracts are proved (verified build above) but insert no
  runtime checks; plain rattle arithmetic/indexing is unchecked,
  so safety rests on the proofs plus the explicit bounds-checking
  discipline. I/O-performing functions are `#[unconfined]` (see
  "Verified build"), and the stronger functional properties
  marked `TODO(proof)` are not yet stated, let alone proved.
- Paths are `&str`; a non-UTF-8 filesystem path cannot be named
  through the API.
- x86_64 Linux only (`#![targets("x86_64-linux")]`).

## License

MIT, same as the original JomoDB. See [`LICENSE`](LICENSE).
