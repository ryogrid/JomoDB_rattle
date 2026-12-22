# 12. Internal deadlock freedom (Phases A + B1-B3)

Status: Phases A, B1, B2 and B3 landed (B2+B3 in one
combined commit; the edits were mixed in one tree and
gated together, so phase separation is not preserved
in commit history). The abstract wait-for acyclicity
theorem is proved (`specs/Deadlock.antt`,
`proofs/Deadlock.antt`), the lock/wait inventory and
rank order below are audited against the code, the
real hang risks the audit found are fixed (section 7),
and every internal lock class is contract-enforced by
the rank token in `src/rank.rt`: leaf/lower locks
(B1), stripe/registry/shape/master and frame latches
(B2), and TxState/lifecycle/close (B3). There is no
boundary mint; `entry` is the only mint, at
public-entry/Drop/test-driver/pre-publication points
holding no internal lock, enumerated by the sealing
audit. The conditional claim of section 5 is the
running-system claim, with its bridge assumptions
named there; livelock/starvation are excluded.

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
  not a set of classes: descent parent → child and scan /
  move-right coupling left → right are the sub-potential
  edges of the abstract model (section 4). Split →
  unpublished sibling (freshly allocated, uncontended)
  and eviction/load frame latches are **not**
  sub-potential edges: they are non-blocking by the pin
  protocol. A victim is pin-claimed under pool state
  with pin_count 0, so no guard — hence no latch holder
  — exists for it when write-back takes its read latch;
  a loading frame's write latch is taken before any
  guard for the page is handed out, and concurrent
  fetches wait on `load_cv`, not on the latch. No
  wait-for edge is contributed by either. The
  prepared-root write latch held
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
trace model. A wait step's source is **any** lock
instance the blocked thread holds, not only its highest:
a thread holding frame + flush that blocks on log_state
contributes an edge from each held node, and acyclicity
needs the waited node below *every* held node. That is
why the Phase B token level is the **minimum** held
rank, acquisition requires the new rank strictly below
that minimum, and release restores exactly the previous
minimum through the linear save issued at acquisition
(stack discipline contract-enforced by the save's
linearity and the exit requires; section 8). A single
current level is sound only under that reading.
Condvar reacquisition is likewise below every retained
lock, which the original acquisition already discharged
and `wait_at` re-states. Frame sub-potentials are
asserted to exist per structural edge kind (descent
decreases level, coupling moves right along the sibling
chain with strictly increasing high key — both now
runtime-guarded, section 7), not defined from page ids;
split-sibling and eviction/load latches contribute no
edge at all (pin protocol, section 3). Phase B replaces
the audit half of this bridge with token contracts; the
frame sub-potential existence and the thread-to-step
reading remain documented bridge, not contracted.
Frame latches use `enter_frame` (requires level at or
above frame rank, refusing the reversed
stripe-or-lower -> frame edge; sets level to frame
rank): frame-to-frame order is the sub-potential
bridge, a guard carries its acquisition save, implicit
Drop converts that save to a frame-rank token for the
unpin and leaves the caller token at frame rank (a
conservative stale level), and explicit release
restores the saved level capped at TxState rank so a
sibling guard still held cannot be followed by a
TxState-or-above acquisition. The scan visitor
receives the token at frame rank and its contract
requires it to restore frame rank; the tx visitor's
acquire/validate are No-Wait bundle operations under
the leaf latch.

## 5. Claim statement (precise, conditional)

**Phase A claim (landed):** the abstract wait-for model
above is acyclic (machine-checked); the inventory and
rank order above match the code as audited; the
no-notifier waits and self-reference deadlock found by
the audit are fixed (section 7). No claim is made that
the running system follows the rank discipline.

**Phase B claim (landed, conditional):** if (i) every real blocking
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

Named bridge assumptions the claim rests on, beyond
(i)–(iv): **structural validity** of the B-link shape
the sub-potential reads (descent child exactly one level
below parent, move-right/scan high keys strictly
increasing — runtime-guarded since B1, section 7, so a
violation is `Corrupt`, not a hang); the **pin protocol**
(eviction victim pin-claimed with no latch holder, load
latch taken before any guard exists — section 3);
**retained-fragment uniqueness** (one retained watermark
fragment; its holder never waits on a restore waiter,
and the restore learn retry is bounded with a poison
exit — section 6); **RwLock fairness excluded** (a
reader stream may starve a writer; the claim is
deadlock, not starvation, freedom); and **I/O
completion** (a positioned write/sync eventually returns
success or error; a hung device is outside the claim).

