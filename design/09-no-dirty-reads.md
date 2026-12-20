# 09. No dirty reads: per-key provenance ghost

Status: phases 1-4 of section 8 implemented and proved:
the provenance-class claim (section 2.2) holds for every
pinning access — `get`, `put`/`delete_` before-image and
read-your-writes, and each key `scan_range` returns
(per-entry `ObservedOk` ensures over the `scan_own`
shadow; phantom/unreturned keys excluded). Verified
build exit 0, no axioms, run-all green; claim wording in
`08` section 2, `docs/VERIFICATION.md` section 3 and the
README. The exact value tie remains the section 2.3
step-3 boundary, and reread equality (`08` section 3)
remains unproved as a temporal contract. A later round
(`08` section 2.1, `proofs/Pinned.antt`) proved the
pinned-key stability per-step invariant on top of this
claim: while `T` pins a key, no other transaction holds or
can be granted Exclusive on it, no `mark_*` transition by
another actor can fire, and the provenance class
(committed under a Shared pin, committed-or-own under an
Exclusive pin) is preserved across other transactions'
grants and releases -- repeatable read for point keys
modulo the same step-3 cell-byte tie. One mechanism differs from section
6.3's sketch: the scan visitor validates each key under
the leaf read latch as designed, but the per-key facts
are carried out of the closure by a `ScanAcc`
accumulator whose ghost invariant is `ScanObservedOk`
over the collected entries, not by a closure contract
transported through the generic tree scan (a ghost
visitor-invariant parameter on `scan_range_visit` would
need a level-polymorphic contract whose invariants the
current toolchain cannot state; the accumulator
invariant holds for every value of the type, so neither
the closure nor the tree contract names it). The design
text below is as approved. The approved
scope is contracts/ghost/proof only, implementation
semantics unchanged. The conclusion is
split:

- The **exact value claim** — a pinning access observes the
  committed-at-observation value or its own write, as a
  contract over the returned value — is **not** provable
  ghost-only under that scope. Section 5 states the three
  independent blockers (dynamic-key naming, page-byte tie
  across eviction/load, read-latch `&mut` access to the page
  ghost). It becomes provable only by changing semantics or
  the API (runtime value shadow + divergence check, §7.2), or
  by trusting a hand-written `unsafe impl Owns` definition
  that asserts the page-byte tie (§7.3).
- A **provenance-class claim** (§2.2) **is** provable
  ghost-only, semantics unchanged, with no user
  `unsafe impl Owns`: a per-key ghost provenance state
  (committed / uncommitted-by-T) carried by a std `Half` pair
  inside the lock entry, an entry invariant tying it to the
  holder list, transition contracts on every mutating path,
  and an `ObservedOk` ensures on every pinning access. This
  was prototyped end-to-end (§4, variant B). Together with
  the already-proved grant rule and exclusion lemmas
  (`08` §2) and the transition-coverage table (§6), it is
  the machine-checked core of "never another active
  transaction's uncommitted write"; §2.3 states exactly what
  derivation step remains informal and why.
- The exact claim **is** provable in a fixed-key,
  resident-page model with caller-supplied ghost pairs
  (prototype variant A, §4). That is evidence the mechanism
  is sound where its preconditions hold, and a precise map
  of which preconditions the real tree violates.

Trust verdict up front: **no new trust base is needed** for
the class claim. `Half` is `std::algebra::Element<Halves>`;
its `Owns` impl is std's, already trusted like `Mutex`'s.
The user-written parts are a specs encoding, ghost
invariants, contracts, and `Invariants.antt` ghost-argument
instantiations — all checked. A custom `Element` algebra
(§3.3) also needs no user `Owns`, but is strictly more
proof work than `Half` for this claim. Counter-style
`unsafe impl Owns` (§3.1) is the only route that adds
trusted definitions, and it is not recommended.

## 1. Scope and vocabulary

As `08` §1.1: transactions through the public `Db`/`Tx` API
against one `Db` in one process, from successful `Db::begin`
until the transaction finishes. Not covered: direct use of
internal `pub` modules (`tree`, `lock_manager`, `TxState`,
`Tx::from_parts`), another process on the same files,
crash/recovery as an observation channel (recovery restores
committed state; that is `03` §4, tested), tx-id wrap.

A *pinning access* is as defined in `08` §1.1 (`get`,
`put`, `delete_`, each key a scan returns; validation
errors before any lock pin nothing). For key `k` the
*provenance* is

```
Prov ::= Committed(Option<Value>) | Uncommitted(TxId, Option<Value>)
```

in the exact form, and `Committed | Uncommitted(TxId)` with
a version in the class form (§2.2). `Uncommitted(T, v)`
means: the tree cell for `k` was last set by `T`'s
not-yet-finished write (or its undo is pending), `T` holds
the X lock on `k`, and no other transaction may pin `k`
until `T` finishes and the provenance transitions.

## 2. The claim, in two strengths

### 2.1 Exact value claim (target, blocked ghost-only)

