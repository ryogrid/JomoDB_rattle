# 08. Repeatable read: claim, proof scope, boundary

This document states the isolation claim for concurrent
transactions precisely, records which parts of it are proved in
the verified build, and states exactly where the proof stops
and why. It is the companion to `03-concurrency-and-recovery.md`
section 1 (the protocol) and `docs/VERIFICATION.md` (the proof
inventory). The protocol itself is unchanged by this round:
SS2PL No-Wait per-key S/X locks held to transaction end, a
conflicting request aborts the requester, `scan_range` locks
only the keys it returns, and phantoms are possible.

## 1. The claim

### 1.1 Scope and vocabulary

The claim is about transactions driven through the public
`Db`/`Tx` API (`04-api-and-repl.md` section 1) against one
`Db` in one process, from a successful `Db::begin` until that
transaction finishes. It does not cover:

- direct use of the internal modules that happen to be `pub`
  (`tree`, `lock_manager`, `tx::TxState`, `Tx::from_parts`,
  …), which can bypass key locking entirely;
- another process touching the same files (files are not
  locked against other processes);
- crash/recovery (a transaction does not survive it; what
  recovery restores is `03` section 4, tested, not proved);
- transaction-id exhaustion (ids are allocated by a wrapping
  `fetch_add`; the claim assumes live transactions have
  distinct ids, which holds until the u64 id space wraps).

For a transaction `T` and a key `k`, `T`'s *view* of `k` is
an `Option<Value>`: `Some(v)` for a present key, `None` for
an absent one. A *pinning access* is an operation of `T` on
`k` that acquires `k`'s lock (S for `get` and for each key a
scan returns, X for `put`/`delete_`) and then observes or
sets the value:

- `get(k)` returning `Ok(v)` pins the view to `Some(v)`;
  returning `NotFound` pins it to `None` (the S lock is taken
  before the tree is consulted and is retained, so absence
  of a point key is repeatable — this is stronger than the
  textbook phantom rule, which applies to scans, below).
- `put(k, v)` returning `Ok` sets the view to `Some(v)`
  (read-your-writes). A per-operation `ValueTooLarge` from
  `put` also pins: the X lock was acquired and is retained,
  nothing was logged or changed, and the view is the
  before-image.
- `delete_(k)` returning `Ok` sets the view to `None`;
  returning `NotFound` pins it to `None` (X lock retained).
- `scan_range` returning `Ok(entries)` pins every returned
  key to its returned value. Keys it does not return are
  not pinned by the scan, whether they were absent, outside
  the range, or not yet inserted.

Validation errors (`InvalidArgument`, `KeyTooLarge`, and the
absolute value-size check) are detected before any lock is
taken: they pin nothing and leave `T` active and untouched.

### 1.2 Repeatability

While `T` remains active, once `k` is pinned:

1. **Same value on reread.** Every later successful
   `get(k)`, and every later successful scan that returns
   `k`, observes exactly `T`'s current view of `k` —
   unless `T` itself has since written `k`, in which case
   it observes `T`'s latest own write (`Some(v)` after
   `put(k, v)`, `None` — `get` answers `NotFound` — after
   `delete_(k)` or a `NotFound` pin). A scan that returned
   `k` once returns it again, with the same value, in every
   later successful scan of a range covering `k`, unless
   `T` itself deleted it.
2. **No other transaction can write `k`.** While `T` is
   active and holds its S or X lock on `k`, no other
   transaction's `put(k, …)` or `delete_(k)` can succeed:
   its X request conflicts, so under No-Wait that
   transaction is aborted instead (`TxAborted`, its write
   set undone, its locks released) and `k` is unchanged.
   The same holds for an S→X upgrade by a co-holder. `T`
   is unaffected by the attempt.
