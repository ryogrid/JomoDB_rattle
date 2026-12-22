# 12. Internal deadlock freedom (Phase A)

Status: Phase A landed. The abstract wait-for acyclicity
theorem is proved (`specs/Deadlock.antt`,
`proofs/Deadlock.antt`), the lock/wait inventory and rank
order below are audited against the code, and the real
hang risks the audit found are fixed (section 7). **The
running system is not yet claimed deadlock-free**: no
contract ties a real `Mutex`/`RwLock`/`Condvar`
acquisition to the abstract model. That tie is Phase B
(rank-token threading, section 8). Until Phase B lands,
internal deadlock freedom remains a design property
audited against this document plus stress tests, now with
a machine-checked acyclicity core and the known
no-notifier waits removed.

This extends, and does not replace, the key-lock claim:
No-Wait key locking already proves no wait-for edge
between transactions over key locks (`proofs/NoWait.antt`,
design/08 section 2.3). This document covers everything
else a thread can block on: internal `Mutex`/`RwLock`/
`KeyedMutex`, the two condvars, and the `BufferFull`
abort-undo park-retry, which is explicitly in scope.

(Numbering note: `design/11` is the abstract-model note,
so this is `design/12`.)

## 1. Why not the toolchain's leveled locks

Rattle's std has leveled `Mutex`/`RwLock` and a total
`main` deadlock theorem for programs that use only them.
It does not apply here, for three independent reasons:

- I/O under a leveled guard is forbidden; this crate
  does positioned file I/O and sync under guards by
  design (flush under `flush_mutex`, write-back under a
  frame latch, meta write under the root latch).
- `KeyedMutex` — which carries every ghost-fragment
  owner (master, registry, shape, agree sources, auth
  sessions) — has no leveled form.
- `Condvar::wait` requires an unleveled guard; both
  condvars here wait on unleveled mutexes.

So a total-`main` proof is impossible as the code
stands, and converting would be a redesign of the I/O
and fragment architecture, not a proof phase. The
achievable shape, prototyped before Phase A, is
**rank-token contract enforcement**: a zero-size token
whose level is a contract-visible natural, threaded
through lock sites with `requires`/`ensures` so that
acquiring a lock at or above the token's current level
is refused by the verified build, while I/O under a
guard stays legal. Combined with the abstract
acyclicity theorem (section 4), a sealing audit (no
lock site outside the token discipline), and an informal
bridge in the style of the abstract-trace model, that
is the Phase B claim. Phase A lays the foundation:
inventory, ranks, theorem, hang fixes.

## 2. Lock inventory

Every blocking primitive in the library crate
(`crates/jomodb/src/`; the CLI and test helper are
outside the verified surface, and their mutexes are
test-driver only):

| Lock | Kind | Owner / site |
|---|---|---|
| `close_mutex` | `Mutex<()>` | `DbInner` (db.rt); shutdown only |
| lifecycle | `Mutex<Lifecycle>` | `DbInner` (db.rt) |
| `TxState` | `Mutex<TxState>` per tx | tx.rt handle state |
| frame latch | `RwLock<TreePage>` per frame | buffer_pool.rt `Frame` |
| stripe | `Mutex<StripeState>` ×64, one at a time | lock_manager.rt |
| registry | `KeyedMutex<RegistryState>` | buffer pool / tree / lock manager (Arc) |
| shape | `KeyedMutex<ShapeState>` | tree.rt |
| master | `KeyedMutex<MasterState>` | Arc-shared; always last in exchanges |
| root latch | `RwLock<PageId>` | tree.rt; read side copies the id only |
| meta allocator | `Mutex<MetaPage>` | disk.rt |
| pool state | `Mutex<PoolState>` | buffer_pool.rt; table work + `load_cv` waits |
| agree source | `KeyedMutex<AgreeSourceState>` ×2 | log manager, buffer pool; leaf locks |
| test flush | `Mutex<Vec<u64>>`, `Mutex<bool>` | log_manager.rt test observation/injection |
| `flush_mutex` | `Mutex<()>` | log_manager.rt; held across flush waits |
| log state (append) | `Mutex<LogState>` | log_manager.rt |
| WAL file | `Mutex<DiskWalFile>` | disk.rt |
| auth WAL | `KeyedMutex<AuthWalState>` | disk.rt |
| DB file | `Mutex<DiskDbFile>` | disk.rt |
| auth DB | `KeyedMutex<AuthDbState>` | disk.rt |

Key locks are not in this table: they never block
(No-Wait grant-or-deny, already proved).

## 3. Rank assignment

Candidate linear order, highest (taken first, held while
acquiring lower) to lowest. This is the order audited
in design/10 section 3.4, made total; the numeric
classes are `specs/Deadlock.antt` `rank_*`.

```
close > lifecycle > TxState > frame > stripe > registry
  > shape > master > root > meta > pool_state > agree
  > test > flush > log_state > wal_file > auth_wal
  > db_file > auth_db
```

Notes on the non-obvious placements:

- **Frame is one class with a structural sub-order**,
  not a set of classes: descent parent → child, scan /
  move-right coupling left → right, split → unpublished
  sibling (freshly allocated, uncontended), eviction
  write-back → pin-claimed victim (claimed under pool
  state, never a page the holder has latched). In the
  abstract model this is the sub-potential of the wait
  node (section 4). The prepared-root write latch held
  through flush/swap/publication (design/10 Critical 2)
  is a frame-class hold whose outgoing edges (agree,
  flush, wal/auth, db/auth, pool state, root, meta,
  registry, shape, master) are all to lower classes.
- **Master is last among exchange owners** but above
  root/meta/pool/agree/flush/log/file classes: no path
  acquires anything while holding master, and master is
  never held across I/O or a condvar wait.
- **Root below master**: descent releases the root read
  latch before fetching the root frame, so there is no
  root → frame edge to cycle with the installer's
  frame → root edge. Root write → meta → db_file/auth_db
  only.
- **Pool state below meta, above agree/flush**: pool
  state is held only for table work and `load_cv` waits;
  fetch pins under pool state and latches after releasing
  it; claim-time registry → master happens with pool
  state released. Write-back under a frame latch goes
  frame → flush/log/wal and frame → db, then frame →
  pool state for the dirty clear, all downward.
- **Agree sources are leaf locks** with named incoming
  edges (lifecycle, close, frame) and no outgoing edge;
  scratch fragments are split before append/flush
  mutexes, so there is no flush/log_state → agree edge.
- **Test flush mutexes** sit between agree and flush:
  taken briefly at `flush_exact` entry, never held
  across another acquisition. They are in the order so
  the inventory is total, not because they contend.
- **flush > log_state > wal_file > auth_wal** and
  **db_file > auth_db**: append/flush release log_state
  before the WAL wrapper write/sync; the auth fragment
  meeting is inside the wrapper, after the file mutex.

Edges that would break the order and are audited absent
(design/10 section 3.4 has the full graph): lifecycle
taken while holding TxState/master; stripe → TxState;
registry/master/shape → frame/stripe/pool; pool state →
registry/master/frame; log_state → flush; file/auth →
anything.

## 4. Abstract model and theorem

`specs/Deadlock.antt` models a wait node as
`(rank class, sub-potential)` with lexicographic order;
only frame latches use a nonzero sub-potential. A
`WaitStep` is one of:

- `acquire_step`: blocking acquisition while holding a
  higher node;
- `condvar_reacquire_step`: condvar wake reacquiring the
  condvar's mutex while retaining higher locks (flush
  across log `cv`, leaf latch across `load_cv`) — an
  ordinary rank edge from the retained node;
- `frame_step`: structural frame edge, sub-potential
  strictly decreasing within the frame class.

`proofs/Deadlock.antt` proves, by induction on the path
(`path_decreases`), that the last node of any finite
`WaitPath` is strictly smaller than the first, hence
`no_wait_cycle` (no path from a node to itself) and
`no_closing_step` (no path plus a closing step). The
BufferFull park contributes no edge (`ParkEdge` is
empty, `park_no_outgoing`) and its step shape is
deadline-bounded (`park_exits_at_deadline`).

Mutation check (Phase A gate, scratch only, reverted):
reversing the decrease in `WaitEdge` makes
`no_wait_cycle` unprovable and the verified build
refuses it. Recorded in TODO.md with the phase evidence.

The bridge is informal, exactly as for the abstract
trace model: a real blocked thread is read as holding
its highest held node and waiting on the node it blocks
for; frame sub-potentials are asserted to exist per
structural edge kind (descent decreases level, coupling
moves right along the sibling chain, split sibling is
unpublished, eviction victim is pin-claimed and not
self-held), not defined from page ids. Phase B replaces
the audit half of this bridge with token contracts; the
frame sub-potential existence and the thread-to-step
reading remain documented bridge, not contracted.

## 5. Claim statement (precise, conditional)

**Phase A claim (landed):** the abstract wait-for model
above is acyclic (machine-checked); the inventory and
rank order above match the code as audited; the
no-notifier waits and self-reference deadlock found by
the audit are fixed (section 7). No claim is made that
the running system follows the rank discipline.

**Phase B target claim:** if (i) every real blocking
acquisition follows the rank order of section 3
(token-enforced, sealing-audited), (ii) every frame
structural edge admits a decreasing sub-potential
(bridge, section 4), (iii) condvar predicates progress
— every waiter is eventually woken with its predicate
true or with the sticky error (section 6 wait table;
this is a liveness assumption on notifiers and I/O
completion, not a rank fact), and (iv) the scheduler
eventually runs runnable threads, then no set of
threads is deadlocked on internal locks, condvars, or
the BufferFull park. Fairness is excluded: a thread may
wait arbitrarily long, abort-and-retry may livelock or
starve, and BufferFull retry success is not guaranteed
(section 6). A second process on the same files remains
excluded, as everywhere in this crate.

## 6. Wait inventory