## 6. Wait inventory

Condvar waits (all release only the named mutex;
retained higher locks are the reacquire edge's source):

| Wait | Predicate | Notifiers | Retained |
|---|---|---|---|
| pool `load_cv` (buffer_pool.rt) | page not loading/evicting | load completion, load unwind (`notify_all` both) | caller locks (e.g. scan leaf latch, TxState) |
| log `cv`: in-flight write (append) | no write in flight | spill/direct completion and error | TxState / close as caller holds |
| log `cv`: retained absent (take/flush) | retained present | `restore_retained` install | flush (flush path) |
| log `cv`: restore wait | retained absent | every take site (Phase A fix) | none in log layer |
| restore learn retry (not a cv wait) | retained bounds ≥ taken bounds | auth monotonicity via learn; bounded: learn error or 8 learns without bounds → sticky poison, fragment dropped, waiters exit on sticky (B1 fix) | flush (flush caller) / caller locks |
| take_retained on poisoned log | retained present or sticky set | restore poison exit notifies; `None` returned instead of waiting, caller clears its claim and fails with the sticky error (B1 fix) | caller locks |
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

Found by the independent Phase A review, fixed in B1:

5. **Oversized direct-write buffer-base clamp could
   silently misalign.** Completion clamped the realigned
   base to the written prefix; if the retained bound
   lagged (the completion learn result was discarded at
   both append completion sites), the base stayed below
   the buffered records' start and every later flush
   copy was misaligned into the geometry poison. The
   base now moves to the record end once the written
   prefix reached it; a written prefix short of it
   poisons sticky and fails the append without moving
   the base (the poisoned geometry is never copied
   from: every later append/flush fails on the sticky
   error first), the spill completion checks the same
   short-advance, and learn failures are threaded into
   `restore_retained`'s sticky instead of discarded.
6. **`restore_retained` learn loop was an unbounded
   spin** holding `flush_mutex` on the flush path if
   learn kept failing or auth bounds never reached the
   taken bounds. It is now bounded (learn error, or 8
   learns without the bounds met): poison sticky, notify
   all, drop the fragment without installing it below
   the taken bounds; `take_retained` and the flush waits
   exit on the sticky error. Reachable states never
   learn at all (retained uniqueness, section 6).
7. **Corrupt cycles beyond self-reference** (ancestor
   child links, right-link rings) looped forever.
   `locate` now guards descent child level exactly one
   below the parent, move-right same level with strictly
   increasing high key; scan guards leaf level 0,
   strictly increasing high keys, and an empty high key
   with a right link. Violations return `Corrupt`.
   Valid structure under concurrent splits satisfies the
   guards (levels immutable; a right sibling's high key
   exceeds the held page's, and the held latch prevents
   the held page splitting mid-coupling).

## 8. Phase B: rank-token threading

### B1 (landed): token infrastructure + leaf/lower locks

`src/rank.rt` (sealed, `pub(crate)`): `RankToken` is
linear (not Copy/Clone, no Default, private level
field), minted only by `entry()` (no internal lock held:
public entry, pre-publication wiring/recovery, test
driver — each site states why) and `boundary(level)`
(interim mint at a not-yet-tokenized caller, level =
audited minimum held rank, conservative). The level is
the minimum held rank (section 4): `enter(rank)`
requires `rank < level`, sets the level to `rank`, and
issues a linear `RankSave`; `exit(save)` requires the
saved level above the current level and restores it
exactly, so out-of-order exits strand the inner save
and are refused. Fused helpers: `lock_at`/`unlock_at`
(Mutex), `read_at`/`unlock_read_at`,
`write_at`/`unlock_write_at` (RwLock — explicit unlock,
never drop-release; a dropped guard strands the token
at the lock's rank and the caller's restored-level
ensures refuse it), `wait_at` (Condvar: token at the
condvar mutex's rank, save above it re-stating the
reacquire edge below every retained lock). KeyedMutex
sites use enter/exit around the `.with` closure; the
closure can capture `&mut RankToken` for nested
acquisitions when B2 needs it (agree/auth closures are
leaves and do not). Every token-taking function states
`requires level > <highest rank acquired>` and
`ensures level restored`, so a reversed acquisition —
at or above any held rank — is refused by the verified
build, while I/O under a guard stays legal.

Converted in B1 (75 acquisition sites): agree sources
(split_scratch/take, enter/exit), auth_wal/auth_db
(enter/exit nested inside wal_file/db_file holds and
standalone learn/take), db_file/wal_file, meta
(allocate/set_root hold meta across the write_page
chain), root latch read/write (set_root nests below the
root write hold), pool state + `load_cv` wait, log
state/flush/test mutexes + log cv waits (flush held
across waits, log_state reacquire below it; test
mutexes token-threaded, no exception). Token threaded
through B1-internal call chains (flush → disk
write/flush/learn → auth; write-back → flush_exact →
log → WAL → auth; meta → write_page → auth_db;
append → agree/log/WAL/auth). Sealing audit extended
(`tests/sealing-audit.sh` section 3b): raw
`.lock()/.read()/.write()/.wait()` outside `rank.rt`
must be exactly the B2/B3 classes (frame latch, stripe,
TxState, lifecycle, close); disk auth `.with` count
equals its enter count; boundary/entry mints only at
the enumerated sites, each boundary with a TODO(B2/B3)
marker; `park_timeout` only in tx.rt.

Interim boundary tokens (18 sites, to be removed by
B2/B3 — the level is an audited assertion about the
caller, not yet contract-proved):

- tree frame rank (12): root_page_id, swap_root_page_id,
  locate fetch, scan coupling fetch, split allocate_page
  ×5, split-chain fetch_new ×2, root-install
  flush_guard/sync_db. (fetch_new after allocate reuses
  that site's token.)
- PageGuard Drop frame rank (1): Drop cannot take a
  token; the guard's latch rank is the conservative
  bound for unpin's pool_state acquisition. B2: the
  guard carries its save/token.
- db close rank (1): shutdown, close guard held for the
  whole protocol, token threaded through its B1 calls.
- db lifecycle rank (1): begin's sticky_error under the
  lifecycle guard.
- tx TxState rank (3): append_record, check_usable,
  commit flush_exact, each under the TxState mutex.

Entry tokens (8 library sites): disk open/create and
rebuild initialization, recovery analysis read, db
build_inner/reclaim_inner/open_existing_once/
rebuild_from_log wiring and open paths, Db::open
close_files — all pre-publication or public-entry with
no internal lock held. Test-driver entry tokens are in
the unproved test helper only.

B1 explicitly does **not** claim running-system
deadlock freedom: the B2/B3 classes above are still
audited, not enforced, and boundary levels are audited
assertions.

### B2/B3 (landed, combined commit)

- B2: stripe (lock_manager bundle operations and
  take_stripes), registry/shape/master (brand helpers,
  nested registry -> shape -> master in
  root_publication, closure rank requires/ensures),
  frame latches (`enter_frame`/`read_frame`/
  `write_frame`, guard-carried save, Drop unpin under
  the derived frame token, explicit release capped at
  TxState rank, internal non-escaping latches restored
  exactly), tree token threading (locate/get/lookup/
  put/erase/scan/split/post/install), and the scan
  visitor closure receiving the token at frame rank
  with a restore-to-frame postcondition.
- B3: TxState (public Tx methods and Drop mint entry
  and lock TxState through the token; helpers require
  level at or above frame rank so scan-visitor
  acquire/validate under the leaf latch are legal),
  lifecycle and close (begin/shutdown/registry
  snapshot/force-abort threaded; force-abort unlocks
  TxState explicitly so the token returns to close
  rank each iteration). BufferFull park: the token is
  at TxState rank, or frame rank after a tree step,
  across `park_timeout` (on the shutdown path the same
  abort runs under TxState acquired below close);
  bounded exit per entry by the deadline, no wait-for
  edge, success not guaranteed, and held locks do not
  block pin-releasers because key-lock requests are
  No-Wait denied.
- Every boundary mint is removed and the `boundary`
  constructor deleted; the sealing audit
  (`tests/sealing-audit.sh` section 3b) has no
  exception list for production modules: no raw
  `.lock()/.read()/.write()/.wait()` outside
  `rank.rt` (disk file-options builder calls excepted
  as non-locks), KeyedMutex `.with` inside enter/exit
  pairs, entry mints only at stated
  public-entry/Drop/test-driver/pre-publication
  sites, `park_timeout` only in tx.rt production
  code. Mutation check: reversing `enter`'s requires
  is refused by the verified build (exit 1), reverted
  byte-exact.

## 9. Trusted base

Phases A and B1-B3 add no axioms, no user `Owns`, no
`#[unconfined]` to the library or CLI (the only
`#[unconfined]` in the tree remains the pre-existing
one in the proved=False test helper). The abstract
theorem trusts only the existing base (rattle compiler,
std contracts, AnTT). The audit half trusts the
inventory above against the code at the Phase A commit;
Phase B's sealing audit is what keeps that true as the
code changes.