3. **No dirty reads.** A pinning access never observes
   another active transaction's uncommitted write: a writer
   holds the X lock from before it applies its write until
   it finishes, so a pinning attempt on that key conflicts
   and aborts the pinner (`TxAborted`) rather than
   observing the uncommitted value. Symmetrically, `T`'s
   own uncommitted writes are unobservable to others until
   `T` commits and releases its locks; a reader that tries
   aborts. This includes the pending-undo states: a dropped
   writing `Tx`, and a transaction in `TxPhase::Aborting`
   whose undo has not finished, keep their locks, so their
   writes stay unobservable until undo completes (shutdown
   force-abort) or recovery discards them as a loser.
4. **Other transactions' commits are invisible exactly for
   pinned keys.** A transaction that commits after `T`
   pinned `k` cannot have written `k` (point 2), so its
   commit does not change `T`'s view of `k`. There is no
   snapshot: for keys `T` has not pinned, later commits
   *are* visible — a first `get` of such a key, or a scan
   returning it, observes the latest committed state at
   that moment, including inserts, updates and deletes
   committed after `T` began (or after an earlier scan
   that did not return the key).

### 1.3 Phantoms

Scans lock returned keys only. Therefore, explicitly:

- A key inserted and committed by another transaction into
  a range `T` has scanned can appear in `T`'s next scan of
  that range (a phantom). Its value is then pinned for `T`.
- A key that existed when `T` began, or at an earlier scan,
  but was never returned to `T` (outside the scanned range,
  or deleted/updated by a transaction that committed before
  `T` first pinned it) is observed in its newer state, or
  not at all. Only returned keys are stable (point 1).
- Point absence is not a phantom case: `get(k)` answering
  `NotFound` S-locks the name `k`, so a concurrent insert
  of `k` aborts the inserter, and `T`'s reread still
  answers `NotFound` until `T` itself writes `k`.

This is ANSI REPEATABLE READ, not serializability and not
snapshot isolation: strict 2PL makes point accesses
serializable, but predicate (scan) reads admit phantoms, so
no serial order of whole transactions is claimed.

### 1.4 How the claim ends

The guarantee is conditional on `T` staying active and on
the later operation succeeding (or answering `NotFound`).
It ends when `T` finishes — commit, rollback, any finishing
error (`TxAborted`, `BufferFull`, `Io`, `Corrupt`,
`DbClosed`, residual split-placement `ValueTooLarge`),
shutdown force-abort, or drop of the `Tx` handle (a dropped
read-only transaction releases its locks at once; a dropped
writing transaction keeps them only until its pending undo
is finished by shutdown, after which the keys are free).
After `T` finishes, its locks are released (once undo, if
any, completes) and other transactions may write the keys;
a later transaction observes the then-current committed
state. A poisoned `Db` (sticky WAL error) answers `Io` to
further operations, so no observation the claim would
constrain can succeed through it; the one path that
releases locks without undo — a commit whose WAL append or
flush fails — is exactly a poisoning path.

## 2. What is proved

The full temporal statement of section 1 — two successive
`Tx::get` calls on one handle returning the same value
despite concurrent commits — is **not** stated as a contract
and is not proved. Section 3 explains why it cannot be
stated in the current contract vocabulary, and what a
redesign that could state it would look like. What this
round proves is the compositional core the claim rests on,
at the levels where contracts can name the state:

- **The No-Wait grant rule, exactly, over holder lists**
  (`lock_manager::grantable`). For a key's holder list,
  `grantable(holders, tx, mode)` returns `true` iff no
  other holder conflicts (`specs.NoConflict`: every other
  holder implies the request and the held mode are both
  Shared), and `false` only with a named conflicting
  holder. `try_acquire` applies this decision to the
  entry's holder list in place under the stripe mutex
  (the empty list when there is no entry), and writes the
  merged list back only on grant; on denial it does not
  touch the table. That wiring is checked where it can
  be: the call to `merged_holders` discharges its
  preconditions from the `LockEntry` invariant and
  `grantable`'s ensures, and the constructed entry
  discharges the invariant from `merged_holders`'
  ensures.
