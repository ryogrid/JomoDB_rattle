# What is formally verified in JomoDB_rattle

This document summarises, in plain engineering terms, what the
formal verification of this port actually establishes — and,
equally important, what it does not. It is a simplification of
the contracts in `crates/jomodb/src/*.rt` and
`crates/jomodb-cli/src/main.rt`; the contracts themselves are
the authoritative statements. Anything described here as
"tested" is covered by the test suites, not by proof.

## Reproducing the verified build

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
```

Bazel 9.3.1 (pinned in `.bazelversion`; bazelisk fetches it)
and a rattle tree are required; `MODULE.bazel` points at the
tree with an absolute `local_path_override`
(`/home/ryo/work/rattle/rattle`) — edit that path if your tree
is elsewhere. The build succeeds only when every proof goal
is discharged. It uses **no axioms**. The rattle source tree
used for development and verification is commit
`3237c1496bb7566637d2bacf51c67d8c984d4e56` ("Initial release";
the compiler has no version number). The plain
`./build.sh` build (`rattle build --unproved`) compiles the
same sources without proof checking and carries no guarantee.

Verification targets are the `jomodb` library crate and the
`jomodb-cli` REPL crate, with AnTT `specs/` and `proofs/`
beside each. `jomodb-test-helper` is deliberately
`proved = False`: it is a test driver outside the verified
surface.

## 1. Safety: no undefined behaviour, bounded arithmetic

This is the largest and most uniform part of the result.
Plain rattle has no runtime checks: integer overflow and
out-of-bounds indexing are proof obligations, not panics.
In the verified build, every such obligation in the library
and the CLI is discharged. Concretely, for all inputs —
including corrupt on-disk pages, torn WAL tails, and
adversarial argument lengths — the proved code never

- overflows or underflows an integer operation,
- indexes a slice, vector, page image, or slot array out of
  bounds,
- divides by zero, or shifts by an invalid amount,

except where the code explicitly checks and returns an error
(`Corrupt`, `ValueTooLarge`, …) instead. Several of these
checks exist precisely because the proof demanded them:
LSN/TxId/page-count increments are checked additions that
fail with `Corrupt` rather than wrapping, and buffer-pool
frame indices obtained under one lock acquisition are
re-validated after relocking rather than trusted.

Functions marked `#[total]` additionally **cannot panic and
must terminate** (assuming no thread is starved). This
covers the pure computation core: page header/cell accessors,
CRC-32C, log-record encode/decode helpers, key comparison
and split-point choice in the tree, error constructors, and
similar. Functions without `#[total]` may still panic (which
aborts the process) or block; in particular anything that
waits on a lock or does I/O is not total. The one notable
correction here: `Tree::root_page_id` is *not* total, because
reading it takes a lock that can block.

## 2. API contract: validation, errors, transaction state

The public API contracts are stated as `ensures` clauses
(what the caller may rely on), not as preconditions that
forbid bad input. Proved statements include:

- **Argument validation is total.** `Tx::put` never succeeds
  with an empty key, a key longer than 1024 bytes, or a
  value longer than 4025 bytes; `get`, `delete_`, and
  `scan_range` likewise never succeed with an empty or
  over-long key (scan bounds: over-long only, empty bounds
  are legal). `Db::open` never succeeds with
  `frame_count = 0`. These are proved for the entry points
  themselves, so no caller discipline is assumed.
- **Internal validation agrees.** The tree layer's key
  validator succeeds only for keys of length 1..=1024
  (empty allowed only where explicitly permitted), and
  `Tree::lookup` succeeds only when the leaf's high-key
  length is at most 1024 — the bound the transaction layer's
  per-operation size arithmetic relies on.
- **Transaction phase transitions.** A fresh transaction
  state is `Active`. A successful abort leaves the phase
  `Aborted` — including the pending-undo (`Aborting`) retry
  path; aborting an already-committed transaction is an
  error, not a silent success. (This clause was false as
  first written and the code was fixed to match it, not the
  other way round.)
- **Error values are well-formed.** Error constructors
  produce the error kind they claim, with no OS error
  attached where none belongs, and error names are
  non-empty.

What is *not* in this group: the finer error-liveness table
(which errors leave the transaction usable, which abort it,
`DbClosed` precedence) is implemented and tested, but the
corresponding `ensures` clauses are still `TODO(proof)` —
see "Not proved" below.

