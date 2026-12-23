# 00. Overview — JomoDB in Rattle

## 1. What this project is

JomoDB_rattle is a port of [JomoDB](https://github.com/ryogrid/JomoDB)
(the C++23 embedded key-value store, ~5,600 lines of library + CLI) to
the **rattle** programming language. It lives in
[ryogrid/JomoDB_rattle](https://github.com/ryogrid/JomoDB_rattle).

The port is a faithful reimplementation, not a redesign: the storage
format, the concurrency protocol, the recovery algorithm, the public
API shape, and the REPL behaviour are all carried over from the
original. Where the original design documents (`jomodb-design/00`
through `10` in the JomoDB repository) specify behaviour, they remain
the normative reference; the documents in this `design/` directory
specify only what changes because the implementation language is
rattle, plus a self-contained restatement of the essentials an
implementer needs. In case of conflict on *behaviour*, the original
design wins unless a decision in `06-open-decisions.md` says
otherwise. In case of conflict on *how to write it in rattle*, these
documents win.

No formal proofs are discharged for this port, but the code is
written in **plain rattle** (not the Rust dialect) with
`requires`/`ensures` contracts and type invariants describing the
properties a future verification effort would prove (decision D8;
contract policy in `01-architecture.md` section 8). The build is
`rattle build --unproved` (see `05-build-and-test.md`): contracts
compile but are not proved and carry **no runtime checks**.
Verified on the target toolchain: plain-rattle contracts build and
run unproved, std file I/O / threads / `Mutex` / `RwLock` /
`Condvar` work in plain mode, `Mutex::lock()` returns the guard
directly, and `println!` requires an `#[unconfined]` `main`.
Plain rattle arithmetic and indexing are **unchecked** (overflow
wraps, out-of-bounds index yields garbage), so the port carries an
explicit bounds-checking discipline (`01-architecture.md`
section 8.3) wherever the dialect would have panicked.

## 2. What JomoDB is (essentials)

- **Data model.** A single namespace mapping UTF-8 string keys
  (1..1024 bytes, empty key rejected) to arbitrary byte values. A
  value of at most **1,978 bytes** is guaranteed accepted for any
  legal key; the per-operation limit is `V <= 4026 - K - HK` where
  `K` is the key length and `HK` the high-key length of the leaf the
  entry lands in (absolute ceiling 4,025 bytes). Empty values are
  legal and distinct from a missing key. Keys compare as raw bytes
  (for UTF-8 this equals code-point order). No normalization.
- **Storage.** A concurrent **B-link tree** whose nodes are 4 KiB
  slotted pages in a single DB file, managed by a **Clock-eviction
  buffer pool** (default 1,024 frames). No merge on delete; pages are
  allocated sequentially and never reused.
- **Transactions.** All access happens inside a transaction.
  **SS2PL with No-Wait conflict resolution**: per-key shared/exclusive
  locks, held to transaction end (strict, two-phase). A lock conflict
  aborts the *requester* immediately (no waiting for a key lock,
  hence no key-lock deadlock and no deadlock detection;
  decision-level proof in design/08 section 2.3; internal
  mutex/latch/condvar deadlock freedom is claimed in the
  conditional form of design/12 section 5). Range scans S-lock every key they return; keys that do
  not exist are not locked, so **phantoms are possible** (a known,
  accepted gap, as in the original) and no snapshot is promised.
  The resulting isolation is ANSI REPEATABLE READ.
- **Durability.** A logical **write-ahead log** (Update / Commit /
  Abort / Checkpoint records, CRC-32C protected, LSN = byte offset in
  the WAL file). The WAL is append-only and **never truncated**;
  Checkpoint records are written only by graceful shutdown.
  Buffer management is steal/no-force under the WAL rule.
- **Recovery.** At open: analysis (forward scan, torn tail ignored),
  redo of committed after-images starting at the last Checkpoint
  record, then per-key undo of loser-written keys that no committed
  transaction wrote. If a DB page is torn (checksum failure detected
  during open) and the WAL has a non-empty valid prefix, the whole
  database is **rebuilt from the WAL** into a fresh file that is
  atomically renamed over the original.
- **Files.** Exactly two: the DB file at the path given to
  `Db::open`, and `<path>.wal`. Exactly one of the two existing is
  `Error::Corrupt`.
- **API.** `Db::open` / `Db::open_with_options` / `Db::begin` /
  `Db::shutdown`; `Tx::put` / `get` / `delete_` / `scan_range` /
  `commit` / `rollback`. Fallible operations return
  `Result<T, ErrorState>` in rattle (the analogue of the original's
  `std::expected<T, ErrorState>`).
- **REPL.** `jomodb-cli <dbfile>`, commands `begin`, `put`, `get`,
  `del`, `scan`, `commit`, `rollback`, `help`, `quit`/`exit`.

## 3. Goals

1. **Behavioural parity** with the C++ implementation: same API
   semantics, same error taxonomy, same isolation and durability
   guarantees, same REPL transcript for the documented example
   session.
2. **On-disk byte compatibility** (decision D1, recommended): a
   database directory written by the C++ build can be opened,
   recovered, and continued by the rattle build, and vice versa.
   This is achievable because every on-disk structure is already
   fully specified byte-for-byte in the original design (little-endian
   integers, explicit offsets, CRC-32C), and rattle's standard
   library provides positioned I/O (`read_at`/`write_at`), `sync_all`,
   `set_len`, `rename`, and directory fsync.
3. **Idiomatic plain-rattle structure with contracts**: ownership
   and borrowing express what C++ expressed with
   `shared_ptr`/`unique_ptr`/RAII guards, wherever plain rattle
   allows it without distorting the algorithms. Shared mutable
   state uses `Arc` + `Mutex`/`RwLock`/`Condvar`. Every public API
   function and the internal invariants named in
   `01-architecture.md` section 8 carry `requires`/`ensures`
   contracts (or type invariants / ghost models) sufficient to
   state what a future proof must establish, even though no proof
   is discharged now.
4. **Test parity**: the original's unit/integration suites are ported
   in intent (see `05-build-and-test.md`), including a crash harness
   and a concurrency stress test, so parity is demonstrated, not
   asserted.

## 4. Non-goals

- **No proof discharge.** Contracts are written (D8) but not
  proved; the build is `--unproved`, loop invariants and AnTT proof
  files are deferred to a future verification phase, and no
  theorem covers the shipped binary. (The original repository's
  Lean work is out of scope here.)
- **No new features.** No secondary indexes, no range-delete, no
  merge/compaction, no WAL truncation, no periodic checkpoints, no
  replication, no network protocol, no multi-process access. Anything
  the original deliberately omitted stays omitted.
- **No FFI.** Rattle FFI requires the image pipeline; this port uses
  only the rattle standard library crates (`core`, `os`, `access`,
  `global`, `heap`, `alloc`, `std`). In particular CRC-32C is
  implemented in software (decision D5), and there is no `mmap` and
  no process spawning from within rattle code — the crash harness is
  driven from the shell (decision D6).
- **No performance target** beyond "same algorithms, same constants".
  The port does not need to match C++ throughput; it must not change
  asymptotics or add per-operation syncs the original does not have.
  The original's `bench/` throughput/scaling benchmark is
  **explicitly not ported**.
- **No line editing in the REPL** (same as the original: plain
  line-buffered stdin).

## 5. Porting strategy

Port bottom-up, in the phases listed in `TODO.md`, mirroring the
original's own implementation phases:

| Phase | Layer | Original reference |
|---|---|---|
| 0 | Repo skeleton, build script, crate layout | — |
| 1 | Page format, disk manager, CRC-32C, meta page | design 02 |
| 2 | Buffer pool (Clock) | design 04 |
| 3 | B-link tree (descent, insert/split, delete, scan) | design 03 |
| 4 | WAL log manager, lock manager, transaction API | design 05, 06, 07 |
| 5 | Recovery, torn-page rebuild, shutdown protocol | design 05 |
| 6 | REPL | design 08 |
| 7 | Ported tests, crash harness, concurrency stress | original `tests/` |
| 8 | README, final review | — |

Each phase ends with a commit (and push) after agent review of the
diff, per the working agreement for this repository. Design
documents (this directory) and `TODO.md` are committed first, before
implementation starts, and are themselves agent-reviewed.

Two porting rules apply throughout:

- **Translate the algorithm, not the syntax.** Where C++ uses a
  pattern rattle expresses differently (RAII guards, `std::expected`,
  `shared_mutex` latch coupling, destructor rollback), implement the
  same protocol with the rattle mechanism named in
  `01-architecture.md`. Do not transliterate pointer arithmetic or
  manual reference counting.
- **Keep the constants.** Page size 4096, header 64, slot 2, max key
  1024, guaranteed value 1978, default frames 1024, WAL append buffer
  256 KiB, lock-table striping, Clock hand behaviour — all unchanged,
  because several of them are visible in the file format or in
  observable behaviour (e.g. `BufferFull` thresholds).

## 6. Decisions summary

The decisions that shape the port are listed in
`06-open-decisions.md` with options and trade-offs. The recommended
set, which the rest of these documents assume, is:

- **D1** On-disk format: byte-compatible with the C++ build.
- **D2** Crate layout: one library crate `jomodb` + one binary crate
  `jomodb-cli` (the REPL lives in the CLI crate; there is no
  separate REPL crate) plus a test-helper binary crate for the
  crash harness. `build.sh` builds the two binary crates, each
  linking `jomodb` in; there is no library-only build.
- **D3** Errors: `Result<T, ErrorState>` with an `Error` enum
  mirroring the C++ taxonomy one-for-one; `ErrorState` carries an
  optional OS error for `Error::Io`.
- **D4** Frame latches: one `RwLock` per buffer-pool frame (shared
  for search/scan descent, exclusive for modification), matching the
  original's per-page `shared_mutex`.
- **D5** CRC-32C: software table-driven implementation (Castagnoli
  polynomial, reflected), generated table as a constant.
- **D6** Test harness: shell scripts driving a small rattle helper
  binary (rattle cannot spawn processes, so the harness lives
  outside).
- **D8** Language mode (adopted): plain rattle with
  `requires`/`ensures` contracts written for future verification;
  proofs not discharged; build `--unproved`; explicit
  bounds-checking discipline for unchecked arithmetic/indexing.
- **D9** Unit tests: subcommands of the test-helper binary from
  Phase 0 (no reliance on `#[test]` support).

## 7. Document map

- `01-architecture.md` — crate/module layout, components, threading
  and latching model, ownership mapping from C++ to rattle.
- `02-storage-format.md` — byte-compatibility commitment and the
  exact page/meta/WAL layouts as implemented in rattle.
- `03-concurrency-and-recovery.md` — SS2PL No-Wait locking, buffer
  pool protocol, WAL manager mechanics, recovery, rebuild, shutdown,
  poisoned-Db behaviour.
- `04-api-and-repl.md` — the rattle public API and REPL parity
  specification.
- `05-build-and-test.md` — build script, compiler invocation, test
  strategy (ported suites, crash harness, stress).
- `06-open-decisions.md` — D1–D9 with options, trade-offs, and
  recommendations.