- **Holder-list transitions** (`merged_holders`,
  `without_holder`). On grant, the merged list records
  `tx` once, at the stronger of its previous and requested
  modes (S→X upgrade, never a downgrade), preserves every
  other holder exactly, and preserves the holder invariant
  (`specs.HoldersOk`: no transaction appears twice, and an
  Exclusive holder is the sole holder). Release removes
  exactly `tx`'s entry, preserves every other holder, and
  preserves the invariant.
- **The lock-entry invariant in the table.** `LockEntry`
  carries a ghost invariant — holders satisfy `HoldersOk`
  and the list is non-empty — so every entry the table can
  contain, and every entry read back out of it, satisfies
  it; entries left empty by release are removed, never
  stored. This is checked at both construction sites
  (grant merge, release remainder).
- **Exclusion lemmas** (`proofs/RepeatableRead.antt`, over
  the spec predicates): while any transaction holds a lock
  on a key, no other transaction is grantable Exclusive on
  it; a grantable Shared request implies no other
  transaction holds Exclusive (no dirty read); a grantable
  Exclusive request implies no other holder at all. These
  are points 2 and 3 of section 1.2 at the holder-list
  level, which is the level the grant decision sees.
- **Transaction lock bookkeeping** (`tx`): `acquire_lock`
  returning `true` puts the key in the transaction's
  `lock_keys` (and never removes a key already there);
  returning `false` leaves `lock_keys` unchanged;
  `release_locks` empties it (its precondition — write set
  empty, or phase already Committed/Aborted — is what
  keeps the invariant below true across the release).
  `TxState` carries a ghost invariant: `lock_keys` has no
  duplicates, an Active/Aborting transaction's write-set
  keys are all in `lock_keys` (own writes are locked
  keys), and the id is at least 1. That a finished
  transaction's `lock_keys` is empty is not part of the
  invariant — phase and lock list change in two steps
  under the state mutex, and neither order satisfies both
  that and the write-set component at the intermediate
  boundary — it is stated where it can be:
  `abort_transaction` returning `Ok` leaves the phase
  `Aborted` with `lock_keys` empty, and `release_locks`'
  ensures covers each ending path that calls it.
  `check_usable` returning `Ok` now ensures the phase is
  Active, and `append_record` ensures it preserves
  `lock_keys`, the write set, the phase and the id.

- **No dirty reads, provenance-class form**
  (`09-no-dirty-reads.md` section 2.2, proved in full).
  Each lock entry carries a per-key provenance ghost
  (committed / uncommitted-by-T, a std `Half` pair) with
  the entry invariant `Uncommitted(U)` ⇒ holders =
  `[(U, Exclusive)]`; every mutating path (put/delete
  apply, commit, poisoned commit, abort undo) carries
  the provenance transition, and every pinning access
  validates under its lock and states `ObservedOk`: the
  observed value is classified by a provenance that is
  committed or the observer's own, and `own = false`
  (only Shared held) forces committed. That covers
  `get` (present and NotFound), `put`/`delete_`
  before-images and read-your-writes, and each key
  `scan_range` returns — validated under the leaf read
  latch right after its Shared grant, per-entry
  `ObservedOk` in the scan ensures over the `scan_own`
  shadow; keys a scan does not return (phantoms
  included) carry no claim. What this does **not**
  state is the exact value tie: that the cell bytes
  read equal the provenance's value. `ObservedOk`'s
  witness value is existential by construction; the
  status/transaction part is checked against the actual
  ghost provenance, the byte equality is the
  abstract-map statement below (`09` section 2.3
  step 3). So: no dirty reads modulo the page-content
  tie no current contract states — and reread equality
  (section 1.2 point 1) remains unproved for the
  reasons in section 3.