## 3. Structural invariants

Ghost invariants and helper contracts pin down the shapes
the algorithms rely on:

- **Pages** are always 4096-byte images; header fields read
  from an image are within their field widths (u16 fields
  ≤ 65535), cell sizes lie in 4..=5053, live content is at
  most 4096 bytes, and field stores preserve image length.
  Page-type decoding yields only the two valid kinds.
  Structural validation of a loaded page (key order, cell
  non-overlap, keys below the high key, level/type match)
  runs on every buffer-pool load; a page that fails it is
  `Corrupt`, never trusted. The page-unit ghost
  (`specs/Page.antt`) decodes the abstract key sequence
  `page_keys` from the image bytes, and `PageStructOk`
  states the page invariant: 4096-byte image, valid type
  byte, high-key length at most 1024, slot array clear of
  the content region, every cell legal and pairwise
  disjoint, keys strictly ascending (hence no duplicates)
  and below the high key when one is present. `init`
  establishes it (empty key sequence) and `validate`
  returning Ok implies it. Page surgery preserves it
  with exact key-sequence effects, as conditional
  ensures: insert at a valid position below the high key
  inserts exactly that key, erase removes exactly the
  cell at the position, compact and the header stores
  (checksum seal, page LSN, right link) leave the key
  sequence unchanged, `set_leftmost_child` leaves it
  unchanged (or `[[]]` on an empty internal page), and
  `split_at` partitions it exactly (left = take pos,
  right = drop pos, both pages `PageStructOk`, high
  keys/counts exact) given the left keys lie below the
  new high key; error paths leave the image or key
  sequence unchanged as stated per operation. Leaf
  binary search is proved equal to `lower_bound_of` the
  abstract key sequence (with the `LowerBound`
  predicate), conditional on `PageStructOk` and the leaf
  type byte; the get/lookup/put/erase call sites state
  the same conditional fact for the guard page image
  (put additionally `InsertPosOk` when the key is not
  found). Boundary: the surgery/search contracts are
  conditional on `PageStructOk`. Tier B registry
  assertions tie selected cells/separators of real pages
  (section 4); untied cells and a tree-layer map alone
  are not claimed.
- **Tree.** Split-point choice returns a position strictly
  inside the cell/separator list; minimum cell/separator
  sizes are bounded below (≥ 6 / ≥ 12 bytes), which is what
  makes split accounting terminate; the root page id is
  always ≥ 1; key comparison returns exactly −1, 0, or 1.
- **Buffer pool.** The frame table is non-empty, the Clock
  hand always points inside it, a successful fetch returns
  a guard latched in exactly the mode requested (read vs.
  write), write-mode guards keep their mode across
  `page_mut`/`mark_dirty`, and `fetch_new` never succeeds
  in read mode. Pin counts are incremented with an explicit
  saturation check.
- **Log manager.** The watermarks always satisfy
  `flushed ≤ written ≤ next` (ghost invariant on the locked
  state, and the same ordering is exposed in the flush
  result). Watermark helpers (`max_lsn`/`min_lsn`) return
  one of their arguments, at least/at most both.
- **Lock manager.** Exactly 64 stripes, and the stripe
  index of any key is in 0..=63. The No-Wait grant rule
  and the holder-list transitions are proved exactly over
  holder lists (`design/08-repeatable-read.md` section 2):
  `grantable` returns `true` iff no other holder conflicts
  (both Shared) and `false` only with a named conflicting
  holder; a grant records the requester once at the
  stronger of its previous and requested modes and
  preserves every other holder; release removes exactly
  the requester. Every stored lock entry satisfies the
  holder invariant (no transaction twice, an Exclusive
  holder sole, list non-empty) as a ghost invariant.
  Exclusion lemmas follow: while a transaction holds a
  key no other is grantable Exclusive on it, a grantable
  Shared request implies no other Exclusive holder, and a
  grantable Exclusive request implies no other holder.
