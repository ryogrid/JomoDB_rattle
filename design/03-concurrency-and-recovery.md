# 03. Concurrency and Recovery

This document specifies the protocols. They are the original's
protocols, restated with the rattle mechanisms that implement them.
Normative detail remains in the original design 03/04/05/06.

## 1. Transaction locking — SS2PL No-Wait

- **What is locked.** Individual keys. `get` and `scan_range` take
  shared (S) locks; `put` and `delete_` take exclusive (X) locks.
  `scan_range` S-locks **every key it returns**, while holding the
  leaf read latch (the keys are known only by scanning; see
  `01-architecture.md` section 3 rule 2). A concurrent transaction
  therefore cannot insert, delete, or modify a *returned* key
  until the scanner ends — but keys that do not exist are not
  locked, so **phantoms are possible**: a concurrent insert into
  the scanned range can appear in a later scan of the same
  transaction, and no snapshot is promised. This known, accepted
  gap (original design 06 section 6) yields ANSI REPEATABLE READ,
  not serializability; the port must not claim phantom prevention.
  On a mid-scan conflict, the leaf latch is released first, then
  the transaction is rolled back (key locks released last), and
  the partial result is discarded.
- **Strict two-phase.** All locks are held until commit or rollback
  completes. No lock is released early; no new lock is taken after
  any release (releases happen only at transaction end).
- **No-Wait grant rule.** If a requested lock conflicts with a lock
  held by another transaction (S vs X, X vs S, X vs X; S vs S is
  compatible; a transaction re-locking its own key succeeds, with
  S→X upgrade granted iff it is the sole holder), the requester is
  aborted immediately: its write set is undone, its locks released,
  and the operation returns `Error::TxAborted`. There is no waiting
  for a key lock and therefore no key-lock deadlock and no
  deadlock detector: the grant-or-deny decision is exhaustive
  and exclusive over the holder list (`proofs/NoWait.antt`,
  design/08 section 2.3), so no wait-for edge between
  transactions over key locks can form. That claim is only
  about key locks -- the internal stripe/latch/pool/WAL
  mutex and condvar waits do block, and their deadlock
  freedom is claimed in the conditional form of
  design/12 section 5 (rank-token enforcement plus named
  bridge/progress assumptions); liveness is not claimed
  (abort-and-retry can livelock or starve).
- **Lock table.** Striped hash table (stripe count and hash as in
  the original): each stripe is a `Mutex<HashMap<Key, LockEntry>>`
  where `LockEntry` records holder tx IDs and mode. Striping keeps
  unrelated keys from contending; the stripe mutex is held only for
  table manipulation, never across tree operations or I/O. Stripe
  selection uses the original's own key hash; note rattle
  `HashMap`'s default hasher has a fixed seed, so adversarial keys
  can degrade a stripe's map — use `RandomState` (available in
  std) for the stripe maps if Phase 4 measurement shows it
  matters, and record the choice.
- **Abort semantics.** After `TxAborted`, the `Tx` is finished:
  further operations return `Error::TxNotActive`. The same applies
  after commit/rollback. `NotFound` (get/delete of a missing key)
  does **not** abort; the transaction continues.
- **Read-only transactions** take S locks like any other, write no
  WAL records, and commit/rollback are equivalent (no Commit record
  is appended for a transaction with an empty write set — matching
  the original: the WAL never sees it).

Interaction with latches: the rule is **never wait while holding a
page latch** (`01-architecture.md` section 3 rule 2). `put`/
`delete_`/`get` acquire the key lock before tree descent (so
before-images are read under the key lock); `scan_range` is the
exception, S-locking returned keys under the leaf read latch.
No-Wait acquisition never waits for the key lock, so neither
order creates a key-lock wait-for edge; the latch/mutex waits
themselves follow the rank order of design/12, and internal
deadlock freedom is claimed in the conditional form of
design/12 section 5.

## 2. Buffer pool

- Fixed array of frames, `Options::frame_count` (default 1024).
  Each frame: page bytes, page ID, dirty flag, page LSN, pin count,
  Clock reference bit, and a per-frame `RwLock` latch (decision D4).