Together with code inspection of the operation protocol
(lock before tree access in `get`/`put`/`delete_`, per-key
lock under the leaf latch in `scan_range`, locks released
only by `release_locks` at commit/abort/drop paths), these
are the load-bearing steps of the informal argument for
section 1. They are not, by themselves, a machine-checked
proof of section 1; see the boundary.

### 2.1 Pinned-key stability (per-step invariant, proved)

The claim this round adds is the per-step invariant behind
section 1.2 points 1-3, stated over a key's holder list and
provenance ghost -- the state the grant decision and the
provenance transitions actually see. In plain English:

> While transaction `T` holds a Shared or Exclusive lock on
> key `k` (i.e. `k` is pinned for `T`), no other transaction
> `U != T` holds Exclusive on `k`; `U`'s Exclusive request on
> `k` is denied (and, if `T` holds Exclusive, `U`'s Shared
> request is denied too), with a conflicting holder named;
> the provenance transition guard for `k` cannot be satisfied
> by any actor other than the sole Exclusive holder, so no
> `mark_*` transition by `U != T` can fire on `k`; the key's
> provenance class while pinned is committed (Shared pin) or
> committed-or-`T`'s-own (Exclusive pin); and `T`'s holder
> entry and that provenance class are preserved across any
> other transaction's grant on, or release from, `k`.

This is proved as 16 lemmas in `proofs/Pinned.antt`
(`pinned_no_other_x`, `pinned_x_no_other_holder`,
`mark_guard_actor_eq`, `pinned_no_mark_guard`,
`mark_guard_sole`, `pinned_x_request_denied`,
`pinned_s_request_denied_if_x`, `pinned_x_conflict_witness`,
`pinned_s_conflict_witness_if_x`, `pinned_s_committed`,
`pinned_x_committed_or_own`, `pinned_committed_or_own`,
`pinned_preserved_others`, `pinned_stable_grant`,
`pinned_stable_without`, `uncommitted_owner_pinned`), over the spec predicates and the `LockEntry`
invariant. Two contract strengthenings connect the lemmas to
the code: `try_acquire`'s denial ensures now names a
conflicting holder `h != tx` with the request or the held
mode Exclusive (the witness is `grantable`'s, over the
entry's actual holder list; the list itself sits behind the
stripe mutex, whose model is `Unit`, so the element tie is
the holder-list lemma, with the pinner as witness), and each
`mark_*` ensures states the resulting provenance version is
at least 1, witnessed by the entry's actual decoded count
after the transition (mutation-checked: weakening the
witness breaks the build). `mark_uncommitted` additionally
ensures its actor id is at least 1.

Path coverage (audit of every mutation path; no in-scope
counterexample found): every path that can change a pinned
key's cell or provenance is either the pinning transaction's
own operation, a request denied at grant before any tree
access (No-Wait aborts the requester), cell movement that
does not change the value (page split, eviction, load --
value preservation here is by inspection and tests, not
proof), or a finishing path (commit / abort-undo /
shutdown force-abort) that ends the pin. The `mark_*`
callers ignore a `false` return; that branch is unreachable
by inspection (the guard was just established under the
same stripe lock discipline), not by a contract.

Boundary. Phantoms are unchanged: keys a scan does not
return are not pinned and carry no stability claim
(section 1.3). The invariant is about holders and
provenance class, not cell bytes: that the bytes in the
cell equal the provenance's value remains the abstract-map
tie of section 3 / `09` section 2.3 step 3, unproved.
Temporal composition -- "therefore every reread returns
the same value" -- is the induction over interleavings
that strict 2PL licenses: section 2.2 writes that
induction as a machine-checked theorem over an abstract
trace model, with the model-to-program correspondence
informal. The composed temporal statement is still not
itself a proved contract on the API. Substantively this is
repeatable read for point keys modulo the cell-byte tie:
while pinned, no other transaction can be granted the
lock writing requires, no provenance transition by another
transaction can fire, and the class of what `T` observes
cannot change under it. Scope exclusions of section 1.1
apply unchanged (internal `pub` bypass, a second `Db::open`
of the same files in another process, tx-id wrap), as does
one corner found in the audit: a poisoned commit whose WAL
append/flush fails on LSN overflow does not latch the
sticky poison, so that path's lock release without undo is
not covered by the "poisoned Db answers `Io`" argument of
section 1.4; it needs the WAL to reach the u64 LSN limit
and is practically unreachable, but it is a stated
residual, not a proved exclusion.