- **Key-lock deadlock freedom (No-Wait), decision
  level.** Every key lock request resolves grant-or-deny
  exactly once, with no waiting outcome
  (`proofs/NoWait.antt`: `grant_or_deny` by induction on
  the holder list, `grant_or_deny_exclusive`,
  `grant_xor_deny`; vocabulary `specs.HolderModes` /
  `specs.GrantOrDeny`). The hypotheses are that holder
  entries and the request carry one of the two real
  modes -- in the code, `LockMode` has exactly
  Shared/Exclusive (enum inspection, not an ensures) --
  and `grantable`'s ensures tie the two sides to its
  true/false answers. Denial is the abstract trace
  model's kind-1 self-loop (state unchanged,
  `deny_resolves`); grant is its kind-0 step under
  `merged_holders`' ensures (`grant_resolves`). The
  model has no waiting kind, so no wait-for edge
  between transactions over key locks can form: a cycle
  of transactions each waiting for a key lock held by
  the next is impossible. That is the whole claim. It
  does not cover the internal Mutex/RwLock/condvar waits
  (stripe, frame latches, pool load, WAL, flush), which
  do block; nor liveness -- denial aborts the requester
  (the four `acquire_lock` call sites in `tx.rt` return
  `TxAborted`; call-site inspection, not an ensures),
  abort-and-retry can livelock or starve, and abort undo
  park-retries a `BufferFull` step under a bounded
  deadline while holding the transaction's locks.
- **Transaction lock bookkeeping.** A granted
  `acquire_lock` records the key in the transaction's
  `lock_keys` and never drops a recorded key; a denied
  one leaves the list unchanged; `release_locks` empties
  it. `TxState`'s ghost invariant keeps `lock_keys`
  duplicate-free and every Active/Aborting write-set key
  in `lock_keys`; a successful abort leaves the phase
  `Aborted` with `lock_keys` empty (`design/08` section
  2).
- **No dirty reads (exact provenance, Tier B).** Each
  stripe carries an `AuthKey` assertion/mirror with exact
  provenance (committed / uncommitted-by-T, value and
  before-image); pin fragments carry the observation.
  Every pinning access states `ObservedExact`: the
  observed value is classified committed-or-own, holding
  only Shared forces committed, and the returned
  provenance equals the observed bytes. `validate`
  runtime-compares the cell bytes against the stored
  exact value and refuses (caller aborts) on mismatch.
  Learned provenance is retained in the stripe deposit
  after the runtime holder entry is removed, so
  relearn-after-removal does not occur for learned keys
  during the `Db`'s life. Boundary: first learn of an
  untouched, untied key (including after reopen, where
  `auth_keys` publishes empty) defines the observed cell
  as committed provenance; equality to the recovered base
  map is not claimed there (no open scan, no segment-key
  deposits). A poisoned commit's marks carry no
  durability ensures, its values are not claimed
  observable, and pinning observations on a poisoned `Db`
  are excluded. Phantom/unreturned scan keys excluded.
- **Pinned-key stability.** While a transaction `T` holds
  Shared or Exclusive on a key, no other transaction holds
  or can be granted Exclusive on it (nor Shared, if `T`
  holds Exclusive), denial names a conflicting holder, no
  provenance `mark_*` transition by another actor can fire
  on it, its provenance class is committed (Shared pin) or
  committed-or-own (Exclusive pin), and `T`'s holder entry
  and that class survive other transactions' grants and
  releases on the key (`proofs/Pinned.antt`, 16 lemmas;
  `design/08-repeatable-read.md` section 2.1).
  `try_acquire` denial ensures names the conflicting
  holder; each `mark_*` ensures states provenance version
  at least 1 with the entry's actual count as witness.
  This is the per-step invariant strict 2PL composes into
  reread stability. That composition is also written as a
  machine-checked induction over an abstract single-key
  trace model (`specs.KeyStep`/`KeyTrace`,
  `proofs/Trace.antt`: `pinned_trace_stable`,
  `other_trace_stable` -- a trace that never releases `T`
  ends with `T` still pinned and provenance
  committed-or-own, marks in it necessarily `T`'s own; a
  trace of other transactions' steps alone leaves the
  provenance exactly unchanged). The correspondence
  between abstract traces and real thread interleavings
  is informal, not machine-checked; phantoms
  (unreturned scan keys) carry no claim. On top of the
  per-step invariant, the Tx handle now carries a
  pinned-view shadow with generation invalidation
  (force-abort / commit / rollback clear it): successful
  `get`/`put`/`delete_` temporal ensures state the new
  shadow entry and that a previously pinned view of the
  key equals the before-image / observed value, with
  runtime correspondence checks aborting on mismatch;
  `scan_range` ensures ascending, in-range, duplicate-
  free returned entries each matching the pinned
  shadow. Scan completeness / phantom-freedom is not
  claimed (`design/10` stage (c)).