- **Fetch protocol (claim/loading).** This is the original's
  audited protocol; the naive version double-loads a page under
  concurrent misses and loses writes (original defect F1), and
  clearing the dirty flag in the wrong order loses write-backs
  (F3). Port it exactly:
  1. Under the page-table mutex, look up the page ID. Hit on a
     resident frame: pin, set reference bit, release the mutex,
     take the frame latch in the requested mode, return guard.
     Hit on a frame in **loading** or **evicting** state: wait on
     the pool condvar (releasing the table mutex) and retry — a
     second load of the same page must never start.
  2. Miss: choose a victim by Clock under the table mutex
     (advance hand, clear reference bits, skip pinned and
     loading/evicting frames; a full revolution with no victim ⇒
     `Error::BufferFull`). **Claim at reservation**: still under
     the table mutex, remove the victim's old page ID from the
     table, insert the requested page ID pointing at the frame in
     loading state, and pin it. From this instant, concurrent
     fetches of either page see the claim and wait or miss
     correctly; the frame cannot be re-victimized.
  3. Release the table mutex. Take the victim frame's write latch,
     write it back if dirty (WAL rule below; the dirty flag is
     cleared **under the table mutex while holding the frame read
     latch** after a successful write, per F3 — never before the
     write, never without the latch, so a concurrent modifier
     cannot have its dirty mark erased), then read the requested
     page into the frame (`read_at`), verify its checksum
     (`Error::Corrupt` on failure during normal operation; no
     rebuild is attempted outside open; the claim is then unwound
     and waiters woken to retry/fail consistently).
  4. Under the table mutex, transition loading → resident, wake
     condvar waiters, release; take the latch in the requested
     mode and return the guard. Pin precedes latch throughout, and
     the table mutex is never held while waiting on a frame latch
     or doing I/O — that ordering is what keeps fetch deadlock-free
     against latch holders that need the table mutex.
  `fetch_new(page_id)` is the allocation variant: same claim, but
  the frame is zero-formatted in memory with no disk read (the
  page does not exist on disk yet) and starts dirty.
- **WAL rule.** Before a dirty page is written back, the WAL is
  flushed up to the page's page LSN (`flush_up_to(page_lsn)`). Page
  LSNs are stamped with the **end offset** of the modifying record
  (see section 3), so the flush covers that record. Only then is
  the page written (`write_at`) — and the DB file is *not* synced
  per write-back (no-force); sync happens at shutdown and where the
  original syncs.
- **Steal/no-force.** Dirty pages of uncommitted transactions may be
  evicted to disk (steal); commit does not force data pages out
  (no-force), only the WAL. Recovery (section 4) is what makes this
  sound.
- The pool spawns no background writer thread. Write-back happens
  on eviction and at shutdown, on the calling thread. (Drop
  performs no write-back; see `07-io-claims.md` section 4.)

`BufferFull` aborts the requesting transaction (rollback, locks
released), like a lock conflict but with its own error code.

## 3. WAL log manager

Two mutexes with disjoint roles, so a sync never blocks an append:

- **Append mutex** guards the in-memory append buffer (256 KiB) and
  position state: `buffer_base_lsn`, `next_lsn`, `written_lsn`,
  `flushed_lsn`, with invariant
  `flushed_lsn <= written_lsn <= next_lsn`. Held only for in-memory
  work, never across file write or sync.
- **Flush mutex** serializes flushers; may be held across
  write+sync. Appends never take it.

Protocol (identical to the original design 05 section 4):

- Records are encoded (including CRC) by the caller, outside both
  mutexes. `append` reserves the LSN and copies the bytes in
  atomically under the append mutex. If the record does not fit,
  the appender claims the whole buffer (swap under mutex), writes
  the claimed bytes outside the mutex (no sync), then retries.
  At most one out-of-buffer write (claim write or oversized-record
  direct write) is in flight; its range is tracked under the append
  mutex with a `Condvar`, and `written_lsn` advances only over
  contiguous completed ranges.