### 2.2 Abstract trace induction (proved over a model)

The per-step invariant of section 2.1 is the step an
induction over interleavings consumes. That induction is
now written down and machine-checked -- over an abstract
model, not over program execution. `specs/Lib.antt`
defines, for one key, the state the per-step lemmas see
(the holder list and the provenance ghost, `KeyState`)
and four abstract steps (`KeyStep`, kinds 0-3), whose
hypotheses are copied from the ensures of the code paths
they model:

- **grant**: `NoConflict` (the `grantable` decision) plus
  `merged_holders`' ensures (`others`, `tx_x`, `tx_s`,
  `tx_only`, mode cases, holder invariant of the result);
- **deny**: a named `ConflictingHolder`, state unchanged
  (`grantable`'s false answer);
- **mark**: a `mark_*` provenance transition -- guard is
  the actor holding Exclusive, the resulting provenance
  is committed or the actor's own uncommitted, version
  incremented, actor id at least 1;
- **release**: `without_holder`'s ensures, to a non-empty
  remainder or, from a sole holder with committed
  provenance, to the empty list (entry removal; an absent
  entry is committed by definition).

A `KeyTrace` is a finite sequence of such steps whose
(actor, kind) pairs satisfy a predicate. Steps on other
keys -- phantom keys a scan does not return included --
are not steps of this model; the statement is per pinned
key. Cell movement (split, eviction, load) is not a step
either: it changes no holder or provenance state.

`proofs/Trace.antt` proves, by induction over trace
length (`step_preserves`, `trace_preserves`):

> **Pinned trace stability.** If `T` pins key `k`
> (Shared or Exclusive holder, entry invariant holds)
> and a finite abstract trace on `k` contains no step
> releasing `T` -- `T` stays active; its own grants and
> marks are allowed -- then at the end of the trace `T`
> still pins `k`, the entry invariant still holds, and
> the provenance is committed-or-`T`'s-own
> (`pinned_trace_stable`). Every mark step in such a
> trace necessarily has actor `T` (`step_preserves`), so
> no other transaction updates, deletes or
> insert-overwrites the pinned key. In the stronger form
> where every step is by another transaction, the
> provenance at the end is exactly the provenance at
> the start -- same status, owner, presence and version
> (`other_trace_stable`).

Where the informal bridge sits, precisely: the theorem
above is machine-checked as a statement about
`KeyTrace`. That a real execution's interleaving, cut
down to the operations on one pinned key, is such a
trace -- each grant/deny/mark/release on the key
matching a constructor, with the constructor's
hypotheses discharged by the corresponding ensures --
is an informal correspondence, argued from the path
audit of section 2.1 and the contract inventory, not
machine-checked: no contract quantifies over other
threads' steps (section 3), so nothing in the verified
build ties a thread schedule to a `KeyTrace`. The
induction itself, which was previously the informal
"strict 2PL composes the per-step invariant" step, is
now a checked proof; the trust has moved to the
model-to-program correspondence, and the cell-byte tie
remains unproved as before.

## 3. Boundary: what is not proved, and why

- **The temporal, cross-thread statement is inexpressible
  as a contract on the current API.** A `Tx::get` contract
  can mention the key, the result, and `self.old`/`self.new`
  — but `Tx`'s contract-visible model is only its shadow
  fields (`durable_end`, and the no-dirty-reads
  id/observed/before/scan-own shadows of `09`): the
  transaction state sits behind
  `Arc<Mutex<TxState>>`, and a plain `Mutex`'s model is
  `Unit` (its contents are not nameable in a contract; this
  is the same fact that bounds the Tier 2 IO ensures in
  `07-io-claims.md` section 6). So no `ensures` on `get`
  can refer to what a previous `get` returned, to the read
  set, or to the locks held, and two successive calls'
  contracts cannot be composed into "same value". The same
  applies inside: `LockManager::try_acquire` takes `&self`
  over `Vec<Mutex<HashMap<…>>>`, so its contract cannot
  state the table transition (grant recorded / denial
  leaves the table unchanged) — only the pure decision and
  transition functions over a holder list, and
  the `LockEntry` invariant, are contract-visible. The
  plumbing between them (read the entry under the stripe
  mutex, insert the merged list or remove the emptied
  entry, under the stripe
  mutex) is verified by inspection and tests, not by an
  exported contract. Likewise `commit`/`rollback` cannot
  state their phase transition at the `Tx` level (the
  phase is behind the state mutex); `abort_transaction`,
  which takes `&mut TxState`, does state it.
- **No abstract map for the tree.** `Tree::get`/`put`/
  `erase`/`scan_range_visit` take `&self`; the pages live
  behind buffer-pool frame `RwLock`s (model `Unit`), the
  root latch, and the disk files, so there is no
  contract-visible value that an abstract-map `ensures`
  ("Ok value is the map's value for key", "scan returns
  ascending in-range keys") could be stated over. Those
  `TODO(proof)` items in `tree.rt` therefore remain, now
  understood as inexpressible without new ghost state, not
  merely unwritten. Consequently read-your-writes and
  reread stability at the value level — which need "the
  tree still maps `k` to what it mapped it to" — are not
  proved either; what is proved is that no other
  transaction can be *granted* the lock that writing `k`
  requires, that `T`'s bookkeeping records `k` as
  locked until release, and (section 2, `09`) that every
  pinning observation is classified committed-or-own by
  the key's actual provenance ghost. The exact value
  tie — cell bytes equal to the provenance value — is
  this same abstract-map gap, stated as `09` section
  2.3 step 3.
- **No interleaving / trace theorem over program
  execution.** Nothing in the contract vocabulary
  quantifies over other threads' steps, so "for every
  interleaving of this program …" has no statement form
  here. The trace induction is proved over the abstract
  model of section 2.2; its correspondence to real
  interleavings is informal. Deadlock freedom is likewise
  not stated (unlevelled mutexes; the No-Wait rule and
  the never-wait-under-a-latch rule are design
  properties).
- **What could close the gap** (not done here, behaviour
  would need care to stay unchanged): thread ghost tokens
  through the API — a per-transaction token recording its
  pinned views, split/merged against a branded lock-table
  and tree state in the style of rattle's counter example
  (shares under a lock, named by a brand) — plus an
  abstract-page/tree invariant to tie the token's map to
  the B-link tree and buffer pool, and `HashMap`/`Mutex`
  plumbing contracts or a lock table built from a
  contract-visible structure. The counter example's tokens
  rest on `unsafe impl Owns` definitions, which are trusted
  assertions; adopting that route means auditing those
  definitions as part of the trust base, which this round
  does not do. No axioms are used in the current build.

The claim of section 1 therefore stands as: protocol
design (`03` section 1) + the proved compositional core of
section 2, including the pinned-key stability per-step
invariant of section 2.1 and the abstract trace induction
of section 2.2, + tests (lock conflict, upgrade,
scan phantom, concurrency stress in `tests/run-all.sh`).
For point keys that is substantively repeatable read
modulo the cell-byte tie; it should still not be described
as a formally verified temporal repeatable-read theorem
about program execution, because the model-to-program
correspondence and the cell-byte tie are not contracts.