- **CRC-32C.** The implementation equals the specification
  `specs.crc32c_spec` for every input, and the specification
  gives the standard test vector (`"123456789"` ->
  `0xE3069283`); empty input checksums to 0.
- **Codecs and comparison.** Byte load/store (2/4/8-byte)
  round-trips, page codec round-trips (meta/tree page/cell,
  checksum seal = verify), and the log-record codec
  round-trip (encode then decode is the identity; decoded
  bytes are an encoding) are proved. `compare_bytes` is a
  total order whose sign is dictionary order.
- **Log records.** Encoding produces images of the claimed
  length with fields truncated explicitly to their on-disk
  widths (no silent wrap); decoding rejects spans that do
  not fit the buffer.
- **Log analysis.** `analyze_wal` returns the longest valid
  prefix (`valid_log_end`), committed/loser classification
  per the stated rule, and `max_tx_id` as the true maximum;
  the next-tx seed exceeds it (or is `None` exactly at the
  u64 maximum).
- **Abstract model.** Scan completeness/order, the
  whole-tree invariant, Theorem B recovery (both paths),
  redo idempotence and rollback correctness (before-image
  restoration incl. pending-undo resume) are proved over
  the abstract model in `specs/Abstract.antt`
  (`design/11-abstract-model.md`). The bridge from the
  model to real code is informal; see "Not proved".

## 4. Durability-adjacent clauses that are proved

The library's and the CLI's I/O is confined under the Tier 1
IO claim (`design/07-io-claims.md`): every system call either
makes is proved to have one of the listed shapes (opens of
the database/WAL/rebuild paths with the stated flags, rename
`.rebuild` over the database file, removal of `.rebuild`,
positioned reads/writes, fsync, ftruncate, fstat, close,
clock reads, and the CLI's terminal shapes: session start,
sequential read on fd 0, write on fd 1, raw write on fd 2).

On top of that, Tier 2 occupancy ensures
(`design/07-io-claims.md` section 6) prove, in session-history
terms:

- **Disk layer.** A successful positioned WAL write returns
  the covered watermark: writes in a made session opened on
  the WAL path cover the written range and the contiguous
  prefix `[base, covered)` (`base` is the WAL end at open,
  so on reopen the pre-existing prefix is excluded), with
  `covered` reaching the write's end unless the write
  started past the covered prefix. A successful WAL flush
  ends a made WAL-opened session with a successful sync
  exchange postdating writes covering `[base, covered)` —
  the same-session write-then-sync statement, at this layer.
  Page writes and database syncs likewise cover the page
  range / end with a successful sync in a made DB-opened
  session.
- **Log manager.** The locked state carries a ghost
  invariant: `base ≤ flushed ≤ written ≤ next`, every byte
  of `[base, written)` was landed by a write exchange in
  some made WAL-opened session (the session may differ per
  byte), and once `flushed > base` some such session synced
  after covering writes. `flush_up_to(target)` succeeding
  implies union cover up to some `goal ≤ target`, with a
  synced session once `goal > base`.
  `flush_exact(target, agree)` (Tier B phase 2)
  succeeding implies the caller's agree fragment has
  `synced >= target`, with the agree fragment's name
  equal to the brand element name; a short sync errors
  and poisons instead of silently clamping, and an exact
  target past the next LSN errors and poisons without a
  meeting. On error the agree fragment's synced value is
  at least its old value (the defensive short branch may
  already have advanced it through `flush_up_to`).
