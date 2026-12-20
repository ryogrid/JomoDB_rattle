# 01. Architecture

## 1. Crate layout

The repository contains three rattle crates (decision D2; the REPL
is the CLI crate itself, no separate REPL crate), each a directory
of `.rt` files in **plain rattle** (decision D8): no
`#![dialect(Rust)]`, contracts on the functions named in section 8,
`#[derive(Drop)]` on structs/enums that must be droppable, and
`#![targets("x86_64-linux")]` at each crate root. `build.sh` builds
the two binary crates (`jomodb-cli`, `jomodb-test-helper`), each
linking the `jomodb` library crate in; `rattle build` produces an
executable, so there is no library-only build step
(`05-build-and-test.md` section 2).

```
JomoDB_rattle/
  design/                  these documents
  TODO.md
  README.md
  LICENSE                  MIT, same as the original
  build.sh                 invokes the rattle compiler (05-build-and-test.md)
  crates/
    jomodb/                library crate (crate name: jomodb)
      src/
        lib.rt             public API re-exports
        error.rt           Error, ErrorState, Result alias
        page.rt            page format encode/decode, slotted page ops
        crc32c.rt          CRC-32C (software, table-driven)
        disk.rt            DiskManager: positioned I/O on the two files
        buffer_pool.rt     Clock buffer pool, frames, page guards
        tree.rt            B-link tree descent/insert/delete/scan
        wal.rt             log manager + record encode/decode
        lock_manager.rt    striped per-key S/X lock table
        tx.rt              Tx state, write set, rollback
        db.rt              DbInner, open/recovery/rebuild/shutdown
    jomodb-cli/            binary crate (crate name: jomodb_cli)
      src/
        main.rt            REPL
    jomodb-test-helper/    binary crate (crate name: jomodb_test_helper)
      src/
        main.rt            crash/stress harness driver (05-build-and-test.md)
  tests/                   shell-driven test scripts + expected transcripts
```

The library crate depends only on the rattle standard library crates
(`std`, `core`, and transitively `alloc`/`heap`/`global`/`access`/`os`
as the build requires). The binary crates depend on `jomodb` plus
`std`/`core`. No FFI anywhere.

Module boundaries follow the original's component map so that a reader
can diff behaviour module by module against the C++ sources:

| Rattle module | Original component | Responsibility |
|---|---|---|
| `error.rt` | `jomodb.hpp` error taxonomy | `Error`, `ErrorState` |
| `page.rt` | page format (design 02) | header/cell encode-decode, insert/delete/compact/split page surgery |
| `crc32c.rt` | CRC-32C utility | checksum for pages, meta, WAL records |
| `disk.rt` | disk manager | the two files, `read_at`/`write_at`, sync, rename, dir sync |
| `buffer_pool.rt` | buffer pool (design 04) | frames, page table, Clock eviction, WAL-rule write-back |
| `tree.rt` | B-link tree (design 03) | descent with move-right, latch coupling, splits, scans |
| `wal.rt` | log manager (design 05) | append buffer, flush watermarks, record codec |
| `lock_manager.rt` | lock manager (design 06) | striped key-lock table, No-Wait grant rule |
| `tx.rt` + `db.rt` | transaction layer + `DbInner` (design 06/07) | lifecycle, write set, recovery, shutdown |

## 2. Where state lives

All shared mutable state hangs off one struct, `DbInner`, held in an
`Arc<DbInner>` — the direct analogue of the original's
`shared_ptr<DbInner>`:

```rust
pub struct Db { inner: Arc<DbInner> }        // cheap to clone, thread-safe
pub struct Tx {
    inner: Arc<DbInner>,
    state: Arc<Mutex<TxState>>,              // shared with the registry
    _not_sync: PhantomData<*mut ()>,         // Send, not Sync
}
```

`DbInner` contains:

- `disk: DiskManager` — the two open files, each held as
  `Mutex<Option<File>>`. Positioned I/O (`read_at`/`write_at`,
  `sync_all`, `set_len`) goes through `&self` on the handle, like
  `pread`/`pwrite`, and must not serialize on the mutex: the mutex
  is taken only to clone/check the handle's presence at operation
  boundaries and, at close, to `take()` the `File` out and call the
  consuming `File::close(self)` — which `shutdown(&self)` could
  not otherwise do through `Arc<DbInner>`. After close, operations
  observe `None` and fail as the lifecycle rules dictate
  (`DbClosed` / sticky `Io`), never by touching a closed handle.