- `flush_up_to(lsn)`: the effective target is
  `min(lsn, next_lsn)` (a caller can never flush past what has
  been appended). Take flush mutex, then append mutex; fail fast
  on sticky I/O error; return early if `flushed_lsn` already
  covers the target (incidental group commit — a commit flush
  carries every record buffered up to its Commit record, including
  other transactions'); wait on the condvar while an in-flight
  out-of-buffer write intersects the target range; copy out the
  buffered prefix, release append mutex, `write_at` + `sync_all`
  the WAL file; re-acquire append mutex, re-read position state,
  advance `written_lsn`/`flushed_lsn` (never beyond `written_lsn`),
  drop the flushed prefix from the buffer by offset. A claim write
  and a flush write may write the same bytes twice; that overlap
  is benign (identical bytes at identical offsets) and is part of
  the original protocol, not a bug to optimize away.
- **Oversized records** (larger than the append buffer; impossible
  for legal records per `02-storage-format.md` section 8, handled
  for completeness): the appender first claims and drains the
  current buffer (so the buffer is empty and `buffer_base_lsn`
  has advanced to `next_lsn`), reserves the record's range, and
  writes it directly as the single in-flight out-of-buffer write.
- **Write failure is sticky.** A failed out-of-buffer write or flush
  records a sticky I/O error — stored as `ErrorKind` +
  `raw_os_error()`, since `io::Error` is not `Clone`, and
  reconstructed on each report; from then on appends and flushes
  fail fast with it, waiters wake and fail with it, and the `Db`
  is **poisoned**: `Db::begin` returns `Error::Io` and operations
  on still-active transactions return `Error::Io`, until the
  database is reopened. There is no retry: once the log has a
  hole, no later byte can join the contiguous written prefix.

Runtime logging order per `put`/`delete_`:

1. Validate arguments (key/value size classes that need no tree
   state). Validation failure leaves the transaction active
   (`04-api-and-repl.md` section 1.1).
2. Acquire the X key lock (conflict ⇒ abort before logging).
3. Descend and read the current value (before-image) and the
   target leaf's high key; check the per-operation value limit
   `V <= 4026 - K - HK`. A per-operation `ValueTooLarge` detected
   here — after the lock, before any WAL append or tree change —
   leaves the transaction active and untouched.
4. Append the Update record; record key + before-image in the
   transaction's write set.
5. Apply to the tree page; stamp page LSN with the record's **end
   offset**; mark dirty.

**Put atomicity.** Step 5 can still fail after the WAL append
(split needs a frame ⇒ `BufferFull`; the leaf changed between the
before-image descent and the apply descent — they are the same
descent under the leaf write latch in the port, so the high key
cannot change underfoot, but a split can still move the entry).
The rule: once the Update record is appended, the operation is
part of the transaction; any failure in step 5 aborts the whole
transaction and runtime rollback undoes the write set **including
this operation's before-image** (undo is by key, idempotent
whether or not step 5 partially applied). The residual
split-placement `ValueTooLarge` — value legal for the target leaf
but not placeable after split redistribution — likewise aborts
the transaction; it is not a validation error and does not leave
the transaction alive. No failure mode leaves an appended Update
record whose transaction continues as if the operation had not
happened.

**Commit:** append Commit record, `flush_up_to` its end (write +
sync), only then report success and release locks. If append/flush
fails: transaction marked aborted, locks released, no runtime
rollback attempted, Db poisoned; the WAL at next recovery decides
the outcome.

**Rollback** (explicit or forced): if the write set is empty
(read-only transaction), write **no Abort record** — the WAL never
saw the transaction — and simply release locks. Otherwise append
the Abort record first, then undo the write set in reverse order
via before-images through normal tree operations, stamping
undo-dirtied pages with the Abort record's end offset (so the WAL
rule forces the Abort record out before any undo page). The Abort
record is not synced synchronously. If the Abort append itself
fails (poisoned log), undo still proceeds, stamping pages with
the transaction's **last record end offset** instead, so the WAL
rule still orders the undo pages after everything the transaction
logged. Undo operations that fail with `BufferFull` are
**retried** (original defect F2): an aborted transaction's writes
must not remain visible in-process because undo could not get a
frame. Any other undo failure leaves the transaction in a
**pending-undo** state (`TxPhase::Aborting`): the not-yet-undone
write-set entries are retained, key locks stay held, and a later
abort attempt (rollback retry, shutdown force-abort) resumes
the undo; the Abort record is appended at most once. Dropping
a writing `Tx` also lands in pending-undo, without attempting
the undo (drop does no I/O; `07-io-claims.md` section 4).
Release locks only once undo completes.

**Shutdown:** enter closing (`DbClosed` from here on, taking
precedence over `TxNotActive`), force-abort active transactions
via the registry (Abort records only for non-empty write sets),
verify zero active, write back all dirty pages, sync DB file,
append one Checkpoint record, flush WAL past it, close files. The
Checkpoint record certifies the flush that precedes it; it is
never written before that flush, and **not written at all unless
the force-abort pass, write-back and sync all succeeded** (H1).
A failed force-abort — including pending undo — returns before
any later step, files left open and the tree not closed, so a
shutdown retry re-attempts the undo; only a fully successful
abort pass proceeds to certification. The registry holds strong
references to not-yet-finished transaction states (finished ones
pruned), so pending undo survives the Tx handle being dropped.

## 4. Recovery

Runs inside `Db::open`, before the handle is returned. The WAL is
the only authority on what committed.