Every pinning access of `T` on `k` that observes a value
`v : Option<Value>` (`get` Ok/NotFound, scan entry,
`put`/`delete_` before-image, `put` read-your-writes)
satisfies: `v` is the value of the provenance at the
observation moment, and that provenance is `Committed(v)`
or `Uncommitted(T, v)`. Never `Uncommitted(U, v)`, `U ≠ T`.
In specs form (prototype, §4):

```antt
CommittedOrOwn me p = (p.status ≡ 0) ⊎ (p.status ≡ 1 × p.tx ≡ me)
ObservedOk me own v =
    (p : Prov) × (p.value ≡ v) × CommittedOrOwn me p
    × (own ≡ false → p.status ≡ 0)
```

with `own` recording whether the observer held X (own
write possible) or only S (provenance was committed).
Stated as `ensures` on `Tx::get`/`put`/`delete_`/
`scan_range` over an observed-shadow field of the `Tx`
handle (§6.4), since the transaction state itself sits
behind `Arc<Mutex<TxState>>` (`08` §3).

### 2.2 Provenance-class claim (recommended, provable)

Same statement with the value tie dropped: the observed
value `v` is *classified* by the provenance state at the
validation moment — there is a provenance `p` with
`p.value ≡ v` (existentially, by construction of the
witness), `CommittedOrOwn T p`, and `own ≡ false →
p.status ≡ 0`, where `p`'s status/tx are the actual ghost
provenance of `k` at validation. The proof exhibits
`p` as the actual provenance record with its value field
replaced by `v`; what is machine-checked is the
status/tx part against the actual ghost state, the holder
relation, and every transition that can change the status.
What is *not* machine-checked is `actual p.value ≡ v`,
i.e. that the cell bytes equal the provenance value. That
equality is maintained by the protocol (§6) and is exactly
the abstract-map statement `08` §3 already records as
inexpressible over the current tree contracts.

The class claim is not vacuous. It fails to prove if any
of these is broken (each was checked by a negative
prototype variant or is a named goal): the S/X grant rule
admits a reader against an X holder; a mutating path
changes a cell without the provenance transition; commit
releases holders before transitioning to committed; abort
releases before undo transition; pending-undo drops the
entry or the holders. The transition contracts (§6) make
each of those a proof obligation at the site, not a
convention.

### 2.3 From class claim to "no dirty reads"

The informal derivation, with each step's status:

1. A pinning access observes `v` only after a grant
   (S or X) on `k` and a validation that the provenance
   class is committed-or-own. **Proved** (§2.2 ensures +
   grant rule `08` §2).
2. If `v` were `U`'s uncommitted write, `U ≠ T`, then at
   the moment `U` applied it the provenance became
   `Uncommitted(U)` and `U` held X; it stays
   `Uncommitted(U)` with `U` sole X holder until `U`
   commits (→ `Committed`, value now committed), or
   aborts/undoes (cell restored, → `Committed`) — in
   particular it cannot be committed-or-own for `T` while
   `v` is still `U`'s uncommitted value in the cell.
   **Proved at the transition-contract level** (§6 table):
   every path that sets a cell or releases holders carries
   the transition ensures/invariant that maintains
   `Uncommitted(U) → holders = [(U, X)]`.
3. The cell bytes read are the value the provenance
   describes. **Not proved.** This is the abstract-map /
   page-content tie. It holds by the protocol (cell and
   provenance are updated in the same critical sections,
   §6; split moves cells unchanged; write-back/load round
   -trips the image) and is tested (concurrency stress,
   crash, C++ compat), but a stale/torn page image loaded
   after eviction is not excluded by any contract — the
   IO claim proves call shapes and occupancy, not contents
   (`07` §6). A loaded image that fails CRC/structure is
   `Corrupt` at load; a checksum-valid stale image is the
   residual gap, shared with the existing abstract-map
   `TODO(proof)` items.

So the honest statement after this round would be: *no
dirty reads, modulo the page-content tie that no current
contract states* — the same boundary shape as Tier 2
durability (`07` §6) and repeatable read (`08` §3), with
the load-bearing protocol steps machine-checked.

## 3. Mechanisms studied

### 3.1 Counter example: brand / shares / `Owns`

`rattle/tests/programs/counter`: a `Tally<Brand>` behind a
`Mutex` owns, in its `unsafe impl Owns` definition, the
separation-logic formula `is_sum (names_in Brand) count` —
half of each of two ghost variables; each `Part<Brand>`
held by a thread owns the other half. The brand type
parameter carries the ghost-variable names in its meaning
(`Brand-name`), because a plain `Mutex<T>` contract model
is only its level (`Unit` unleveled; `Mutex::lock` ensures
only guard debt). `RwLock<T>` is the same: model is the
level, read/write guards own the value while held, nothing
about contents is nameable from `&RwLock<T>`. The counter
file is "proved by hand" (~500 lines of proofs for two
counters): each method's proof unfolds the `Owns`
definitions. The definitions themselves are trusted
assertions — a wrong `definition` (e.g. tally owns the
whole sum, parts own nothing) would make false ensures
provable, and no goal checks it. Adopting this route for
JomoDB means hand-auditing definitions for `Tree`,
`LockEntry`, frame wrapper and `Tx` token, plus by-hand
proofs at every split/evict/load site. Not recommended
while a std mechanism covers the claim.