- `buffer_pool: BufferPool` — frames and page table (section 4).
- `wal: LogManager` — append/flush state (see
  `03-concurrency-and-recovery.md` section 3).
- `locks: LockManager` — striped key-lock table.
- `meta: Mutex<MetaState>` — root page ID, page count, next tx ID;
  the allocator mutex of the original. Held briefly; never across
  I/O except the meta-page write during allocation, exactly as in
  the original.
- `tree_latch: RwLock<()>` — guards root-pointer publication (the
  original's tree latch): root splits take it exclusively to install
  a new root; descents read the current root ID under the shared
  side, then release it and rely on B-link right-links/high keys.
- `lifecycle: Mutex<Lifecycle>` + `Condvar` — open/closing/closed
  state, poisoned flag, and the **transaction registry**:
  `Vec<Weak<Mutex<TxState>>>` (weak references to every live
  transaction's shared state, pruned when they stop upgrading).
  This is what makes `shutdown`'s force-abort possible: it
  snapshots the registry, upgrades each weak reference, and runs
  the rollback protocol on each still-active transaction, even one
  idle in another thread's hands. Without the registry, shutdown
  could wait forever on a `Tx` its owner never touches. The
  condvar signals drain completion (no registered transaction
  still active).
- `next_tx_id: AtomicU64` — transaction ID allocation.

`TxState` lives in `Arc<Mutex<TxState>>`, shared between the `Tx`
value and (weakly) the `DbInner` registry: tx ID, status
(active/committed/rolled-back/aborted), the held-lock list, the
write set (key + before-image, in operation order) for runtime
rollback, and the last LSN of the transaction (prev-LSN chain).
Every `Tx` operation takes the state mutex for the operation's
duration, so a force-abort from `shutdown` and an operation on the
owning thread serialize; whichever runs second observes the
finished status. A `Tx` is `Send` (it may move between threads)
but not `Sync` (one thread drives it at a time), enforced by the
`PhantomData<*mut ()>` field — the same contract as the original.
Dropping a still-active `Tx` does no I/O (IO claim,
`07-io-claims.md` section 4 option (b) — a deviation from the
C++ destructor): a read-only tx releases its locks in memory; a
writing tx is marked pending-undo with write set and key locks
retained, for shutdown force-abort or recovery, so its
uncommitted writes stay unobservable until then. `rollback` is
the immediate-undo path. Because panic is abort (no unwinding)
in rattle, `Drop` is *not* a panic-safety mechanism; it only
covers ordinary scope exit.

## 3. Threading and latching model

The original is a multi-threaded embedded library: many threads may
share one `Db`, each running its own `Tx`. The port keeps this
exactly. The synchronization primitives map as follows:

| C++ original | Rattle port | Used for |
|---|---|---|
| `std::mutex` | `std::sync::Mutex` | allocator/meta, WAL append, WAL flush, lock-table stripes, lifecycle, buffer-pool page table |
| `std::shared_mutex` | `std::sync::RwLock` | per-frame page latch, tree (root) latch |
| `std::condition_variable` | `std::sync::Condvar` | WAL claim/flush waiting, shutdown drain |
| `std::atomic<...>` | `std::sync::atomic::AtomicU64/Bool/Usize` | tx ID counter, frame pin counts / reference bits if lock-free, poisoned flag |
| `std::shared_ptr<DbInner>` | `Arc<DbInner>` | handle sharing |
| RAII page guard | guard struct holding frame index + latch guard | pin + latch release on drop |

Latch rules are unchanged from the original design and are the part
of the port where "translate the protocol, not the syntax" matters
most:

1. **Latch coupling in descent.** Descending the tree holds the
   parent page latch (shared for search/scan, exclusive where the
   original takes it exclusively for insert) until the child is
   latched, then releases the parent. Move-right along right-links
   at each level while the search key is >= the node's high key.
   In rattle this is expressed with explicit guard values whose
   lifetimes the borrow checker cannot fully verify across the
   buffer-pool API; guards are therefore plain structs (frame index
   + `RwLockReadGuard`/`RwLockWriteGuard` borrowed from the frame)
   with explicit `drop(...)` at the protocol points, not scope-based
   RAII alone. Where a guard must be held across a buffer-pool call
   that needs `&BufferPool`, the pool is reached through
   `Arc<DbInner>` so no borrow of the pool outlives the call.
2. **Never wait while holding a page latch.** Key-lock acquisition
   is No-Wait (immediate grant or immediate abort), so attempting
   it while holding a latch cannot deadlock — and two operations
   must: `put`/`delete_` take the X key lock *before* descent
   (before-images are read under the key lock), while `scan_range`
   S-locks each returned key *while holding the leaf read latch*,
   because the returned keys are only known by scanning the leaf
   (copying first and locking after latch release would need
   re-validation and is not the original protocol). On a scan
   conflict the release order is: leaf latch first, then the
   transaction's key locks (via rollback), and the partial result
   is discarded. What is forbidden is *blocking* under a latch:
   no condvar wait, no I/O wait beyond the buffer-pool fetch
   protocol of `03-concurrency-and-recovery.md` section 2, and no
   waiting on another latch out of descent order (top-down,
   then rightward).
3. **Buffer-pool page table** is one `Mutex` over the
   page-ID → frame-index map plus Clock state, as in the original;
   frame contents are protected by the per-frame `RwLock`, so page
   reads/writes do not serialize on the table mutex. Pin counts are
   manipulated under the table mutex (or atomically, if profiling
   ever demands it — not in v1).
4. **WAL append vs flush mutexes** stay disjoint (append never waits
   for a sync), with the claim/flush condvar protocol of the
   original. See `03-concurrency-and-recovery.md` section 3.

### Panic policy

Rattle panic is process abort; there is no unwinding and no
`catch_unwind`. Consequences for the port:

- Library code must never panic on input-dependent paths: all
  fallible operations return `Result<_, ErrorState>`, indexing is
  bounds-checked by construction or by explicit checks, and
  arithmetic on file-derived values (lengths, offsets, counts) uses
  checked operations that map overflow to `Error::Corrupt`.
- Rattle `Mutex`/`Condvar` do not poison, and `Mutex::lock()`
  returns the guard directly (no `LockResult`, no `into_inner()`
  recovery path — none exists, and none is needed). Do not write
  Rust-style poison handling.
- Plain-rattle arithmetic and indexing are unchecked (section
  8.3): overflow wraps and out-of-bounds indexing yields garbage
  rather than panicking. Every offset/length computation derived
  from file bytes or API input is therefore explicitly
  bounds-checked before use, and slot/page indexing goes through
  checked helpers. This is a correctness requirement, not style:
  the contracts state the bounds, and until proofs are discharged
  the runtime checks are what enforce them.
- Assertions are reserved for genuine internal invariants whose
  violation means memory-unsafe-equivalent corruption of in-memory
  state; they are not used for file-format validation (that returns
  `Error::Corrupt`).

## 4. Buffer pool structure (summary)

Full protocol in `03-concurrency-and-recovery.md` section 2; the
structural mapping:

```rust
struct Frame {
    latch: RwLock<FrameInner>,   // page bytes + page_id + dirty + page_lsn
    pin_count: AtomicUsize,      // or under table mutex; see above
    ref_bit: AtomicBool,         // Clock second-chance bit
}
struct BufferPool {
    frames: Vec<Frame>,                    // fixed size, default 1024
    table: Mutex<PageTable>,               // HashMap<PageId, usize> + clock hand
}
```

Frames are allocated once at open (`frame_count` from `Options`;
`frame_count == 0` is rejected with `Error::InvalidArgument` at
open, before any allocation — in plain rattle an allocation
failure would abort, so the validation is load-bearing) and never
move, so a frame index is a stable handle and latch guards can
borrow the frame from the `Vec`. A page guard pins the frame
(increments pin count under the table mutex), then takes the frame
latch in the requested mode; dropping the guard releases the latch
(`Option<guard>` take, so latch release strictly precedes unpin)
and unpins. Eviction (Clock) only selects frames with pin count 0;
if none exists, the operation fails with `Error::BufferFull` and the
transaction is rolled back — same as the original. The fetch
protocol — page-table **claim** at victim reservation, loading
state with condvar wait, dirty-flag clear order, and `fetch_new`
for freshly allocated pages — is specified in
`03-concurrency-and-recovery.md` section 2; it is the original's
audited protocol (defects F1/F3) and must not be simplified.
Rattle's `RwLock` is writer-preferring (a waiting writer blocks new
readers; recursive read-locking can deadlock), which is safe here
because descent latch order is consistent (top-down, then
rightward) and no frame is ever re-latched by the same operation
(root = leaf and scan next-page cases take the latch once, or
release before re-acquiring).

## 5. Lifecycle

`Db` states: **open → closing → closed**, plus an orthogonal
**poisoned** flag set on WAL I/O failure.

- `Db::begin` succeeds only in state open and not poisoned;
  otherwise `Error::DbClosed` (closing/closed) or `Error::Io`
  (poisoned).
- `Db::shutdown` (idempotent on success; retryable on failure):
  (1) enter closing (no new transactions; `begin` and all `Tx`
  operations now return `Error::DbClosed`, which takes precedence
  over `TxNotActive` for already-finished transactions);
  (2) force-abort every active transaction via the registry
  (read-only transactions write no Abort record); (3) verify none
  remain active; (4) write back all dirty pages and sync the DB
  file; (5) append the Checkpoint record and flush the WAL past
  it; (6) close both files (`Mutex<Option<File>>` take + close);
  enter closed. **No Checkpoint is written unless step 4
  succeeded.** A failed shutdown reports the first error, leaves
  the files open, and is retryable; on a poisoned Db, shutdown
  still runs the steps it can (closing, force-abort, write-back
  attempt) and returns the error — it does not silently succeed
  and does not write a Checkpoint over a failed flush.
- Dropping the last `Db` handle (and last `Tx`) without shutdown
  does no I/O in `Drop` for `DbInner` (IO claim,
  `07-io-claims.md` section 4 option (b); a deviation from the
  original's destructor): field drop closes the files, dirty
  write-back and WAL flush do not happen, and **no Checkpoint
  record** is written. It is crash-equivalent — the next open
  recovers from the WAL. The failed-open path likewise drops
  the constructed inner unflushed; the rebuild / next open
  replays the same WAL prefix. `DbInner::drop` runs when the
  last `Arc` goes away, on any thread, but since it only
  releases fields it assumes nothing about that thread.

## 6. Error handling model

One taxonomy, one payload type (decision D3):

```rust
pub enum Error {
    NotFound, TxAborted, TxNotActive, DbClosed, InvalidArgument,
    KeyTooLarge, ValueTooLarge, BufferFull, Io, Corrupt,
}
pub struct ErrorState {
    pub error: Error,
    pub os_error: Option<OsError>,  // set only for Error::Io
}
pub struct OsError { pub kind: std::io::ErrorKind, pub raw: Option<i32> }
pub type Result<T> = std::result::Result<T, ErrorState>;
```

`Error` implements `Display`/`Debug` printing the enumerator name
(`"TxAborted"`), which the REPL uses for its bracketed error display,
exactly as the original's `to_string(Error)`. The OS error is
stored as `kind` + `raw_os_error()` rather than as a
`std::io::Error` value: `io::Error` is not `Clone`, and the WAL
log manager must return the same sticky I/O error repeatedly
(`03-concurrency-and-recovery.md` section 3), reconstructing the
report from the stored kind/raw code each time. `ErrorState` is
therefore `Clone`, which the API documents. Internal code uses `?`
throughout; conversion from `std::io::Error` to `ErrorState` is a
single `From` impl so I/O failures cannot leak as a different error
kind. Expected failures (NotFound, TxAborted) are ordinary `Err`
values, never panics.

Error *liveness* — which errors leave the transaction usable — is
part of the API contract and is specified in
`04-api-and-repl.md` section 1.1.

## 7. What is deliberately not abstracted

- No storage-engine trait, no page-format versioning machinery
  beyond the format-version field check, no pluggable eviction
  policy. The original is a single concrete design; the port keeps
  it concrete so behaviour stays auditable against the C++ code.
- No async. All operations are blocking, on the caller's thread,
  as in the original.
- No internal thread pool. The library spawns no threads of its
  own (no background writer, no flusher thread); write-back happens
  on eviction, at shutdown, and under the WAL rule on the thread
  that needs the frame. Group commit is incidental, as in the
  original.

## 8. Contracts policy (decision D8)

The port is plain rattle with contracts written now and proofs
deferred. Contracts are compile-checked metadata under
`--unproved`: they are not proved and they insert no runtime
checks. Their purpose is to fix, in the source, exactly the
properties a future verification phase must establish, so that
phase starts from stated obligations rather than archaeology.

### 8.1 What gets contracts

- **Public API** (`Db::open/open_with_options/begin/shutdown`,
  `Tx::put/get/delete_/scan_range/commit/rollback`): full
  `requires`/`ensures` covering argument validation, the error
  taxonomy and liveness rules (`04-api-and-repl.md` section 1.1),
  and the observable state transition (e.g. `put` success implies
  the key is visible to the same transaction; `commit` success
  implies the Commit record is durable). Where the postcondition
  is about the abstract key-value state, it is stated against a
  ghost model (a map) rather than the tree structure.
- **Page format** (`page.rt`): type invariant for a decoded page
  (header fields in range, slot array within the page, cells
  non-overlapping and in key order, high-key bound), and
  `requires`/`ensures` on insert/delete/compact/split surgery
  stating size legality (`V <= 4026 - K - HK`) and key-order
  preservation.
- **B-link tree** (`tree.rt`): descent/search/insert/delete/scan
  contracts in terms of the abstract map plus the B-link
  invariants (right-link/high-key reachability, separator lower
  bounds, level uniformity). Latch-ordering obligations are stated
  as comments tied to section 3 rule 2 where the contract
  language cannot express them yet.
- **WAL** (`wal.rt`): record encode/decode round-trip, LSN
  monotonicity, the watermark invariant
  `flushed_lsn <= written_lsn <= next_lsn`, append atomicity
  (a record is either wholly in the contiguous written prefix or
  wholly absent), and the WAL rule as a `requires` on page
  write-back (page LSN <= flushed LSN).
- **Lock manager** (`lock_manager.rt`): the No-Wait grant rule as
  `ensures` (grant iff no conflicting holder; upgrade iff sole
  holder; conflict leaves the table unchanged and reports abort),
  and held-to-end strictness at the `Tx` contract level.
- **Buffer pool** (`buffer_pool.rt`): frame invariants (pin count
  vs guard existence, dirty implies page LSN stamped, claim/
  loading state machine of `03-concurrency-and-recovery.md`
  section 2), Clock victim legality (only unpinned frames).
- **Recovery** (`db.rt`): the three-phase postcondition — the
  recovered abstract state equals exactly the committed state of
  the WAL valid prefix — stated against the ghost model, plus the
  rebuild gate (`valid_log_end > 0`) as a `requires`.
- Pure helpers (CRC-32C, integer codecs, key comparison) get
  complete functional contracts; they are the cheapest future
  proofs and pin down byte compatibility.

### 8.2 Where contract vocabulary lives

Contracts live in the `.rt` sources. AnTT `specs/` files are
created **only** where a clause needs vocabulary the `.rt` file
cannot define itself (ghost model types such as the abstract map,
page-invariant predicates shared across modules); keep them
minimal and definitional — no proof scripts, no `proofs/`
directory, no loop invariants in this phase (loop invariants live
in `proofs/Invariants.antt` in rattle and are written when proofs
are discharged). A contract that cannot yet be stated precisely is
written as the strongest statable approximation plus a `TODO(proof)`
comment naming the missing vocabulary; it is never silently
weakened to something vacuous, and `requires` is never
strengthened to dodge an obligation.

### 8.3 Unchecked-arithmetic discipline

Plain rattle does not check arithmetic or indexing at runtime, and
contracts do not change that until proved. Until then:

- All offset/length arithmetic on file-derived or API-derived
  values goes through checked helpers (`checked_add` and friends,
  or explicit range tests) that map failure to `Error::Corrupt`
  (disk data) or the validation error (API input) — never wrap,
  never index on an unchecked value.
- Page/slot access is by checked helpers that take the page
  invariant's bounds as `requires` and re-check them at runtime;
  the runtime check is the enforcement, the contract is the
  statement that a future proof discharges.
- Constants whose arithmetic is compile-time (size-limit
  derivations in `02-storage-format.md` section 6) are stated as
  contracts on the constants' uses, not re-derived at runtime.
- `#[total]` is used only where totality is genuinely intended and
  obvious (pure helpers); the library as a whole is not claimed
  total, and I/O entry points are `#[unconfined]` only where the
  language requires it (`main` in the binary crates).
