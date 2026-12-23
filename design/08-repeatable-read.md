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

Status (Tier B phase 7, final): phases 0-6 of
`10-brand-token-redesign.md` have landed. The internal
surface is sealed, transaction ids never wrap, learned
provenance survives holder-entry removal, and the
lock-table transition is stated in conditional exchange
form (exact conditional fallback: a failed exchange
attaches no Tier B claim to that operation, runtime result
exact, public ensures unchanged). Sections 2-2.2 record
the compositional core as it was built; section 3 is the
final boundary. Where historical text below conflicts
with this status or section 3, this status wins.

## 1. The claim

### 1.1 Scope and vocabulary

The claim is about transactions driven through the public
`Db`/`Tx` API (`04-api-and-repl.md` section 1) against one
`Db` in one process, from a successful `Db::begin` until that
transaction finishes. It does not cover:

- another process touching the same files (files are not
  locked against other processes);
- crash/recovery as an observation channel (a transaction
  does not survive it; recovery content is the phase-6
  fold statement in `10` section 6.2, physical durability
  tested not proved);
- pinning observations on a poisoned `Db`, and a poisoned
  commit's values (no durability/observability claim).

Direct internal bypass is no longer an exclusion: internal
modules are `pub(crate)` and there is no public inject
method. Transaction-id wrap is no longer an exclusion:
the AuthMaster fragment allocates ids, a failed `begin`
consumes no id, and exhaustion answers `Corrupt`.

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

The handle-shadow temporal ensures (successive successful
operations on one `Tx` compose through its pinned view,
correspondence mismatch aborting, scan ascending/in-range/
duplicate-free matching the shadow) and the conditional
Tier B exchange-form lock-table transition are proved
(`10` sections 5-6). A literal interleaving-level theorem
quantifying over other threads' steps is not stated.
This section records the compositional core:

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

- **No dirty reads, exact provenance form** (`09`, `10`
  section 6.2). Stripe `AuthKey` assertions carry exact
  provenance (value and before-image), pin fragments carry
  observations, `validate` runtime-compares cell bytes,
  and learned provenance is retained in the deposit after
  holder-entry removal. First learn of an untouched,
  untied key is the boundary (section 3).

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

Boundary. Phantoms are unchanged. Temporal composition
on one handle is the pinned-shadow ensures; composition
over interleavings is section 2.2's abstract trace
induction with informal correspondence. Internal bypass
and tx-id wrap exclusions are closed (section 1.1);
second process, poisoned observations, and the
first-learn boundary remain.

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
model-to-program correspondence, and tied-cell agreement is the conditional Tier B statement of `10` section 6.2.

### 2.3 Key-lock deadlock freedom (No-Wait, decision level)

A key lock request never waits. `specs/Lib.antt` names the
two outcomes (`GrantOrDeny`: `NoConflict`, or a named
`ConflictingHolder`) under the two-real-modes hypotheses
(`HolderModes` for the holder list, the request mode
Shared or Exclusive -- in the code these hold because
`LockMode` has exactly those variants, enum inspection,
not an ensures), and `proofs/NoWait.antt` proves:

> **Grant-or-deny, exactly once.** For every holder list
> and every request, `GrantOrDeny` holds
> (`grant_or_deny`, induction on holders) and the two
> sides exclude each other (`grant_or_deny_exclusive`,
> via `no_conflict_contra`); packaged as `grant_xor_deny`.
> By `grantable`'s ensures the first side is its true
> answer and the second its false answer with the
> conflicting holder named. In the trace model of
> section 2.2, denial is the kind-1 self-loop, state
> unchanged (`deny_resolves`), and grant is the kind-0
> step under `merged_holders`' ensures
> (`grant_resolves`); the model has no waiting kind.

Hence no wait-for edge between transactions over key
locks can form, and a deadlock cycle of transactions
each waiting for a key lock held by the next is
impossible. That is the entire deadlock claim, and its
boundary is explicit:

- **Internal waits are not covered by this section.**
  The stripe mutex, frame latches, buffer-pool load
  condvar, WAL condvar and flush mutex do block.
  Internal deadlock freedom over them is claimed in
  the conditional form of design/12 section 5 (Phases
  A/B1-B3: rank-token contract enforcement and sealing
  audit, with frame sub-potential as a documented
  bridge and condvar predicate, I/O and scheduler
  progress as assumptions).
- **Liveness is not covered.** Denial aborts the
  requester -- the four `acquire_lock` call sites in
  `tx.rt` return `TxAborted`, which is call-site
  inspection, not an ensures -- and an application that
  retries aborted transactions can livelock or starve
  under contention. Abort undo itself park-retries a
  `BufferFull` step under a bounded per-entry deadline
  while still holding the transaction's locks; that wait
  is real, is not a key-lock wait-for edge, has bounded
  exit and no wait-for edge in the design/12 section 5
  claim, but its eventual success is not guaranteed.

## 3. Boundary: final Tier B statement

Proved, in the forms stated in `10` section 6.2 and
`docs/VERIFICATION.md`: grant rule and holder transitions;
key-lock deadlock freedom in the decision-level No-Wait
form of section 2.3 (grant-or-deny exactly once, no
key-lock wait-for edges);
exclusion and pinned-key stability; exact-provenance
no-dirty-reads with deposit retention for learned keys;
handle-shadow temporal ensures; conditional exchange-form
lock-table transition (grant/denial/re-lock/upgrade/
release/validate/marks) where the exchange succeeds;
tied-residency abstract map over composed assertions at
Tx pinning validation; literal agree/AuthMaster identity
for commit, write-back and begin/end.

Exact conditional fallback: if an exchange cannot be made
(absent fragment, mirror/agreement disagreement, unknown
or non-target page, candidate/partition failure,
bound/level/epoch overflow, publication disagreement
after a successful runtime swap), runtime proceeds with
its exact stated result, mirrors/fragments are unchanged
by the failed exchange, a writer/undo bundle is dropped
where applicable, and no Tier B exchange claim attaches
to that operation. Public-API ensures still hold.

Internal (mutex/latch/condvar/BufferFull park) deadlock
freedom is claimed in the conditional form of design/12
section 5.

Not proved / not claimed: a literal interleaving-level
theorem over other threads' steps (trace correspondence
informal); scan snapshot equality, serializability or
snapshot isolation (phantoms are semantics);
liveness/fairness, including livelock/starvation under
abort-and-retry and BufferFull abort-undo retry success
(section 2.3 boundary);
second process on the same files;
first-learn equality to the recovered base map for an
untouched, untied key; untied cells/separators and
range-unknown disjointness; locate image-range/level as
a guard ensures; a tree-layer abstract map alone;
physical durability and byte contents.