`KeyedMutex<T: HasKey>` is the std middle ground: contract
sees the initial value's key, closure runs under the lock.
It ties identity, not mutable contents; it does not state
a provenance transition. `Seen<T>` snapshots similarly name
a past value, not a current abstract map.

### 3.2 `Half` / `Element<Halves>` (chosen)

`std::algebra::Half` is a zero-size ghost token. A pair
from `Half::pair()` shares a fresh name, both counts 0.
`half.update(&mut other)` (ghost argument `change : ℕ →
ℕ`, instantiated per call site in `proofs/Invariants.antt`)
ensures the old counts were equal and both new counts are
`change old`. So a count is a ghost variable with exactly
two owners who must meet to change it, and either owner
can read the current value in contracts (`specs.count`).
Encoding `Prov` into the count (status, tx, value, version
by pairing arithmetic; prototype §4) gives per-key ghost
state with:

- no user `unsafe impl Owns` (std's `Element` definition);
- no runtime storage (PhantomData; the pair of fields in a
  struct is zero-size — but see §6.1 on where the two
  halves live, which decides everything);
- update points that are explicit in code and proof:
  whoever changes provenance must hold both halves
  `&mut` in one critical section, and the `change`
  function is a proof term, so a transition to the wrong
  provenance is a failed goal, not a convention.

`channel` (`tests/programs/keyed/in_order`) is the std
pattern: one `Half` inside `Mutex<State>` with a ghost
invariant tying it to the queue, the other outside in
`Sender`/`Receiver`, identity tied by a `keyed_by` brand
trait whose ghost members are the halves' names,
instantiated from the caller-supplied pairs in
`Invariants.antt`. That last point is the scaling limit:
brand names are fixed by caller-supplied pairs at
construction. Dynamic keys cannot each get a brand name
that way (§5.1) — unless both halves live in the same
struct, where the invariant `half.name ≡ other.name ×
count half ≡ count other` needs no brand at all. That is
the class-claim design (§6.1): the pair is created inside
the lock entry at first acquire, both halves stay in the
entry, transitions meet them there. The price is that the
count then ties to nothing outside the entry — in
particular not to page bytes. Hence class, not value.

### 3.3 Custom `Element<A: Algebra>` fragments

`Element<A>` generalises `Half`: user defines `compose`
on `Model` parts via `unsafe impl Algebra` (ghost
`compose` only), and `split`/`join`/`exchange` require
proving `IsAlgebra compose` (commutative, associative,
validity hereditary) plus `MaySplit` frame conditions at
each redistribution. The compose definition is not a
trusted assertion in the `Owns` sense: a degenerate
compose makes the desired ensures unprovable, not false
ones provable, provided `IsAlgebra` is actually proved at
each split/exchange (it is a `requires`). A per-key
fragment algebra (auth in entry, agree/exclusive fragments
in `Tx`, page fragment in frame; capacity counting so
that issuance/update are frame-preserving — agree
fragments must be counted in the auth part or update is
blocked by hypothetical outstanding fragments) can in
principle carry the exact claim with one element name for
the whole Db. It is strictly more work than `Half`:
Model encoding of a partial map, `IsAlgebra` proof over
that encoding, `MaySplit` arithmetic at every
grant/return/update, fragment movement on split/evict
(§5.2 applies unchanged), and a caller-supplied initial
element for the brand name (§5.1). Recorded as the route
if exact-value ghost state is ever required without
runtime shadow; not prototyped, because its blockers are
the same §5.2/§5.3 page-tie problems, which no algebra
solves.

### 3.4 Ghost token threaded as `&mut` argument only

A per-transaction token struct with abstract per-key state
in specs, threaded through `Tx` operations, tree
`get`/`put` ensures stated over the token: **insufficient
alone**. The token's state is whatever the last operation
on that handle set; another transaction's write does not
touch it, so `Tree::get(key, token) ensures result ≡
token.value(key)` is unprovable from the body (page bytes
vs token) unless the token is a share whose other half
lives with the tree/entry and is exchanged at observation
— i.e. §3.2/§3.3 again. A token with only a ghost
invariant over its own fields can state repeatability of
the handle's shadow, never freshness against other
transactions. This is why the design puts the ghost state
in the lock entry (shared, grant-serialised) and only an
observed-shadow in the handle (§6.4).

## 4. Prototype result

Scratch crates on the owner's machine, `/tmp/prov-proto`
(variant A, exact) and `/tmp/prov-class` (variant B,
class), bazelisk, rattle tree `~/work/rattle`. Both:
2 keys, 2 transaction ids, tree as `RwLock<Page>` with
two cells, lock entries in one `Mutex`, `Tx` handles with
observed-shadow fields, scenario: writer `put(k0, 7)`,
reader `get(k0)` on a spawned thread (must abort, never
observe 7), writer commit, fresh reader `get(k0) = 7`,
`get(k1) = None`; exit code 42 iff all hold.

- **Variant A (exact value).** One `Half` in the lock
  entry, the other in the page wrapper; page ghost
  invariant `cell ≡ (decode (count half)).value` (with
  per-key `pending` flags so the invariant survives the
  update-then-assign intermediate state); brand trait
  ghost names tie entry/page halves; pairs supplied by
  the caller and instantiated in `Invariants.antt`
  (`with_names` pattern). `observe` exchanges the halves
  (identity `change`) under leaf write latch + entries
  mutex and proves `ObservedOk` with the actual value
  tie. **Proved build exit 0, no axioms, run exit 42.**
  ~570 lines code, 65 specs, ~140 proofs/invariants.
- **Variant B (class, recommended shape).** Both halves
  in the lock entry (`half`/`other`, invariant names and
  counts equal, no brand name needed for the pair);
  page wrapper holds cells only; `observe` under leaf
  **read** latch + entries mutex, identity exchange of
  the entry halves, `ObservedOk` proved with the
  value-replaced witness (§2.2). Transitions
  (`set_prov`/`finish_key`) update the entry halves with
  `change = λ_. encode (uncommitted tx value)` /
  `encode (committed value)` instantiated in
  `Invariants.antt`. **Proved build exit 0, no axioms,
  run exit 42.** ~590 lines code, 65 specs, ~160
  proofs/invariants.
- **Negative variant:** removing the holder-mode check in
  `observe` (observe without holding S/X) makes the
  `ObservedOk` goal unprovable, with a countermodel at
  holder mode 0 — the claim has teeth at exactly the
  grant step.
- **Trust:** no `unsafe impl Owns`, no axioms in either
  variant. `unsafe impl Send/Sync` for the prototype
  `Db`/`Tx` brand phantom only (real code already has
  its `Send`/`Sync` story; `Tx` is `Send` not `Sync` via
  `PhantomData<*mut ()>`).
- Proof friction found, all mechanical: ghost `change`
  instantiation is per call site in `Invariants.antt`
  (field names like `update_prov-else-key-eq0-ghosts`);
  a helper that updates halves needs the `change` as its
  own ghost parameter threaded from callers; struct
  invariants must survive intermediate field assignments
  (pending flags in A; holder-list transitions need the
  merged-mode ensures in `grant`); existential
  `ObservedOk` witnesses must be given explicitly to
  `grind` (lemma application with named known facts),
  the default tactic does not invent them.

What the prototype does **not** show: dynamic keys,
B-link split, buffer-pool eviction/load, scan visitor
closure, WAL/recovery, striping, tx ids beyond 2, values
beyond `u32`. Sections 5–6 map each to the real code.

## 5. Why the exact claim is blocked ghost-only

### 5.1 Dynamic-key naming

A `Half` pair's name is fresh at `Half::pair()`; contracts
can only tie two halves by an invariant stating their
names equal, or by a brand ghost member equal to the
name. Brand members are instantiated in `Invariants.antt`
from caller-supplied pairs (fixed count, known at
construction). JomoDB keys are dynamic: a pair created at
first acquire of key `k` has a name no proof term written
beforehand can denote as a function of `k`, so an invariant
`half.name ≡ Brand.name_of_key k` is unprovable in the
generic `Db<Brand>` code, and `Db::open` cannot take
pairs for all future keys without an API change. Both
halves in one struct (§3.2) sidesteps naming entirely —
and forfeits the page tie. One element name for the whole
Db (§3.3) also sidesteps it, at algebra cost, and still
hits §5.2.

### 5.2 Page-byte tie across split / eviction / load

Exact value needs an invariant tying cell bytes to ghost
provenance wherever the cell lives: frame wrapper halves
per cell key (variant A scaled). Then:

- **Split:** halves move with cells between frames
  (leaf → new leaf, internal separators carry no value).
  Doable: split already redistributes the merged cell
  sequence under write latches; halves Vec redistributes
  with it, invariant per frame. Cost: frame wrapper type
  change (`RwLock<FrameInner{page, halves, pending}>`),
  every `page()`/`page_mut()` caller, split/partition
  proofs.
- **Eviction:** the frame is reused for another page;
  halves must deposit somewhere (central store keyed by
  page id or key) and withdraw on load.
- **Load:** re-establishing `cell ≡ decode(half).value`
  for the loaded image is unprovable. `read_page` has no
  content ensures; the IO claim cannot assert read
  contents (a claim predicate saying "read returns last
  written bytes" makes the `MayDo` obligation for the
  read call unprovable — std's fs model has no filesystem
  contents semantics; `07` §6 occupancy is the ceiling).
  CRC + structural validation reject torn/garbage images
  at runtime, but no contract turns "checksum valid" into
  "bytes equal the deposited image". Options are all
  scope changes: runtime compare against a deposited
  value shadow and `Corrupt` on mismatch (semantics +
  memory, §7.2); pin pages carrying halves (buffer-pool
  semantics/perf); re-pair on load as `Committed(cell)`
  (falsifies provenance for a dirty page whose writer is
  still active — reader is denied by the X holder, so
  the *observation* claim survives, but the entry
  invariant `Uncommitted(U) → sole X` and the commit/abort
  transition contracts then have a second, load-created
  committed state to reconcile, and §5.1 naming returns
  for the new pair); or trust it via `Owns` (§7.3).

### 5.3 Read latch vs `&mut` page ghost

Variant A's `observe` exchanges entry/page halves, which
needs `&mut` on the page half: leaf **write** latch for
`get`/scan, or a `Mutex<Half>` inside the frame — whose
contents no invariant can tie to the cells outside it
(the tie is the whole point). Write-latch reads change
concurrency behaviour (reader blocks readers/writers on
the leaf; scan latch coupling order must be re-audited)
even if results are unchanged. Variant B needs only the
entry halves and keeps the read latch.

### 5.4 Initial state after recovery

Exact provenance for pre-existing keys must be built at
open: scan the recovered tree, create pairs encoding
`Committed(value)` per key, attach page halves to frames
that may not be resident. The scan has no abstract-map
ensures (`08` §3), so "shadow equals tree contents" is
by construction from scan output, and a key the scan
misses has no provenance — later observation of it is
unprovable (safe) or `Corrupt` under §7.2 (semantics).
Class claim needs none of this: absent entry =
`Committed` by definition, first acquire creates the pair
at count 0. Recovery correctness itself (recovered state
= committed state) remains tested, not proved, in both.

## 6. Recommended design: provenance-class ghost

Semantics unchanged. Runtime additions are zero-size
`Half` fields and observed-shadow fields read nowhere
else (the `durable_end` precedent, `07` §6). No new lock
acquisitions except validation under the stripe mutex
where the protocol already takes it or can take it
without order inversion (§6.3); no new error paths.

### 6.1 Ghost state

Specs (`crates/jomodb/specs/Lib.antt`, new section):

```antt
Prov record { status : ℕ; tx : ℕ; present : Bool; version : ℕ }
  -- status 0 committed (tx ≡ 0), 1 uncommitted by tx ≥ 1
encode : Prov → ℕ        -- pairing arithmetic, value-free
decode : ℕ → Prov
CommittedOrOwn, ObservedOk   -- as §2, value existential
ProvHoldersOk holders p =
    HoldersOk Exclusive holders
    × p.status ≤ 1
    × (p.status ≡ 0 → p.tx ≡ 0)
    × (p.status ≡ 1 → holders ≡ [ (p.tx, Exclusive) ])
```

`version` increments on every transition; it is not
needed for the class ensures (validation is single-moment,
§6.3) but makes transition contracts state progress and
gives a future value-shadow variant (§7.2) its ABA guard.
Encoding bounds: tx < 2^64, version unbounded in specs;
`encode`/`decode` inverse lemmas by `omega`/`grind` under
those bounds (prototype used value in the encoding;
dropping value simplifies the arithmetic).

`lock_manager::LockEntry` gains two zero-size fields:

```rust
struct LockEntry {
    holders: Vec<(TxId, LockMode)>,
    half: Half,
    other: Half,
    ghost ok: {
        specs.ProvHoldersOk holders
            (specs.decode (specs.count half))
        × half.name ≡ other.name
        × specs.count half ≡ specs.count other
        × length holders ≥ 1   -- as now; see release below
    },
}
```

Entry creation (first acquire, in `try_acquire` under the
stripe mutex): `Half::pair()`, count 0 =
`Committed(present=false, version=0)` — absent committed
is the correct initial provenance for a never-locked key
*as a class*; present/value are not asserted (§2.2).
Entry removal on release-to-empty (`release_all`): safe
only because holders-empty + invariant forces
`status ≡ 0` (`Uncommitted` would require the sole X
holder). That implication is a named lemma; `release_all`
keeps its current shape. Version reset on re-creation is
therefore unreachable for an uncommitted key, and class
validation does not compare versions across entries.

Wait — one case: `get` S-locks an existing committed key
whose entry was previously removed. New pair says
`Committed(absent)`. Class is right; present is wrong as
a value statement, which is why `present` must not be
used in any ensures except as part of the existential
witness. If a future variant wants present tied, entries
for present keys must persist (§7.2 memory cost).

### 6.2 Transitions (the coverage table)

Every site that sets a cell, or releases holders, or
finishes a transaction, carries a transition. Transition
helper on `LockEntry` (prototype `update_prov` shape):

```rust
fn transition(&mut self)
    ghost change: { ℕ → ℕ }
    requires { ProvHoldersOk holders
                 (decode (change (count half))) }
    ensures { count half ≡ change (count half.old) }
    -- holders unchanged; body: half.update(&mut other)
```

Callers instantiate `change` in `Invariants.antt` per
call site. Stripe-level wrappers in `LockManager`
(`&self`, stripe mutex inside, like `try_acquire` today):

| Path | Site | Transition | Order |
|---|---|---|---|
| `put` apply Ok | `tx::put` after `tree.put` Ok | → `Uncommitted(id, present=true, v+1)` | X held; stripe after leaf latch released inside `tree.put` |
| `delete_` apply Ok | `tx::delete_` after `tree.erase` Ok | → `Uncommitted(id, present=false, v+1)` | as above |
| put/delete apply Err | abort path | undo transitions below cover it; no transition at failure site (cell may be partially split, value unchanged for `k`) | — |
| per-op `ValueTooLarge`, validation Err | `tx::put/get/delete_` | none (pin only; provenance unchanged, class committed-or-own by grant) | — |
| commit, per written key | `tx::commit` after WAL flush Ok, before `release_locks` | → `Committed(present preserved, v+1)` | stripe per key; holders released after all transitions (`release_locks` unchanged) |
| commit append/flush Err | `tx::commit` | **none** — locks released without undo, Db poisoned (`08` §1.4). Provenance stays `Uncommitted(id)` in an entry whose holders are then released: invariant `Uncommitted → sole X` breaks at release. See below. | — |
| abort undo step Ok | `abort_transaction` per write-set entry, after tree put/erase Ok | → `Committed(before.is_some(), v+1)` | X still held; holders released only after write set drained |
| abort undo step Err (pending) | `abort_transaction` return | none for not-yet-undone keys (stay `Uncommitted(id)`, holders retained, phase `Aborting`); already-undone keys already transitioned | — |
| rollback retry / shutdown force-abort | `abort_transaction` resumed | same undo transitions | serialised on `TxState` mutex as now |
| `Tx` drop, read-only | `Drop for Tx` | none; release S locks (provenance committed by invariant + S holder) | in-memory only, as now |
| `Tx` drop, writing | `Drop for Tx` | none; phase `Aborting`, holders + `Uncommitted(id)` retained for shutdown/recovery | as now |
| shutdown | `DbInner::shutdown` force-abort, then flush/checkpoint | undo transitions via force-abort; flush/checkpoint set no cells, no transition | checkpoint gate unchanged |
| recovery redo/undo, rebuild | `recovery::apply_image`, before `Db` published | none needed: no entries exist yet; first acquire creates `Committed`. Recovery outcome class is committed by construction of the claim scope | single-threaded open |
| split (leaf/internal/root) | `tree::split_*`, `install_root` | none: cells move unchanged; provenance is per key in the entry, not per page | — |
| eviction / load / write-back | `buffer_pool` | none (class claim); page-content tie is §2.3 step 3 | — |
| scan return key | `tx::scan_range` visitor | none; S grant + class validation in visitor (§6.3) | leaf read latch → stripe, existing order |
| direct internal tree use | `tree::put/erase` pub | out of claim scope (`08` §1.1); desyncs class state only if it writes a locked key, which internal callers (recovery, undo) do under the transitions above | — |

The commit-failure row needs care. Today: WAL append or
flush failure in `commit` sets phase `Aborted`, releases
locks, poisons the Db (sticky WAL error); no runtime
undo. Provenance `Uncommitted(id)` with holders released
violates the entry invariant, and entry removal would
reset it to `Committed(absent)` — after which a reader
could pin the key and observe the undecided value
classified committed. In reachable states the poisoned
Db answers `Io` to further operations (`check_usable`),
so no observation succeeds; but the invariant must hold
at every construction site regardless. Options, in order
of preference: (a) transition to `Committed` at the
failure site before release, with the ensures stating
class committed *under poison* — the class statement
then relies on `check_usable` for its meaning, which
must be written into `08`/`09` claim scope (poisoned Db
observations are already excluded there); (b) keep
holders (do not release) on commit failure — semantics
change, rejected; (c) weaken invariant to allow
`Uncommitted` with empty holders and make acquire refuse
/ abort on such an entry — new error path, semantics
change, rejected. Option (a) is ghost-only and honest if
documented: provenance class after a poisoned commit is
"committed-or-poisoned", and the claim scope excludes
poisoned observations. The same applies to any other
release-without-transition path found in audit (phase 1
below includes enumerating them; `release_locks`
precondition already restricts callers to write-set-empty
or finished phase).

Similarly `abort_transaction` on an already-`Aborted`
state calls `release_locks` as a no-op for reachable
states; entry invariant at that point is committed by the
first abort's transitions.

### 6.3 Observation validation

- `get`: existing order — S acquire (stripe, released),
  `tree.get` (leaf read latch inside), then validation:
  stripe lock, holder mode of `id` is S or X (runtime
  check on holders list; failure is unreachable and maps
  to the existing abort path — or, to keep semantics
  literally unchanged, validation is proof-only:
  `prove! { ObservedOk … }` at a point where entry
  invariant + holder fact are known, with no runtime
  branch. Holder fact: `acquire_lock` ensures already
  record `key ∈ lock_keys`; the stripe validation needs
  mode from the entry itself, which is runtime data, so
  a match on it with the `None`/0 arm returning the
  existing `TxAborted` is the prototype shape. That arm
  is unreachable if bookkeeping is correct; whether it
  counts as a semantics change is a decision for the
  owner — proof-only `prove!` avoids it if the holder
  fact can be carried from `acquire_lock` ensures through
  `lock_keys` to the validation site. Prototype used the
  runtime check; phase 2 should try proof-only first.)
  Observed-shadow fields on `Tx` set from result value +
  own = (mode ≡ X).
- `put`/`delete_` before-image: X acquire, `tree.lookup`,
  validation as `get` (own = true; class committed-or-own
  by grant + invariant), then WAL append, write-set push,
  tree apply, transition (§6.2). Read-your-writes ensures
  from the observed shadow as in prototype.
- `scan_range`: visitor already acquires S under the leaf
  read latch; validation is the grant itself
  (`try_acquire` ensures class committed-or-own, §6.5)
  plus observed-shadow append in the closure. Closure
  contract proof is the known hard part (captures
  `&mut TxState`, `out`, `denied`); adding shadow append
  is one more captured field. Fallback if closure proof
  blocks: scan ensures stated over the returned entries
  list only, per-entry `ObservedOk` with own=false/true
  by holder mode at grant — still needs the closure to
  record modes. Estimate in §8.
- `commit`/`rollback` ensures: observed shadow cleared /
  phase facts as far as `durable_end`-style shadows allow;
  transition ensures are at stripe-wrapper level, not
  `Tx` level (state behind mutex, `08` §3).

Lock order audit: validation takes stripe after leaf
latch released (`get`) or under leaf read latch (scan,
existing), transitions take stripe after tree apply
returns (leaf released), commit transitions stripe only.
No path holds stripe across leaf acquisition, WAL IO, or
pool state mutex. Deadlock argument unchanged from
`03` §1 (No-Wait key locks; stripe held only for table
manipulation — transition is table manipulation).

### 6.4 Threading plan per module

- `specs/Lib.antt`: `Prov`, `encode`/`decode`,
  `CommittedOrOwn`, `ObservedOk`, `ProvHoldersOk`,
  transition change functions (`to_uncommitted id present`,
  `to_committed present`, each `ℕ → ℕ` on counts,
  version-incrementing), lemmas: decode∘encode,
  holders-empty → committed, S-holder → committed-or-own,
  grant → committed-or-own (extends `proofs/
  RepeatableRead.antt` exclusion lemmas).
- `lock_manager.rt`: `LockEntry` halves + invariant;
  entry creation pair; `transition` helper with ghost
  `change`; stripe wrappers `mark_uncommitted(tx,key,
  present)`, `mark_committed(tx,key,present)`,
  `validate(tx,key) -> Option<bool /*own*/>` with ensures
  `Some own → ObservedOk`-class fact over the entry
  provenance (statement over return + arguments, like
  prototype `observe`); `try_acquire` ensures extended:
  grant → provenance committed-or-own at grant (return
  the class fact as a bool/own or state it over a
  returned shadow enum — contract-visible return value,
  since table contents are not). `grantable`/
  `merged_holders`/`without_holder` unchanged.
- `tx.rt`: `Tx` observed-shadow fields
  (`observed_key: String`? — allocation per observation;
  instead `observed_value: Option<Vec<u8>>` clone already
  returned, plus `observed_own: bool`, and ensures stated
  per operation without key field, key from argument:
  `result ≡ Ok v → ObservedOk id observed_own v` needs
  `id` shadow field on `Tx` like `durable_end`, set in
  `begin`/`from_parts`; `from_parts` caller could lie —
  internal, claim scope excludes it, note in code).
  Transition calls per §6.2 table; validation calls in
  `get`/`put`/`delete_`; scan visitor shadow.
  `TxState` invariant unchanged (write-set keys ⊆
  lock_keys already proved).
- `tree.rt`, `buffer_pool.rt`, `recovery.rt`, `db.rt`:
  no changes for class claim. (Exact variant §7.2 touches
  all of them.)
- `proofs/`: `RepeatableRead.antt` lemmas extended;
  `LockManager.antt` transition/invariant goals;
  `Tx.antt` observation goals; `Invariants.antt` ghost
  `change` instantiation per transition call site
  (prototype friction: field names per site, helper ghost
  parameter threading).

### 6.5 What `try_acquire` can state

`&self` over stripe mutexes: ensures over return value
and arguments only. Grant returning `Some(own)` with
ensures `ObservedOk`-class over an existential provenance
is statable and provable from entry invariant + grant
rule inside the body (prototype `acquire` ensures
`CommittedOrOwn tx (decode (count half))` at slot level;
stripe wrapper existentially packages it). Denial ensures
nothing about provenance. This is the compositional core
scan and `get` consume.

## 7. Alternatives and fallbacks

### 7.1 Weaker: grant-time class only, no validation

Drop §6.3 validation; ensures from grant-time class fact
carried in `lock_keys` bookkeeping. Cheaper (no stripe
re-lock in `get`), but the ensures then classify the
value by provenance at grant, not observation, and
own-write-after-grant (S→X upgrade, put, reread) needs
the shadow updated at put anyway. Validation is one
stripe lock per pinning access; keep it.

### 7.2 Exact value via runtime shadow (semantics change)

Entry gains `prov_value: Option<Vec<u8>>` + present/
version runtime fields; entries persist for present keys;
initial shadow built by scan at open (§5.4); `get`/scan/
lookup compare cell to shadow, mismatch → `Corrupt` +
abort; put/delete/undo/commit update shadow in the
§6.2 transitions. Then `ObservedOk` exact (§2.1) is
provable with the same ghost class machinery plus the
runtime equality fact. Costs: duplicate value storage
per live key (defeats buffer-pool memory bound in the
limit), new `Corrupt` paths on divergence (arguably
better than returning wrong data, but a behaviour
change), open-time scan cost, entry persistence memory.
Hash-only shadow (length + CRC-32C of value) cuts memory
but the formal statement becomes hash equality, not
value equality. Owner decision; not in approved scope.

### 7.3 Exact value via trusted `Owns` (trust change)

Counter-style definitions for tree/frame/entry/token
asserting the abstract map tie, by-hand proofs at
split/evict/load. The load-site definition would assert
loaded bytes equal the abstract map — false for torn/
stale images unless paired with §7.2 runtime check, so
the trust base would contain a filesystem-content
assumption. Rejected unless exact statement is required
and §7.2 is refused; then the definition must be audited
line by line and `docs/VERIFICATION.md` trust section
rewritten.

### 7.4 Custom algebra fragments (proof-cost change)

§3.3. Exact in principle, same §5.2 load blocker in
practice. Only worth it combined with §7.2's runtime
check, where `Half` class + shadow already suffices.

## 8. Phased implementation plan (class claim)

Goal estimates are new/changed proof goals, from prototype
density (~160 proof lines for 2-key model; real code adds
striping, HashMap, closures, WAL paths) and the `08`
round's actuals. Each phase gates on verified build exit
0, no axioms, `tests/run-all.sh` green, semantics
unchanged (diff audit: only ghost fields, contracts,
proofs, observed-shadow fields, transition/validation
calls that are ghost-only or unreachable-arm).

1. **Specs + entry ghost.** `Prov` encoding/lemmas,
   `LockEntry` halves + invariant, pair creation,
   `transition` helper, stripe wrappers with ensures.
   Audit every `release_locks` caller for
   release-without-transition (commit-failure §6.2
   decision). Est. 60–120 goals, mostly invariant
   maintenance at entry construction sites (grant merge,
   release remainder — the two sites `08` already
   identifies) and encode/decode arithmetic.
2. **`get`/`put`/`delete_` observation.** Observed/id
   shadows on `Tx`, validation (try proof-only first,
   §6.3), transition calls on apply/commit/undo paths,
   `ObservedOk` ensures. Est. 80–150 goals; abort/commit
   path case splits dominate.
3. **Scan.** Visitor validation + shadow, closure
   contract. Est. 40–100 goals; highest variance. Fallback
   statement §6.3 if closure proof blocks.
4. **Docs + claim statement.** `08` §2/§3 update,
   `docs/VERIFICATION.md` concurrency section,
   README claim wording: class claim proved, exact value
   tie boundary §2.3. No goals.
5. **Optional exact variant** (§7.2) only on owner
   decision: shadow fields, open scan, divergence
   `Corrupt`, memory accounting. Est. 150–300 goals plus
   behaviour-change test updates.

Risks: HashMap entry invariant maintenance when halves
move through `table.insert` (entry value moves; invariant
is on the value, already the `HoldersOk` pattern);
`Invariants.antt` ghost-change field naming churn when
call sites move; scan closure; commit-failure provenance
decision (§6.2) needs owner sign-off on wording, not
behaviour.

## 9. Trust base analysis

- No new axioms, no user `unsafe impl Owns`, no
  `#[unconfined]` added. `Half`'s `Owns` is std's
  (`Element<Halves>`), in the already-trusted std
  contracts. `unsafe impl Algebra` is not used.
- Ghost `change` functions in `Invariants.antt` are proof
  terms checked against transition requires/ensures; a
  wrong `change` fails goals at the site.
- Observed/id shadow fields are runtime fields read
  nowhere else; ensures over them are proved from body
  facts (entry invariant + holder mode + result value),
  the `durable_end` pattern. `Tx::from_parts` can set a
  lying id shadow — internal API, excluded from claim
  scope, same as its ability to bypass locking today.
- The one documented reliance: poisoned-Db exclusion for
  commit-failure provenance (§6.2), and page-content tie
  (§2.3 step 3). Both are statement boundaries, not
  trusted code.

## 10. Open decisions for the owner

1. Accept class claim (§2.2) as the proved statement,
   with exact value tie as documented boundary — or
   commission §7.2 runtime shadow (semantics/memory
   change) for the exact statement.
2. Validation runtime arm (§6.3): proof-only `prove!`
   preferred; if holder fact cannot be carried, an
   unreachable `TxAborted` arm — acceptable?
3. Commit-failure provenance wording (§6.2 option (a)):
   transition to committed under poison, claim scope
   excludes poisoned observations (already does in `08`).