- **Commit (literal identity, Tier B phase 2).** A
  writing commit that succeeds leaves the transaction
  handle's agree fragment with `synced >= durable_end`
  (the Commit record's end) and the agree fragment's
  name equal to the brand element name, in addition to
  the Tier A statement (`durable_end` shadow at the
  Commit record end, `synced_shadow >= durable_end`,
  union cover up to some `goal <= durable_end`, a synced
  WAL session). A read-only commit leaves
  `durable_end = 0` and makes no synced claim beyond
  that disjunction.
- **Write-back (literal identity, Tier B phase 2).** A
  successful frame write-back first leaves its per-call
  scratch agree fragment with `synced >= page_lsn`, the
  scratch fragment's name equal to the brand element
  name, before the page joins the historical
  written-pages set and an `AgreeDbWritten(page)`
  fragment for the frame's page is issued; it also
  implies a made DB-opened session recorded writes
  covering the page's byte range. The written-pages set
  records meeting `write_page` calls since wiring and is
  carried across open attempts; pre-wiring plain
  initialization writes are not in it.
- **Begin/end (Tier B phases 3-4).** `begin` runs under the
  lifecycle mutex with the AuthMaster fragment as the
  transaction-id source: a begun id was not in the master
  active set, is added to it, the next id advances past
  it, and the handle agree fragment is issued by the same
  exchange; failed begins (closing/closed, sticky WAL
  error, absent master, exhausted id space) consume no
  id. The `TxView` bundle fragment lives in `TxState`
  with the pinned mirror populated by phase-4 pin
  fragments and a write-history list that appends
  exactly `(key, before)` at each write push and extends
  the Tier A write-set map by a suffix retained across
  undo pops. Finishing paths run the end exchange,
  removing the id from the master active set when the
  master fragment is present; writing-drop and pending
  undo retain the bundle and the active slot until a
  finishing retry. The reservoir carries the master
  next/active/auth-key mirrors across open attempts and
  its next id is at least the recovery seed
  (`build_inner` ensures), closing the phase-1 gap.
- A successfully appended WAL record occupies
  `[lsn, lsn + size)` with `lsn + size < 2^64` and
  `size ≥ 25`, so commit/abort LSN arithmetic cannot wrap.
- Recovery analysis returns `last_checkpoint_lsn ≤
  valid_log_end ≤ wal_size`; a record read during recovery
  lies entirely within the WAL and is at least 25 bytes, so
  redo/undo offsets advance monotonically within the file.
- The checkpoint LSN written at shutdown is computed with
  checked addition.

The boundary is precise: the commit, write-back and
begin/end statements above are literal agree/AuthMaster
fragment statements tied to the brand element name; cover
otherwise remains a per-byte union over any WAL-opened
session with the synced component "some session, some
base". Occupancy compares offsets/counts/results, never
bytes, so no statement about the commit record's contents
or WAL byte contents in the synced prefix is proved, and
physical crash durability is not proved. Tier B phases 4-6 have landed and phase 7 is this final
wording/evidence pass. The counted assertion algebra is
plumbed into the running system: stripe `AuthKey` fragments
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
The protocol itself — WAL rule, flush before
write-back, checkpoint only after successful force-abort,
rebuild on torn pages — is implemented as designed and
covered by crash tests (kill -9, torn-page rebuild, mutual
crash recovery with the C++ implementation).

## 5. REPL / CLI

The CLI crate is in the verified build under the same claim
(section 1's safety result covers it, including the
tokeniser loop invariants). Its terminal I/O is claimed:
stdin/stdout sessions (`Scanner`/`Printer` over
`StdinSession`/`StdoutSession`), stderr by raw fd-2 writes
(std has no stderr session), the exit status returned from a
confined `main` with `always io`, and the database path
checked by `jomodb::is_db_path` before `Db::open` so its
`IsDbPath` precondition is discharged. No CLI function is
`#[unconfined]`. One behaviour change was forced:
`is_terminal` has no claimed form, so the prompt is printed
by default and suppressed with `--no-prompt`, where the
original printed it only on a terminal; exact output wording
parity with the C++ REPL is otherwise tested, not proved.

## Not proved

- **I/O content and physical durability.** Tier 1 proves
  call shapes and Tier 2 proves occupancy, the
  `flush_exact` bound, and literal agree-fragment
  commit/write-back identity (section 4), but none proves
  what bytes reach the file, WAL byte contents in the
  synced prefix, sync semantics of the storage stack, or
  what a crash/power loss leaves behind. "Commit
  succeeded ⇒ data survives a crash" is tested (crash
  harness), not proved. No library or CLI function is
  `#[unconfined]`; the test helper is `proved = False`
  and has the one pre-existing `#[unconfined]`.