Condvar waits (all release only the named mutex;
retained higher locks are the reacquire edge's source):

| Wait | Predicate | Notifiers | Retained |
|---|---|---|---|
| pool `load_cv` (buffer_pool.rt) | page not loading/evicting | load completion, load unwind (`notify_all` both) | caller locks (e.g. scan leaf latch, TxState) |
| log `cv`: in-flight write (append) | no write in flight | spill/direct completion and error | TxState / close as caller holds |
| log `cv`: retained absent (take/flush) | retained present | `restore_retained` install | flush (flush path) |
| log `cv`: restore wait | retained absent | every take site (Phase A fix) | none in log layer |
| log `cv`: flush intersecting write | no intersecting in-flight write | spill/direct completion and error | flush |
| log `cv`: sticky/geometry | — | removed in Phase A: sticky `Corrupt` instead of waiting (section 7) | — |

Predicate-progress reading: each remaining wait's
predicate is made true by a named notifier on a path
that does not wait on the waiter (completion paths hold
no lock the waiter retains except log_state/pool state,
which the wait releases; the retained-token holder never
waits for the restore waiter, since take now notifies).
That reading is audit, and assumption (iii) of the
Phase B claim.

**BufferFull park** (tx.rt abort undo): the parked
thread holds its TxState mutex and key locks (plus
close_mutex on the shutdown force-abort path) and no
frame/stripe/registry/master/pool/log lock. It parks
with `park_timeout`, backoff 100 µs doubling to a 2 ms
cap, deadline 10 s per write-set entry, no unpark in
production. Claim shape: bounded exit per entry modulo
the duration of the last undo attempt after the final
wake; the held locks do not block pin-releasers, because
key-lock requests against the parked transaction are
No-Wait denied, not queued; success is not guaranteed —
under sustained contention the entry can exhaust its
deadline and stay pending-undo for a later retry
(starvation/livelock boundary, excluded from the claim).

## 7. Hang risks found and fixed in Phase A

Behaviour-preserving except hang → error:

1. **Log geometry defensive waits had no notifier**
   (append ×3, flush geometry, flush copy-length).
   Legal records are ≤ 9,107 B against a 256 KiB buffer,
   so the oversized path is unreachable in production
   configuration, but small-capacity test configuration
   reaches it, and a geometry state no notifier can
   clear is a hang by construction. These now poison
   the log with sticky `Corrupt` and return it (the
   `flush_exact` past-`next_lsn` precedent), waking all
   waiters. Reachable states never take these branches:
   with nothing (intersecting) in flight, buffer geometry
   is exact.
2. **Oversized direct-write completion did not advance
   `buffer_base_lsn`**, despite the file header promising
   realignment. Records appended during the direct write
   then sat in a buffer whose base named the oversized
   record's begin, misaligning every later flush copy
   into the geometry wait of (1). Completion now
   advances the base past the record, clamped to the
   advanced written prefix. Regression test: small
   capacity, oversized append, append after it, flush
   across both (`test_log`).
3. **Flush advancing written/flushed did not notify**,
   and **retained take sites did not notify** the
   restore wait (predicate `retained.is_none()`),
   which relied on retained-token uniqueness alone.
   Both now `notify_all`.
4. **Corrupt page self-reference** (`right_link` or
   child == the latched page itself) was not excluded
   by validation; move-right/descent/scan coupling would
   re-fetch the held page, self-deadlocking in write
   mode. `locate` (right and child) and scan coupling
   now return `Corrupt` before the re-fetch. Split
   sibling fetches name freshly allocated ids and need
   no check.

## 8. Phase B design (rank-token threading)

- A zero-size token type carrying a contract-visible
  level (natural). Each lock site's helper takes the
  token at level `L`, requires the lock's rank class
  `< L`, and ensures the token returns at `L` (guard
  scope) or at the lock's class for the held region,
  in the shape the prototype proved: reversed order is
  refused, I/O under the guard is allowed.
- Threading order: leaf locks first (agree, auth,
  file), then log/flush, pool state, meta/root, master/
  shape/registry/stripe, frame (with sub-potential as a
  second token component at coupling/descent sites),
  TxState, lifecycle, close. Condvar waits take the
  token at the retained level and reacquire at the
  condvar mutex's class.
- Sealing audit: extend `tests/sealing-audit.sh` to
  grep every `.lock()`/`.read()`/`.write()`/`.wait()`
  site and require each to be inside a token-taking
  helper or on the audited exception list (test-helper
  and CLI mutexes, test flush mutexes).
- BufferFull park: token level at TxState (or close on
  the shutdown path) across the park, with the deadline
  shape stated as ensures where the clock contract
  allows; otherwise call-site inspection, labelled.
- Gate: verified build exit 0, no axioms, no new
  `Owns`/`#[unconfined]`, run-all green, mutation check
  (one reversed acquisition in scratch refused),
  claim wording updated in docs/VERIFICATION.md,
  README, PROOF_ABSTRACT EN+JA.

## 9. Trusted base

Phase A adds no axioms, no user `Owns`, no
`#[unconfined]` to the library or CLI. The abstract
theorem trusts only the existing base (rattle compiler,
std contracts, AnTT). The audit half trusts the
inventory above against the code at the Phase A commit;
Phase B's sealing audit is what keeps that true as the
code changes.