- **Phase 1 — analysis.** One forward **streaming** scan from
  offset 0 (the WAL is never truncated and must not be read whole
  into memory; records are decoded from a bounded buffer),
  verifying CRCs; stop at the first incomplete/CRC-failing record
  (torn tail). Build: `committed` (tx IDs with a Commit record),
  losers (tx IDs with Updates but no Commit), `last_checkpoint_lsn`,
  `max_tx_id`, and `valid_log_end`. New appends after recovery
  start at `valid_log_end`, overwriting the torn tail; the file is
  not truncated as an operation.
- **Phase 2 — redo.** Replay forward starting at
  `last_checkpoint_lsn` (0 if none). For each Update of a committed
  transaction, apply its after-image through the tree as a raw
  internal operation (no locks, no new WAL records), stamping pages
  with the record's end offset. After-images are absolute, so redo
  is idempotent. Starting at the checkpoint is sound because no
  transaction spans a shutdown checkpoint and pre-checkpoint effects
  are already durable in the DB file.
- **Phase 3 — per-key undo.** For each key that no committed
  transaction wrote within the replayed segment, restore the
  before-image of the **first** Update for that key in the segment.
  (Not a prev-LSN chain walk: a runtime-aborted loser's
  before-images are stale for keys later rewritten and committed;
  the per-key rule is the original's corrected algorithm — port it
  exactly.) Keys with a committed writer are final after redo and
  untouched here. Pages dirtied by recovery undo are stamped with
  `valid_log_end`, so the WAL rule can never demand a flush past
  the valid prefix before they are written back.
- **Crash during recovery** is safe: recovery writes no WAL
  records, its tree changes are ordinary dirty pages, and re-running
  the three phases is idempotent.
- After recovery the buffer pool starts empty of recovery state,
  recovered pages flush lazily, `next_tx_id` is seeded above both
  the meta counter and `max_tx_id`, and normal operation begins.
  No recovery-complete marker is written.

## 5. Torn-page rebuild

If open detects a corrupt DB page — meta page fails decode or
short-reads, root page fails checksum/structural pre-check or
short-reads (split crash: a reachable PageId whose page was never
written), or recovery returns `Error::Corrupt` (including a
split-placement `ValueTooLarge` during replay, mapped to
`Corrupt`) — and analysis produced a non-empty valid WAL
prefix (`valid_log_end > 0`), `Db::open` rebuilds automatically.
The WAL is flushed before replay/rename, so the prefix the
rebuilt file is certified against is durable first.

1. Build a fresh DB file at `<path>.rebuild` (discarding any
   leftover), initialized as at creation, `next_tx_id` seeded past
   the WAL maximum.
2. Replay the WAL valid prefix **from offset 0** (checkpoint start
   does not apply to a fresh file), applying only committed
   after-images. No undo phase: losers are never applied. No new
   WAL records.
3. Write back all dirty pages of the rebuilt file; sync it.
4. Atomically `rename` it over the original; sync the containing
   directory.
5. Proceed with normal open/recovery against the rebuilt file.

Guard rails, as in the original: an empty valid prefix refuses the
rebuild (the original `Error::Corrupt` stands — a rebuild must not
fabricate an empty database); file-geometry errors and structural
inconsistency in a checksum-valid meta page do not trigger it; only
one rebuild attempt per open; a checksum failure during normal
operation returns `Error::Corrupt` with no rebuild (reopen is what
rebuilds). A torn page that open never reads is not detected at
open and surfaces at first access — accepted, documented behaviour.

Rattle std provides `rename` and directory fsync, so the atomic
replace protocol needs no FFI. The `.rebuild` file is the only
transient third file, and only during open.

## 6. Poisoned Db and error summary

| Situation | Result |
|---|---|
| Lock conflict | requester rolled back, `Error::TxAborted` |
| No evictable frame | transaction rolled back, `Error::BufferFull` |
| WAL write/sync failure | sticky error, Db poisoned, `Error::Io` thereafter until reopen |
| Commit flush failure | tx aborted, no runtime rollback, Db poisoned, `Error::Io` |
| Page checksum failure at runtime | `Error::Corrupt`, no rebuild |
| Page checksum failure at open, WAL valid prefix non-empty | automatic rebuild, open proceeds |
| Exactly one of DB/WAL file exists | `Error::Corrupt` |
| Operation after shutdown begins | `Error::DbClosed` (precedence over `TxNotActive`) |
| Operation on finished Tx (Db open) | `Error::TxNotActive` |
| Validation error (`InvalidArgument`/`KeyTooLarge`/per-op `ValueTooLarge`) | transaction stays active |
| `NotFound` | transaction stays active |

The full error-liveness table is in `04-api-and-repl.md`
section 1.1.