- **First learn / base map.** Equality of a first-learned
  value to the recovered base map for an untouched,
  untied key, enumeration of the normal-recovery base
  map, and WAL-byte identity for segment records are not
  claimed (section 4). Untied deposit cells/separators
  and range disjointness for range-unknown pages carry no
  claim. Locate image-range/level is not a guard ensures
  and there is no tree-layer abstract map alone; the map
  statement is over composed assertions observed at Tx
  pinning validation, conditional on the exchange
  succeeding (exact conditional fallback, section 4).
- **Abstract-model bridges.** Scan completeness,
  whole-tree invariant, Theorem B recovery, redo
  idempotence and content-level rollback remain
  abstract-model theorems with an informal bridge; the
  Tier B recovery fold and tied-residency map above are
  the real-code statements, in their stated conditional
  forms. The abstract trace induction likewise does not
  machine-check correspondence to real interleavings.
- **Concurrency beyond the stated forms.** The grant
  rule, holder transitions, exclusion, pinned stability,
  no-dirty-reads, handle-shadow temporal ensures and
  conditional exchange-form lock-table transition are
  proved, as is key-lock deadlock freedom in the
  decision-level No-Wait form above (every request
  resolves grant-or-deny; no key-lock wait-for edges).
  A literal interleaving-level theorem over other
  threads' steps, scan snapshot equality /
  serializability / snapshot isolation, whole-system /
  internal deadlock freedom, and liveness/fairness
  (including livelock/starvation under abort-and-retry
  and the `BufferFull` abort-undo wait) are not proved
  for the running system. Phases A and B1 of the
  internal deadlock-freedom program have landed
  (`design/12-internal-deadlock-freedom.md`): the
  abstract wait-for model is proved acyclic
  (`specs/Deadlock.antt`, `proofs/Deadlock.antt`:
  every wait step from any held lock strictly decreases
  in rank class / frame sub-potential, condvar
  reacquisition included, the `BufferFull` park
  contributing no edge), the lock/wait inventory and
  rank order are audited, and the no-notifier log
  waits, oversized-write buffer realignment, missing
  flush/take notifications, and corrupt-cycle deadlocks
  found by the audit and its independent review are
  fixed. Phase B1 contract-enforces the rank discipline
  for the leaf/lower locks (agree sources, auth,
  db_file/wal_file, meta, root latch, pool state +
  load condvar, log state/flush/test mutexes + log
  condvar) through the linear rank token in
  `src/rank.rt` — acquisition strictly below every held
  rank, release restoring the previous minimum — with
  interim boundary tokens at the not-yet-threaded
  frame/TxState/close/lifecycle callers asserting their
  held rank by audit. Internal deadlock freedom of the
  running system is therefore still not claimed until
  Phases B2/B3 thread the remaining classes and remove
  the boundary tokens; condvar predicate progress and
  fairness remain assumptions/exclusions either way.
  Phantoms are semantics. A second process on the same
  files is excluded (files are not locked). Unlevelled
  `Mutex`/`RwLock` contracts do not even state deadlock
  freedom for the internal waits.
- **The 1978-byte value guarantee** does not hold
  unconditionally in mixed workloads (a large value followed
  by a maximum-length key can make a 1978-byte value
  unplaceable); this is documented with a counterexample in
  the design docs and README, and the failure mode
  (`ValueTooLarge`, transaction aborted) is tested.
- **Termination and panic-freedom** hold only where
  `#[total]` is claimed (section 1). Elsewhere the code may
  block on locks/condvars or abort on panic.
- **The test helper** (`jomodb-test-helper`) is
  `proved = False` and outside the verified surface, as is
  everything in `tests/`.
- **Trust base.** The result trusts the rattle compiler,
  its standard library contracts, and AnTT, at the commit
  above, plus the caller's discharge of the `Db::open`
  requires (element part exactly `initial_part`, element
  name instantiated as `B::element_name` in the caller's
  `proofs/Invariants.antt`; one brand type per `Db`
  instance including failed open and reopen, so verified
  instances are bounded by brand types in source and
  there is no verified reopen/retry loop). No axioms are
  used and no user `Owns` instance is added (`DbAlgebra`'s
  `unsafe impl Algebra` names the proved composition);
  if that ever changes, the build prints axioms and this
  document must be updated.
