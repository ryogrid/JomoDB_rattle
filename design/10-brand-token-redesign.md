# 10. Brand/token redesign: connecting the abstract map to the code

Status: implemented in part (phase 4, stages (a)-(c),
Tier A / no-brand fallback). Prototypes spot 2 (counted
pin-fragment algebra, reduced one-key/two-view form;
writer-denied and duplicate-auth negatives refused) and
spot 3 (force-abort bundle; shadow-check removal refused)
passed. Landed: `flush_exact` bound + commit synced
watermark + write-back exact flush; exact in-entry
provenance with validate compare/learn (relearn after
entry removal/reopen scoped out); Tx pinned shadow +
generation invalidation with temporal ensures, scan
ascending/in-range/pinned-shadow ensures, rollback
restored-list runtime check. Not landed: public brand
API `Db<B>`/`Tx<B>` (owner decision, section 14),
dynamic Tier B pin-fragment algebra, lock-table
transition in exchange form, whole-tree abstract map,
recovery content fold on real code, literal same-session
WAL identity. The review found five Critical defects in
the first version of this document; this revision resolves
each by redesign or explicitly scopes the affected claim
out. Do not implement from the pre-review text.

The question is what redesign would let contracts state, and
the verified build prove, the statements that
`07-io-claims.md` section 6, `08-repeatable-read.md`
section 3 and `09-no-dirty-reads.md` section 2.3 step 3
record as inexpressible today:

- cell bytes equal the provenance value (`09` step 3);
- the lock-table transition itself (grant recorded, denial
  leaves the table unchanged), not only the pure holder-list
  functions;
- the tree as an abstract map: `get` returns the map's
  value, `put`/`erase` update the map, scan returns
  ascending in-range entries, locate returns the page whose
  range contains the key;
- repeatable read as a temporal contract on `Tx` (successive
  reads on one handle, pinned views stable across other
  transactions' commits), composing the per-step invariant
  of `08` section 2.1 and the abstract trace theorem of
  `08` section 2.2 with real execution instead of by an
  informal correspondence;
- the WAL rule and commit durability in literal form:
  same WAL session, sync postdating the write that covers
  the commit record, `synced ≥ commit_end`, flush clamp,
  WAL sync before page write-back across the two sessions;
- recovery content: the recovered abstract map equals the
  fold of the committed records recovery read.

The short answer, corrected: no single mechanism covers
these, and two of the three mechanisms in the first version
do not work as placed. What survives review is:

1. **One brand per `Db` instance, with caller-supplied
   pairs.** Every meeting across a mutex (`Half::update`,
   `Element::exchange`/`join`) requires proving the two
   ghost names equal. The only way to state that equality
   for objects separated by a mutex is a brand trait whose
   ghost names both sides' invariants cite
   (`#[keyed_by(BrandTrait)]`, as in rattle's counter and
   keyed-channel examples and the section 13 prototype).
   A pair created inside generic code has a fresh name no
   invariant can cite, so pairs are created by the caller
   and the brand ghost names are instantiated from them in
   the caller's `proofs/Invariants.antt`. Fixed-count names
   (WAL session, DB session, log state, one algebra element
   for the whole `Db`) fit this; a name per dynamic key
   does not. The public API therefore becomes
   `Db<B>`/`Tx<B>` with pairs supplied at open, or the
   literal-identity claims are scoped out (section 7).
   The first version's "public API unchanged, phantom
   optional" claim is withdrawn.
2. **Session tokens** (std `Half` pairs, brand-named):
   mates in the disk wrappers and `LogState`, tokens in a
   caller-held bundle. This is what the section 15.1
   prototype proves, in single-owner shape. Concurrent
   committers and write-back threads cannot each hold
   `&mut Bundle`, so in the real code this mechanism alone
   gives either a token mutex with weaker, existential
   ensures plus an exact-flush bound, or it must be
   combined with algebra agree fragments for caller-visible
   identity (section 3.2). Placing the token inside
   `LogState` or `BufferPool`, as the first version did,
   does not work: disk I/O runs outside those mutexes and
   commit/write-back ensures cannot name a token behind a
   mutex.
3. **Capacity-counted algebra fragments**
   (`std::algebra::Element<A>`, one element name per `Db`,
   brand-named): authoritative fragments in lock entries,
   frames/deposits and `TxState`; no authoritative bundle
   in the `Tx` handle. This is the only mechanism found
   that ties cell bytes to provenance across split while
   keeping read latches shared and keys dynamic, and the
   only one that gives dynamic keys pin fragments at all
   (split from the `Db` element, all sharing its name).
   The compose function must count capacities; the first
   version's assertion-set union is unsound for the update
   frame arguments it was asked to carry (section 3.3).
   It remains by far the most proof work.

Pin tokens as originally designed — one `Half` pair per
granted key lock, mate in the entry, token in the `Tx`
handle — are **withdrawn**, for two independent reasons:
a `Half` pair has exactly two halves, so it cannot serve
two shared holders of the same key (section 3.1), and a
dynamically created pair's name cannot be cited by the
token and entry invariants, so the meeting's name-equality
precondition is unprovable (section 2). Per-holder pairs
fix the first and not the second. Exact provenance with
the value included does not need pin tokens: both halves
stay in the entry as today (`09` section 6.1) with the
count encoding the exact value, and `validate`/`mark_*`
ensures state the exact provenance existentially. What
pin fragments buy, if the algebra gate passes, is the
table transition and temporal composition in contract
form; without the algebra, those stay at the current
boundary and the claim wording must say so.

Two boundaries survive every variant and must stay in the
claim wording (section 6.3): bytes read from disk have no
content ensures in std's filesystem model, so after a page
is evicted and loaded again the cell-to-map tie is either
scoped out for that page, restored by a runtime image
comparison (a semantics change in the corrupt-media case),
or trusted via `Owns` (sections 3.3, 5.4, 12) — keeping a
deposit fragment does not by itself close this, contrary
to the first version's section 6.2; and physical crash
durability is a property of the storage stack, not of
session histories. The redesign recovers literal
*session-history* statements, not "data survives a crash"
as a theorem about hardware.

## 0. Review disposition

| Critical finding | Disposition in this revision |
|---|---|
| Pin token shared holders: one `Half` pair cannot serve multiple S holders; re-lock/upgrade/release-one-of-many unhandled | Pin `Half` tokens withdrawn (section 3.1). Shared holders get counted `Pin` algebra fragments split from the `Db` element, issued/returned by exchange with the entry's `AuthKey` fragment, which counts outstanding pins. Gated by prototype spot 2 (section 15.2). Without the algebra, exact provenance stays in-entry and table-transition/temporal claims are scoped out. |
| Force-abort bundle ownership: bundle in the `Tx` handle is unreachable from shutdown force-abort of a live handle, and from pending-undo retry after drop | Authoritative bundle moves into `TxState` behind its mutex, where every finishing path already serializes (section 5.2). The handle carries only a runtime pinned-view shadow; temporal ensures are over the shadow, with a runtime correspondence check for the accessed key and view invalidation on the first post-force-abort call. Gated by prototype spot 3 (section 15.3). |
| Algebra capacity counting: assertion-set union is idempotent, so authoritative assertions duplicate by split and update `MaySplit` arguments fail against hypothetical pin/duplicate fragments in `others` | Compose redesigned as capacity-counted assertion multisets: authoritative capacity 1 per key/page/shape/tx, pins counted against the `AuthKey` pin count, session agree fragments monotone and duplicable (section 3.3). Holder-list facts alone never discharge `MaySplit`; only compose validity restricts `others`. Gated by prototype spot 2. |
| Load boundary contradiction: section 6.2 claimed cell = map for resident/deposited pages while section 6.3 scoped load out; attaching a deposit fragment to a loaded image is exactly the unprovable step | Reconciled by scoping: the cell/map theorem is conditional on the page not having been evicted-and-loaded since its fragment was deposited, unless the owner chooses runtime image comparison or trusted `Owns` (sections 3.3, 5.4, 6.2, 6.3, 14). Deposit retention is necessary but not sufficient and is no longer presented as closing load. |
| Session token placement contradiction: token in `LogState`/`BufferPool` cannot meet at disk I/O (state mutex never held across I/O; spill/flush/write-back concurrency) and cannot be named by commit/write-back ensures | Placement redesigned (section 3.2): caller-held bundle in the prototype; in real code either a token mutex held only for the disk call plus exact-flush bound and existential session ensures, or algebra agree fragments per caller for literal identity. `LogState`/`BufferPool` placement withdrawn. Prototype spot 1 run (section 15.1). |
| (Underlying several above) Name equality at meetings needs a brand; public API unchanged was false | Brand-per-`Db` with caller-supplied pairs is now a stated prerequisite and an owner decision (sections 2, 7, 14). If rejected, literal identity claims are scoped out and only the no-brand fallbacks (exact-flush runtime gate, in-entry exact provenance, shadow temporal ensures modulo correspondence check) remain. |

Recommendation, unchanged from the review: prototype the
three key spots before implementing, session token first.
Section 15 gives pass/fail criteria for each. Implementation
phases in section 9 are gated on them; a failed gate stops
at the corresponding scoped-out boundary with claim wording
updated, not at a weakened contract.

## 1. Constraints

- **Behaviour and file format unchanged**, except where a
  phase explicitly lists a decision for the owner
  (section 14). Page format, WAL record format, meta page,
  error taxonomy, No-Wait SS2PL, scan phantom semantics,
  latch protocol and lock ordering are inputs, not
  variables. Ghost tokens/fragments are zero-size; runtime
  shadows already accepted as precedent (`durable_end`, the
  `09` observed shadows) may grow only where listed. The
  candidate behaviour changes are enumerated, not smuggled:
  brand API at open (section 7), exact-flush error on a
  target past `next_lsn` in states the current code clamps
  (section 3.2), runtime image comparison on load
  (section 5.4), pinned-view correspondence check answering
  `Corrupt`/abort on a mismatch that is unreachable in
  correct operation (section 5.2), and deposit/shadow memory
  growth (sections 5.1, 5.4). Each needs the owner's
  go-ahead before its phase starts.
- **No new trust base by default.** The current build uses
  no axioms and no user-defined `Owns`
  (`docs/VERIFICATION.md`, "Trust base"). A phase that
  needs either stops at its gate and returns to the owner
  (section 8 audits what each mechanism actually trusts;
  section 12 is the fallback if `Owns` proves unavoidable).
- **Scope exclusions carry over** from `08` section 1.1
  unless a phase closes one: internal `pub` modules
  bypassing key locking, a second process on the same
  files, tx-id wrap. Section 7.3 closes the first by
  sealing the internal API, which is an API decision, not
  a proof trick.
- **Each phase lands proved**: verified build exit 0, no
  axioms, `tests/run-all.sh` green including C++
  bidirectional compatibility, README/`docs/VERIFICATION.md`
  claim wording updated in the same round. No phase may
  weaken an existing ensures to make room; the new
  contracts are strengthenings or new statements over new
  ghost state. A prototype gate that fails scopes the
  claim out in wording; it does not weaken a contract to
  fit.

## 2. Why the current vocabulary cannot state these

The boundary is one fact with several faces: a plain
`Mutex<T>`/`RwLock<T>` contract model is its level (`Unit`
unlevelled), so a `&self` method cannot name the contents
behind the lock, and two calls' existential witnesses may
differ in proof logic even when reachable states always
use the one object.

- `LockManager::try_acquire(&self)` over
  `Vec<Mutex<HashMap<String, LockEntry>>>` (64 stripes):
  the grant decision and holder transitions are proved over
  holder lists, the entry invariant is proved, but "the
  table now records this holder" has no contract form.
- `Tree::get/put/erase/scan_range_visit(&self)`: pages sit
  behind buffer-pool frame `RwLock`s, the root latch and
  the disk files. There is no contract-visible value an
  abstract-map ensures could quantify over; the
  `TODO(proof)` items in `tree.rt` are inexpressible, not
  merely unwritten.
- `Tx` state behind `Arc<Mutex<TxState>>`: `Tx::get`
  ensures can name the key, the result and shadow fields,
  never the read set, the locks held or what a previous
  `get` returned. Temporal composition is therefore not a
  contract, however good the per-step invariant is. Every
  `Tx` method and shutdown force-abort serialize on the
  `TxState` mutex (`tx.rt`, `db.rt: force_abort_all`), and
  a live handle can be idle in another thread while
  shutdown force-aborts it; any authoritative per-tx ghost
  state must therefore live in `TxState`, not in the
  handle (section 5.2).
- Disk wrappers behind `Mutex<DiskWalFile>` /
  `Mutex<DiskDbFile>`, `LogState` behind
  `Mutex<LogState>`: session identity, watermark-to-session
  tie and flush clamp are lost across lock releases
  (`07` section 6). Cover degrades to a per-byte union over
  any WAL-opened session. The lock discipline matters for
  any token placement: the append mutex is never held
  across file I/O, spill/direct writes and flush write+sync
  run outside it, flushers serialize on `flush_mutex`,
  appends never take `flush_mutex`, and the disk wrapper
  mutex is held across each individual write/sync
  (`log_manager.rt` header, `disk.rt: wal_write_at`,
  `wal_flush`). Write-back holds a frame read latch, not
  the pool state mutex, across WAL flush and page write
  (`buffer_pool.rt: write_back_frame`).
- `dyn WalFlusher`: `NoopWalFlusher` returns `Ok` without
  flushing, so a trait ensures "Ok ⇒ synced covering lsn"
  is false, and a ghost member on `dyn` has no generated
  proof. The write-back WAL rule cannot be stated at the
  trait boundary at all.
- `HashMap`'s contract model is its entry list
  (`specs.hashed.Map`), in no canonical order. Encoding a
  table into a ghost count therefore needs either an
  order-insensitive encoding with a permutation-injectivity
  proof, or a maintained shadow whose lookup agrees with
  the map. The shadow is cheaper (section 5.1).
- Read latches: exchanging a ghost fragment inside a frame
  needs `&mut` on it, i.e. the leaf write latch, for
  `get`/scan. That changes concurrency behaviour
  (`09` section 5.3). Any design that needs to *meet* the
  page ghost on every read is disqualified by section 1;
  the read side must be discharged by agreement validity,
  not by meeting (section 3.3).
- Dynamic keys and naming: a `Half` pair's name is fresh at
  `Half::pair()`; a brand trait's ghost names are
  instantiated in `proofs/Invariants.antt` from
  caller-supplied pairs, fixed in count at construction.
  No proof term written beforehand denotes "the name for
  key `k`" for arbitrary `k` (`09` section 5.1), and
  `Half::update`/`Element::exchange` require proving the
  two names equal. Designs must therefore either create
  names at grant/open time and carry them in tokens whose
  invariants can cite them — which, for a name created
  inside generic code, they cannot — or use one
  brand-named element for the whole `Db` and split
  fragments dynamically, every fragment inheriting the
  element name. The second is the only route found; it
  makes the brand API of section 7 a prerequisite, not an
  ergonomic option.
- Shared holders: a `Half` pair is two halves. One mate in
  the lock entry leaves exactly one token for however many
  shared holders the key has, and `Half` does not split.
  Any per-holder token design must give each holder its
  own counted fragment or pair, and must handle re-lock by
  the same transaction, S→X upgrade, and release of one
  shared holder while others remain (section 3.1).
- `MaySplit` quantifies over all `others` models:
  `Element::split`/`exchange` require that every `others`
  validly composing with the old whole still composes
  validly with the new whole. Facts about actual holders
  do not restrict that quantification; only the compose
  function's validity does. An update argument of the form
  "no other pin can exist because the writer holds X" is
  therefore not a `MaySplit` proof unless compose validity
  itself excludes a pin fragment in `others` — which is
  what capacity counting is for (section 3.3).

## 3. Mechanisms

### 3.1 Pin fragments: shared holders, exact provenance, table transition

The original pin-token design is withdrawn. Two defects,
either fatal:

1. **Shared holders.** One `Half` pair per key gives one
   external token. Two transactions holding S on the same
   key — the normal repeatable-read case — cannot both
   hold it, `Half` cannot split, and releasing one holder
   while the other remains has no meeting to perform.
   Per-holder pairs (entry stores a mate per holder, all
   counts equal by entry invariant, transitions only by
   the sole X holder updating its own pair) fix the
   counting, but not:
2. **Naming.** A pair created at grant time inside
   `try_acquire` has a fresh ghost name. The token
   invariant cannot cite it, the entry invariant cannot
   cite it, and `validate`/`mark_*`/`release` therefore
   cannot discharge `Half::update`'s name-equality
   precondition. Brand names are fixed in count at `Db`
   construction and cannot name dynamic keys
   (section 2). There is no runtime name to check; the
   failure is a proof failure at every meeting site.

What replaces it, in two tiers:

**Tier A (no algebra, no brand): exact provenance in
entry.** Keep both halves in the `LockEntry` as today
(`lock_manager.rt: LockEntry`, `09` section 6.1), with
the count encoding exact provenance, value included:

```
Prov ::= Committed(Option<Value>)
       | Uncommitted(TxId, Option<Value>, Option<Value>)
         -- new value, before-image
```

`Value` is a byte list of at most 4025 bytes; encoding
into a count is base-256 folding with a length prefix,
decode its inverse on bounded inputs, plus a pending bit
(section 4). The entry invariant ties decoded provenance
to holders as today, now with the value:
`Uncommitted(U, v, before)` implies holders is exactly
`[(U, Exclusive)]`. `try_acquire` grant ensures state the
provenance class and, existentially, the exact provenance
at grant; `mark_uncommitted`/`mark_committed`/
`mark_committed_keep` ensures state the exact new
provenance; `validate` ensures `ObservedOk` in class form
with the actual status/tx and the observed value as the
witness value — exactly today's claim with a stronger
ghost. This tier does **not** state the table transition,
does not tie cell bytes to the provenance value (`09`
step 3), and does not compose temporally. It is cheap,
brand-free, and strictly stronger ghost state than today;
it is the fallback if the algebra gate fails, and the
claim wording must keep the step-3 and table-transition
boundaries explicit.

Entry removal and re-creation, exact form: removal on
release-to-empty forgets the committed value, and a
re-created entry's initial count must encode
`Committed(v)` for the value the cell actually holds.
Options as before: (a) never remove entries (memory ∝
distinct keys ever locked); (b) deposit committed
provenance in a per-stripe shadow on removal and withdraw
on re-creation (runtime shadow duplicating values, memory
cost); (c) re-learn `v` from the cell at first grant
under the leaf latch and set provenance from the observed
bytes — sound for the observation claim because any
uncommitted writer would still hold the entry, so removal
only happens committed and re-creation cannot observe an
uncommitted value; the invariant statement becomes
"provenance is the value at first grant since removal,
updated by every writer transition since", and the
no-dirty-reads derivation must cover the gap explicitly.
Route (c) is the default, (b) the fallback, (a) only if
memory is accepted. Note (c) needs grant and cell read in
the existing order (lock before tree access in
`get`/`put`/`delete_`; scan already grants under the leaf
read latch), value read after grant before validation,
where `validate` runs today. In Tier B the deposit
fragment of section 3.3 plays role (b) in ghost form,
subject to the load boundary.

**Tier B (algebra): counted `Pin` fragments.** The
`Db` element (section 3.3) splits dynamically; every
fragment carries the brand element name, so meetings
discharge name equality from invariants. Per key:

- `AuthKey(key, prov, pin_count)` fragment in the lock
  entry, capacity 1 (section 3.3).
- `Pin(tx, key, value)` fragment per holder, stored in
  the holder's `TxState` bundle (section 5.2), counted
  against `AuthKey.pin_count` by compose validity:
  the total number of `Pin` assertions for `key` in any
  valid composition is at most `pin_count`, and at most
  one per `(tx, key)`.

Grant is an exchange, under the stripe mutex, between
the entry's `AuthKey` fragment and the requester's
`TxView` fragment (also in `TxState`): `pin_count`
increments and a `Pin(tx, key, prov.value)` assertion
appears in the requester's fragment. Denial performs no
exchange; the denial ensures (named conflicting holder,
requester bundle unchanged) plus the fact that no fragment
changed is the table-unchanged statement in the only form
contracts can state. Re-lock by the same transaction is
not a second grant: the bundle already holds the `Pin`,
`try_acquire` returns `AlreadyHeld` and issues nothing;
the bundle invariant (keys ↔ pins bijection, section 5.2)
is what makes "already held" and "holds a pin" the same
fact. S→X upgrade by the sole holder exchanges
`AuthKey`+`TxView` to record the mode change with
`pin_count` unchanged (still 1, the upgrader's own pin);
upgrade with other shared holders present is denied by
the grant rule before any exchange. Release of one
shared holder exchanges `AuthKey`+that holder's `TxView`:
`pin_count` decrements, its `Pin` disappears, other
holders' pins and the committed provenance are untouched
— compose validity (total pins ≤ `pin_count`) is what
makes the frame argument go through, not the holder list.
Release-to-empty additionally removes the entry and
deposits or drops the `AuthKey` fragment per the
re-creation route above. `mark_uncommitted`/
`mark_committed` are exchanges between `AuthKey` and the
writer's `TxView` requiring `pin_count = 1` with the
writer's own pin present in the exchanging fragment;
`MaySplit` then excludes any other pin in `others`
(total would exceed `pin_count`), any duplicate
`AuthKey` (capacity), and — via the history component —
a lagging `PageContent` (section 3.3). `validate` needs
no exchange: the reader's `Pin` value, the `AuthKey`
provenance and the cell agree by composition validity
under the shared latch, which is the point of the
algebra.

What Tier B buys over Tier A: the table transition at
grant/denial/upgrade/release in exchange form, exact
`ObservedOk` with the real value tied to the cell
(subject to load scope), and temporal composition over
the `TxState` bundle plus handle shadow (section 5.2).
What it costs: the whole algebra of section 3.3 and the
brand API of section 7. Prototype spot 2 (section 15.2)
gates it with two shared readers, which is the case the
original design could not express at all.

### 3.2 Session tokens: WAL rule, flush clamp, commit sync

Three brand-named `Half` pairs, created by the caller at
open (section 7): WAL session, DB session, log state.
Mates live in `DiskWalFile`, `DiskDbFile` and `LogState`
respectively, each wrapper invariant tying the count to
the runtime shadows it already tracks (`base`/`covered`/
`synced`; page-write code; `next`/`written`/`flushed`),
with a pending bit in each count (section 4, prototype
section 15.1). Tokens live in a bundle. Where the bundle
lives is the placement question the first version got
wrong; there are three placements, with different claims:

**(i) Caller-held bundle (prototype shape).** Append,
flush and write-back take `&mut Bundle`. Meetings happen
inside the wrapper mutexes; ensures are stated over the
bundle counts before/after, so successive calls compose
and the WAL rule is a conjunction over bundle components
at return with the order given by the body sequence.
Section 15.1 proves this shape, including exact flush,
clamp flush, commit-shaped append+flush, and write-back
on a spawned thread through the moved bundle. Its limit
is ownership: one bundle, one owner at a time. Real
commit, write-back, spill and shutdown callers are
concurrent and cannot each hold `&mut Bundle`; group
commit means one committer's flush syncs another's
record. This placement alone does not fit the real code.

**(ii) Token mutex inside `LogManager`/`BufferPool`
(real-code default without algebra).** The WAL token sits
behind a dedicated `Mutex<SessionToken>` in `LogManager`,
the DB token behind a mutex in `BufferPool` taken only
for the `write_page` call, not across the WAL flush. The
log-state pair of the prototype is dropped in this
placement: ensures are over returned watermarks, and
meeting a log token under the append mutex while a spill
holds the WAL token across its write and then needs the
append mutex to advance `written` would deadlock. Disk
methods take `&mut` token and meet the mate inside the
wrapper mutex. Lock order is token mutex → wrapper
mutex; the token mutex is never held across a `LogState`
condvar wait and never acquired while holding the append
mutex. `flush_exact` therefore snapshots, waits out
in-flight writes and copies bytes under the append mutex
first, drops it, and only then takes the token mutex for
write+sync; a spill takes the token mutex only after
dropping the append mutex, and re-takes the append mutex
after releasing the token. Fitting appends never take
the token mutex and are unaffected; spill-vs-flush
serialization does not change in kind (they already
serialize on the WAL wrapper mutex). Ensures at this placement cannot name
the token (behind a mutex), so they are stated over
returned watermarks and existential session predicates —
stronger than Tier 2 in exactly one respect, the bound:

- `flush_exact(target)` returns `synced` with ensures
  `synced ≥ target` and `SyncedCover` for some WAL-opened
  session over `[base, synced)`, or returns an error.
  Inside, it snapshots `next`/`written` under the append
  mutex, errors if `target > next`, waits out in-flight
  writes intersecting the target as today, copies the
  buffered prefix, drops the append mutex, then under the
  token mutex copy-writes meeting the WAL token
  (`covered` advances to at least `target`) and syncs
  meeting it again (`synced = covered` at the meeting,
  exact because the meeting is inside the wrapper mutex),
  then re-takes the append mutex to advance `flushed`. The bound `synced ≥ target` is proved from the
  token counts inside the body and exported as a returned
  value; no watermark monotonicity across lock releases
  is needed, because the target-vs-`next` check is inside
  the same call. This replaces the clamp for commit and
  write-back callers. Behaviour: a target past `next`
  errors instead of clamping. Reachable commit
  (`commit_end` just appended) and write-back (page LSN
  is an appended record end) targets are never past
  `next`, so reachable behaviour is unchanged; the error
  path is a poison/`Io` path like other flush failures.
  It is still listed as a behaviour decision (section 14)
  because the internal contract changes.
- `flush_clamp(target)` keeps today's semantics and
  ensures: `synced ≥ goal`, `goal = min(target, next at
  entry)` stated existentially with the disjunction, as
  in the prototype. The test helper's clamp use
  (`flush_up_to(1_000_000)`) stays on this variant.
- Commit ensures: writing commit `Ok` ⇒
  `synced_shadow ≥ durable_end` (both handle shadows,
  updated from `flush_exact`'s return) and a synced
  WAL-opened session covering `[base, synced_shadow)`.
  Same-session identity across the append, the write and
  the sync is proved inside `flush_exact` at the meetings
  but exported only existentially; the wording must not
  claim literal identity at the `Tx` boundary.
- Write-back ensures: `Ok` ⇒ returned `synced ≥ page_lsn`
  from the `flush_exact` call that precedes `write_page`
  in the same body, and a DB-opened session covering the
  page range. Cross-session order is body sequence plus
  the bound; again, identity is existential at this
  boundary.
- Spill/direct writes meet the WAL token under the token
  mutex, so `covered` in the count is exact at every
  meeting; appends that fit the buffer meet no token and
  advance `next` in `LogState` only. The first version's
  "`LogState` invariant: count decode equals runtime
  watermarks across waits" is withdrawn: while a flusher
  holds the token across sync, fitting appends advance
  `next`, and no invariant can tie a count the appenders
  cannot meet to watermarks they are changing. Watermark
  facts are snapshot values inside bodies plus the token
  count at meetings, not a `LogState` type invariant
  tying the two.

`dyn WalFlusher` is removed in all placements: the buffer
pool holds `Arc<LogManager<B>>` directly and calls
`flush_exact`; `NoopWalFlusher` leaves the verified
surface and the test helper constructs a real log manager
over a scratch disk (section 14). A generic trait with a
vacuous no-op token is rejected: it would state the WAL
rule only for the real instantiation while keeping a
second, meaningless instantiation in the surface.

**(iii) Algebra agree fragments (literal identity).**
`AuthSession(base, covered, synced)` capacity-1 fragment
in the WAL wrapper, `AuthDbSession` likewise, and
duplicable monotone agree fragments
`AgreeSynced(s)` / `AgreeDbWritten(page)` split from the
`Db` element into each `Tx` handle (commit), each
write-back call (split from a pool-held master agree
fragment under the pool state mutex, returned or dropped
after), and shutdown. Compose validity: agree `s` with
auth `synced` is valid iff `s ≤ synced` (and base/session
components match); auth updates are monotone, so
`MaySplit` for advancing `covered`/`synced` holds against
any agree fragments in `others`. `flush_exact` takes
`&mut` agree fragment, exchanges it with the auth
fragment inside the wrapper mutex at sync, and ensures
the agree component `≥ target`; commit ensures are then
over the handle's agree fragment, whose name is the `Db`
element name — literal same-session identity in contract
form, composable across calls on that handle. Spill
writes advance auth `covered` by exchange with a scratch
fragment held in the wrapper; no caller fragment is
needed because agree validity is monotone. This is the
only placement that states the literal WAL rule at the
commit/write-back boundary, and it depends on the algebra
gate. A stale agree fragment in a force-aborted handle is
harmless (monotone lower bound, droppable), unlike a pin
fragment (section 5.2).

Contents remain partial in all placements: occupancy and
synced bounds do not prove bytes. With the record
encode/decode round-trip lemma (section 5.6) and append
ensures tying the appended byte list to the record,
"the write covering `[lsn, durable_end)` carried the
Commit record's encoding" is statable at the append site.
Byte content of the synced prefix would need the session
encoding to carry written ranges with their byte lists —
the whole WAL in ghost state. Possible, listed as
optional phase 8b with its own gate, not assumed.

`wal_set_len` (truncation at checkpoint/recovery) resets
`base`; the token/agree meeting there re-encodes with the
new base and ensures state that cover/sync claims restart
from it. Reopen creates new pairs/element under a new
brand instantiation; no claim crosses `Db::open`,
matching Tier 2's base-relative statements. `close_files`
meets both session tokens a final time in placement (ii);
in placement (iii) it exchanges auth fragments with the
scratch fragment and drops them. Shutdown ordering
(force-abort, checkpoint, close) is unchanged.

**No-brand fallback.** If the brand API is rejected
(section 14), placements (i)–(iii) are all unavailable —
meetings cannot discharge name equality — and the session
phase reduces to: `wal_flush` returns the synced
watermark with its Tier 2 ensures, `flush_exact` checks
`synced ≥ target` at runtime and errors otherwise, commit
and write-back ensures state the bound over returned
values with existential session predicates. The bound is
then proved by the runtime check, not by token meetings,
and identity remains Tier 2 existential. This is still a
strict strengthening of Tier 2 wording (`synced ≥
durable_end`, `synced ≥ page_lsn`) and should be landed
even if the brand is rejected, with the error-on-short-sync
behaviour decision stated.

### 3.3 Algebra fragments: capacity counting, cell bytes, abstract map

The page tie needs ghost state that (i) lives with the
cell wherever it moves (frame, split sibling, deposit on
eviction), (ii) agrees with the lock entry's provenance
and the transaction's pinned view without meeting on
every read, and (iii) splits/merges as pages split and
transactions begin/end. That is a separation algebra, and
std provides the mechanism: `Element<A>` where
`A: Algebra` supplies a ghost `compose` on `Model` parts.
`Element::split/join/exchange` require proving
`IsAlgebra compose` (commutative, associative, validity
hereditary) and `MaySplit` frame conditions at each
redistribution. The compose definition is *not* a trusted
assertion in the `Owns` sense: a degenerate compose makes
the desired ensures unprovable, provided `IsAlgebra` is
actually discharged at each split/exchange (it is a
`requires`). Section 8 audits the remaining trust.

**Why set union fails.** The first version defined a part
as a set of assertions and compose as union-or-invalid.
Union is idempotent, so `split` can duplicate an
authoritative assertion (`AuthKey` into `AuthKey` +
`AuthKey`: the new whole equals the old, `MaySplit`
holds trivially), and an update exchange then cannot
prove `MaySplit`: `others` may contain the duplicate
`AuthKey` with the old provenance, or a `Pin` agreeing
with the old value, both validly composing with the old
whole and conflicting with the new. Holder-list facts do
not restrict `others` (section 2). Every authoritative
assertion therefore needs capacity counting, and every
agree assertion needs either counting against an
authoritative budget or monotonicity.

**Part design (capacity-counted assertion multisets).**
A part encodes a finite multiset of assertions with
counts; compose adds counts, or is `invalid` if the sum
violates a capacity or consistency rule:

```
Assert ::=
    AuthKey(key, Prov, pin_count)   -- lock entry, cap 1/key
  | Pin(tx, key, Option<Value>)     -- TxState bundle,
                                    -- cap 1/(tx,key),
                                    -- total ≤ pin_count
  | PageContent(page_id, Cells, lsn, dirty)
                                    -- frame/deposit, cap 1/page
  | TreeShape(root, separators, leaf_chain, version)
                                    -- Tree, cap 1
  | TxView(tx, pinned_map, write_set)
                                    -- TxState, cap 1/tx
  | AuthSession(base, covered, synced)
                                    -- WAL wrapper, cap 1
  | AuthDbSession(written_pages)    -- DB wrapper, cap 1
  | AgreeSynced(s)                  -- duplicable, s ≤ synced
  | AgreeDbWritten(page)            -- duplicable, monotone
```

Validity of a composed whole requires, per key/page/tx:
authoritative counts at most 1; total `Pin` count for a
key at most that key's `AuthKey.pin_count` (and if no
`AuthKey` for the key is present in the whole, pins for
it are still valid alone — validity is hereditary, so a
part by itself must be valid; the budget bites exactly
when `AuthKey` and pins compose, which is the `MaySplit`
frame situation); every `Pin(tx,k,v)` agrees with
`AuthKey(k,prov)` as committed-or-own with value `v`;
every `PageContent` cell for `k` equals `prov.value`, or
equals the before-image while `prov` is
`Uncommitted(tx, new, before)` and the page version lags
the provenance version (history component, bounded by
the in-flight writer); `TxView` pinned entries agree
with its `Pin`s; `TreeShape` leaf ranges agree with
`PageContent` high keys and cell key ranges; agree
components are at most the corresponding auth components
when both are present. Encoding is a canonical sorted
assoc list / finite map from assertion identity to
(count, payload), so compose is structural addition and
the `IsAlgebra` lemmas are about finite-map merge:
commutativity, associativity, and heredity (a sub-multiset
of a valid whole is valid — note `AuthKey(pin_count=2)`
alone is valid as reserved capacity; the budget is an
upper bound, not an equality, precisely so heredity
holds).

**Where the proof weight sits.**

1. `IsAlgebra` over the `Model` encoding of counted
   multisets, plus `MaySplit` helper lemmas per exchange
   kind (issue/return pin, update key, split page,
   deposit/withdraw page, begin/end tx, advance session).
   Self-contained specs/proofs module, prototyped before
   any code plumbing (section 15.2 gate). The encoding
   must make conflict detection a decidable symmetric
   function of the two parts; if the finite-map merge
   proof is too large, the gate fails and Tier A
   (section 3.1) is the final state for provenance.
2. `MaySplit` at updates, now discharged by counting:
   updating key `k` exchanges `AuthKey` (stripe mutex)
   and later `PageContent` (leaf write latch), never both
   held at once (section 5.3 ordering audit), with the
   history component covering the gap. Others cannot
   contain a second `AuthKey(k)` (capacity), a pin beyond
   the writer's own (`pin_count = 1` and the writer's pin
   is in the exchanging fragment, so any further pin
   exceeds the budget), or a conflicting `PageContent`
   (capacity, and the lagging-page rule). The holder-list
   lemmas of `08` section 2 and pinned-key lemmas of
   `08` section 2.1 are still consumed — to prove the
   runtime grant/mode facts that set `pin_count` and mode
   correctly — but they are not the frame argument.
3. Version/history discipline for the page lagging the
   provenance during a put (mark after tree put today:
   append WAL, tree put, then `mark_uncommitted`). The
   composed whole must be valid at every intermediate
   state the proof can observe, including panic/abort
   paths and pending-undo. Either the mark moves before
   the tree put (behaviour-visible only through crash
   states, which recovery already handles by undo; needs
   its own audit), or `AuthKey` carries the before-image
   as in section 3.1 and `PageContent` may match either
   value while the writer is active. The second is
   recommended; the undo path needs the before-image
   anyway.

**Abstract map and the load boundary.** With `AuthKey`
per locked key and `PageContent` per resident/deposited
page, the abstract map is defined in specs as the finite
map assembled from page contents over the leaf chain
(`TreeShape`). Keys with no entry and no cell are absent;
keys with a cell but no entry are committed with the cell
value (section 3.1 re-creation). The map definition must
not depend on which pages are resident: deposit fragments
on eviction (section 5.4) keep the assertion multiset
complete. Load is where this breaks, and the first
version contradicted itself about it: withdrawing a
deposit fragment and attaching it to a frame whose image
was just read is an exchange whose `MaySplit` requires
the loaded cells to agree with every pin/auth assertion
in `others` — i.e. image cells = deposit cells — which
no contract proves (`read_page` has no content ensures;
`09` section 5.2). Keeping the deposit does not close
this; it is what makes the load exchange unprovable.
Exactly three resolutions, owner chooses (section 14):

- **Scope out (default).** On load, the deposit fragment
  is dropped and a fresh `PageContent` fragment is created
  from the loaded image cells, redefining the abstract
  map for that page to what load returned. The cell/map
  theorem and exact repeatable read are then conditional:
  they hold for a key while its page has been continuously
  resident (or deposited-and-not-yet-loaded) since the pin
  was issued, and the claim ends for keys on a page that
  is evicted and loaded again. Pin/provenance class claims
  (Tier A) are unaffected. Wording must state the
  residency condition; a checksum-valid stale image is
  the excluded case, as today.
- **Runtime comparison.** Deposit retains the page image
  bytes (memory ∝ distinct evicted pages); load compares
  the read image against the deposit and answers
  `Corrupt` on mismatch, after which the exchange proves.
  Closes the boundary, changes corrupt-media semantics
  (stale-but-checksum-valid data that today is returned
  becomes `Corrupt`), costs memory. A bounded variant
  deposits only dirty-evicted images and scopes clean
  loads out.
- **Trusted `Owns`.** The load step's content assertion
  is a trusted definition (section 12). Closes the
  boundary on paper, adds to the trust base forever.

Recovery is not the same problem: at open there are no
pins and no deposit, the initial element is built from
loaded pages, and the fold theorem is base-relative to
the map load returned (section 5.7). The contradiction
was only ever about eviction-load during operation with
outstanding pins, and the revised claim wording in
section 6 keeps the two apart.

**Relation to Tier A.** `AuthKey`/`Pin` fragments and the
in-entry `Half` pair carry the same provenance
information. Migration introduces Tier A first (cheap,
brand-free, exact provenance), then replaces the entry
halves with the `AuthKey` fragment if the algebra gate
passes, keeping `validate`/`mark_*` signatures shaped so
`tx.rt` changes once. If the gate fails, Tier A remains
and no work is wasted.

### 3.4 Brand ownership summary

One brand trait per `Db` instance type, ghost names for
the WAL session, DB session, log state and algebra
element, instantiated by the caller from supplied pairs
(section 7). All token/fragment-bearing types are
`#[keyed_by(...)]` over it and generic in `B`; that
genericity propagates through `DbInner`, `Tx`, `Tree`,
`BufferPool`, `LogManager`, `DiskManager`, `LockManager`
and the registry. There is no non-generic internal core
with tokens bolted on: name equality is proved from
invariants citing `B`'s ghost names at every meeting.

| Ghost state | Created | Authoritative owner | Agree/token owner | Returned/destroyed |
|---|---|---|---|---|
| WAL/DB `Half` pairs (+ log pair in placement i) | caller, at open | disk wrappers (+ `LogState` in i) | bundle: caller (i), token mutexes (ii), — (iii) | close files (final meeting) |
| `AuthSession`/`AuthDbSession` fragment | `Element::new` split at open | disk wrappers | agree fragments in `Tx` handle / write-back call / shutdown | close files |
| `AuthKey` fragment | first grant / recovery | lock entry | — | entry removal: deposit or drop per load scope |
| `Pin`/`TxView` fragment | `Db::begin` / grant exchange | — | `TxState` bundle (never the handle) | commit/rollback/force-abort exchange in `TxState` |
| `PageContent` fragment | page creation / load | frame | — | eviction deposit; split redistributes; load per section 3.3 |
| `TreeShape` fragment | `Tree::new` / recovery | `Tree` (root latch) | scan accumulator snapshots (agree, versioned) | shutdown |

## 4. Ghost state definitions (specs)

New specs modules beside `specs/Lib.antt`; existing
predicates (`HoldersOk`, `ProvHoldersOk`, `ObservedOk`,
`KeyStep`/`KeyTrace`, Tier 2 cover predicates) are reused
or strengthened, not replaced wholesale.

- `specs/Map.antt`: `AbstractMap` as a sorted assoc list
  `List (Key × Value)` with `lookup`, `update`, `erase`,
  `range` (in-range restriction), sortedness/no-duplicate
  predicate, and the algebra lemmas (lookup-update same/
  other, range of update, ascending scan characterisation).
  Keys/values are `List ℕ` (byte lists), compared
  lexicographically as `compare_bytes` does; the comparison
  function's contract must be strengthened to state it
  decides the specs order (currently only −1/0/1 range).
- `specs/Prov.antt`: exact `Prov` with value and
  before-image, encode/decode for the in-entry count
  (status, tx, value bytes, before-image bytes, version,
  pending bit — the prototypes in sections 13 and 15.1
  show why pending-ness must be in the count itself: the
  invariant alone allows a stored pending state, and the
  next meeting must be able to prove cleanliness),
  `CommittedOrOwn`, exact `ObservedOk`.
- `specs/Algebra.antt`: `Model` encoding of counted
  assertion multisets (section 3.3), `compose`,
  `IsAlgebra` proof, `MaySplit` helper lemmas (issue/
  return pin, update key, split page, deposit/withdraw
  page, begin/end transaction, advance session, issue
  agree fragment). This module is the prototype spot 2
  gate artifact; nothing else in the algebra phase starts
  until it proves standalone with two shared readers.
- `specs/Session.antt`: session count encodings
  (identity is the brand ghost name, not a count
  component; counts carry `covered`/`synced`, page-write
  code, `next`/`written`/`flushed`, each with a pending
  bit), transition predicates for write/sync/truncate,
  exact-flush and clamp statements, strengthening the
  Tier 2 predicates rather than duplicating them. No
  runtime session-id predicate: a specs predicate over a
  runtime id that is not tied to the session history by
  construction would be meaningless identity wording and
  is explicitly not used.
- `specs/TreeShape.antt`: leaf chain, separators, high
  keys, page-content assembly into `AbstractMap`,
  locate/scan characterisations, residency condition for
  the load scope (section 3.3).

Encoding discipline, from the prototypes and `09`: every
encode has a decode and an inverse lemma on bounded
inputs, proved by induction in `proofs/` and added to the
default tactic ruleset; every `change` function is
instantiated per call site in `proofs/Invariants.antt`
and references only call arguments and the old count
(transitions are therefore written as functions of the
decoded old count plus arguments, which is why wrapper
helpers meet first with identity `change` to learn that
the token count equals the mate count before computing
the pending transition); intermediate states inside an
operation get explicit pending encodings, because struct
invariants are checked at every field assignment, not
only at lock release; helper methods are shaped
`&mut self` on the wrapped state with the mutex layer
thin, because guard-value field paths in proof clauses do
not connect to the dereferenced value without extra
lemmas (section 13).

## 5. Plumbing per module

### 5.1 `lock_manager.rt`

Stripes stay `Mutex<HashMap<String, LockEntry>>`. Tier A:
the entry keeps both `Half`s with exact-provenance count
(section 3.1); `try_acquire`/`validate`/`mark_*`/
`release_all` signatures unchanged, ensures strengthened
to exact provenance. Tier B: the entry holds the
`AuthKey` fragment instead of the halves;
`try_acquire` takes `&mut TxView` fragment (from the
requester's `TxState`, passed by `acquire_lock`) and
returns `Granted`/`AlreadyHeld`/`Denied(conflicting
holder)`, performing the pin-issuance exchange on grant
and no exchange on denial or re-lock; `validate` becomes
a validity argument plus holder check; `mark_*` and
release take the writer's/holder's `TxView` fragment and
exchange. A per-stripe ghost shadow assoc list, maintained
alongside the `HashMap` (insert/remove in the same
critical section, invariant: shadow lookup agrees with
map lookup, no duplicate keys), gives contracts a
canonical table value to state transitions over without
replacing the `HashMap` or paying assoc-list lookup cost;
the shadow is runtime keys only, memory proportional to
locked keys, which the table already pays. Stripe index,
No-Wait rule and holder transitions are unchanged;
`grantable`/`merged_holders`/`without_holder` contracts
are reused verbatim. Re-creation route (c) of section 3.1
needs the observed cell value passed to the grant path
that creates an entry; that plumbing (grant, then read,
then set provenance, then validate) is sequenced in
`tx.rt` where the order already exists, not inside the
stripe mutex across tree access.

### 5.2 `tx.rt` / `db.rt`: bundle in `TxState`, shadow in the handle

This section resolves the force-abort ownership Critical.
The authoritative per-transaction ghost state — `Pin`
fragments per locked key and the `TxView` fragment in
Tier B, nothing authoritative in Tier A — lives in
`TxState`, behind the mutex every finishing path already
takes: `Tx` methods, read-only `Drop`, writing `Drop`
(pending-undo marking), shutdown `force_abort_all` over
the registry snapshot, and pending-undo retry by rollback
or shutdown (`tx.rt: abort_transaction`, `Drop`;
`db.rt: force_abort_all`). `abort_transaction(inner,
&mut TxState)` therefore always has the bundle, whether
the handle is live in another thread, dropped, or driving
the abort itself. The registry needs no deposit slot;
the first version's deposit-on-drop design is withdrawn
because it cannot reach a live handle's bundle at
shutdown, and a bundle released without its pin meetings
leaves `AuthKey.pin_count` permanently positive and stale
pin fragments composing invalidly with later entries.

The `Tx` handle carries only runtime shadows: id,
`durable_end`, `synced_shadow`, agree session fragment
in placement (iii) (monotone, droppable, harmless stale),
and a pinned-view shadow `Vec<(key, value, own)>` plus a
view-valid flag. Temporal ensures are over the shadow:
each successful pinning method ensures the shadow
transition (entry for the accessed key set to the
observed value/own flag, other entries unchanged, valid
flag set); finishing methods and the first method after
force-abort ensure the shadow cleared and valid flag
unset. Successive successful calls compose by
substitution, which is the temporal contract. Two
mechanisms make the shadow honest:

- **Correspondence check.** The shadow can be stale
  exactly when force-abort ran between calls (phase no
  longer `Active`) or, defensively, if bookkeeping ever
  diverged. Each pinning method, under the state mutex
  after `check_usable`, compares the shadow entry for the
  accessed key against the `TxState` pinned map (Tier B:
  the bundle `Pin` value; Tier A: a runtime pinned map in
  `TxState` mirroring the shadow). On mismatch it aborts
  the transaction (`Corrupt`/`TxAborted` per existing
  taxonomy). This is what lets the body prove "result
  equals the old shadow entry" for a re-read without an
  invariant relating handle and state across the mutex,
  which cannot be stated. Cost is a linear scan of the
  pinned view for the accessed key, same order as
  `lock_keys` handling today; semantics change is confined
  to a state that correct operation never reaches, and is
  listed in section 14. Whole-view comparison is not
  needed: ensures quantify over the accessed entry and
  frame the rest by construction.
- **Invalidation.** Force-abort increments a generation
  counter in `TxState` and clears its pinned map/bundle
  through the normal abort exchanges. The handle shadow
  is not touched (it cannot be). The next handle method
  observes phase/generation mismatch under the state
  mutex, clears the shadow, and answers `DbClosed`/
  `TxNotActive` as today. The temporal claim is therefore
  conditional on successive successful calls, exactly as
  `08` section 1.4 ends the claim at shutdown/drop/
  finishing errors. `Drop` of a handle whose transaction
  was force-aborted does nothing to ghost state: bundle
  already completed in `TxState`, shadow and agree
  fragment drop with the handle.

Commit/rollback meet every pin through the bundle in
`TxState` (Tier B exchanges), transition provenance,
release, and clear the shadow. Poisoned commit,
`BufferFull` abort, residual split-placement
`ValueTooLarge` and every other finishing path in `08`
section 1.4 must complete or retain the bundle exactly as
it retains locks today; the audit table is `09`
section 6.2's transition coverage extended with a bundle
column. Panic paths: token/fragment types are `Drop`
without panicking and without I/O, so drop order cannot
introduce the `Drop` + `requires claim` problem `07`
section 4 solved for files. `Tx::from_parts` is removed
or made `pub(crate)` taking the state and id only; a
lying id shadow becomes impossible because the id is
checked against `TxState` under the mutex at first use
(correspondence check) or carried in the `TxView`
fragment. `Db::begin` splits the `TxView` fragment from
the `Db` element (Tier B) into the new `TxState`, or
creates the empty pinned map (Tier A); registration and
closing races are unchanged.

### 5.3 `tree.rt`

`Tree<B>` gains the `TreeShape` fragment under the root
latch (Tier B). `locate` ensures the returned leaf's
range contains the key and its `PageContent` fragment is
the one shape assembly uses for that range.
`get`/`lookup` ensure the result is the abstract map's
value at the leaf-latch linearization point, stated over
the caller's pin/view fragment passed from `TxState`, not
over `&self`, and conditional on the residency scope of
section 3.3. `put`/`erase` ensure the map update and
page-content transition including split: split
redistributes `PageContent` fragments between leaves
(split the frame fragment, join separator assertions into
`TreeShape`), ensures the assembled map is unchanged by
split itself and updated exactly at the key by the put.
`scan_range_visit` keeps the visitor closure; the
accumulator carries per-entry pins issued under the leaf
read latch into the scanning transaction's `TxState`
bundle (the state mutex is held across the scan today,
so bundle access in the visitor is already serialized;
force-abort waits for the scan, as it waits for any
operation). Scan ensures are per-entry exact
`ObservedOk`, strictly ascending keys, no duplicates,
every key in range, every value equal to the map value at
its pin moment, residency condition per entry. A
snapshot-equality scan theorem is false under phantom
semantics and is not claimed. Latch ordering audit: the
algebra update for a put meets `AuthKey` (stripe mutex)
and `PageContent` (leaf write latch) at the points where
each lock is already held, sequenced, never both at once,
with the history component covering the gap. If a meeting
order turns out to need both locks held, that phase stops
— lock ordering is behaviour.

### 5.4 `buffer_pool.rt`

Frames gain the `PageContent` fragment (Tier B) beside
`RwLock<TreePage>`, moved only under the frame write
latch or pool state mutex, never under a read latch.
`fetch` ensures the guard's page id and that the frame
fragment is that page's content assertion; read guards
expose it only as an agree snapshot for ensures, write
guards may exchange it. Eviction deposits the fragment
into a pool-owned deposit map keyed by page id
(zero-size values; runtime cost is the map structure,
proportional to distinct pages evicted — memory decision
in section 14; dropping clean deposits widens the load
scope-out and must be worded as such). Load follows the
owner's section 3.3 choice: scope-out (drop deposit,
fresh fragment from image, residency condition ends),
runtime comparison (deposit also retains image bytes,
`Corrupt` on mismatch, then withdraw), or trusted
`Owns`. The load path's claim/loading protocol (F1/F3)
is unchanged; fragment deposit/withdraw happens at the
remap points under the state mutex, image fill under the
write latch as today. `fetch_new` creates a fresh
fragment. Write-back calls `flush_exact(page_lsn)` on
`Arc<LogManager<B>>` directly (`dyn WalFlusher` removed,
section 3.2), then `write_page` meeting the DB token
(placement ii) or exchanging agree/auth fragments
(placement iii); it does not hold a DB token across the
WAL flush. Clock eviction, pin counts and latch modes
are unchanged; `pick_victim_locked` ensures gain "victim
unpinned" in fragment terms, closing the existing
`TODO(proof)` there.

### 5.5 `log_manager.rt` / `disk.rt`

As section 3.2, placement (ii) by default, (iii) if the
algebra gate passes, no-brand fallback if the brand is
rejected. `DiskManager<B>::new` takes the caller-supplied
pairs and returns the token bundle to the wiring code
(`build_inner`), which places it behind the token mutex
in `LogManager<B>` / `BufferPool<B>` or splits agree
fragments. Wrapper invariants tie counts to shadows with
pending bits; every disk method that touches a file meets
the corresponding token inside the wrapper mutex.
`append` ensures record occupancy (existing) plus, on
spill/direct write, the WAL token transition; fitting
appends meet no token. `flush_exact`/`flush_clamp` as
section 3.2; sticky-error paths preserve wrapper
invariants and leave token counts at their last meeting
values, with ensures stating the error case explicitly.
`close_files` meets both session tokens a final time;
shutdown ordering is unchanged, token meetings inserted
at existing sync points. Recovery/open paths that call
`wal_flush`/`sync_db` before `Db` publication use the
bundle directly (single-threaded phase, placement (i)
shape) and hand it to `build_inner` afterwards.

### 5.6 `log_record.rt` / `page.rt`

Pure-codec lemmas, no tokens: encode/decode round-trip
for legal records and meta pages, page invariant from
successful validation (cell order, non-overlap, keys
below high key, level/type match — validation already
runs on every load; the missing piece is the ensures that
a validated image satisfies the abstract page invariant,
which `PageContent` assembly needs), cell insert/delete/
split content transitions over `LeafData`/`SepData`
lists. Prerequisites for sections 5.3/5.7, can land
early and independently. Note the validated-page
invariant is about the image's internal structure, not
about equality with any deposited image; it does not
close the load boundary.

### 5.7 `recovery.rt` / open paths

Recovery builds the initial element: analysis reads the
WAL prefix (record reads already ensure bounds/monotone
offsets); redo/undo apply records through the tree with
fragment exchanges per `apply_image`, so the recovered
map ensures is a fold over the records actually read:
`recovered_map = fold apply base_map committed_records`,
loser undo restoring before-images. The base map is the
boundary: torn-page rebuild has empty base and the
theorem is complete; normal recovery's base is the map
assembled from loaded pages, defined by what load
returned, and the theorem states the fold over that base.
No pins exist at open, so the eviction-load scope-out
does not apply here; residency conditions start at
publication. Checkpoint/shutdown writes the checkpoint
LSN as today; the `wal_set_len` meeting re-bases cover
claims. `Db::open` ensures gain: the returned `Db<B>`'s
brand names are those instantiated from the supplied
pairs, its abstract map is the recovered map as above,
and no token/fragment from a previous instance can meet
it (name inequality by brand instantiation, stated where
the vocabulary allows).

### 5.8 CLI

The CLI defines a brand type, creates the pairs, and
instantiates the brand ghost names in its
`proofs/Invariants.antt` from the pair arguments, exactly
as `with_names` does in the prototypes. Its IO claim
threading is otherwise untouched. This is the visible
cost of the brand API and the reason section 14 asks the
owner before phase 1: every library user does what the
CLI does here.

## 6. Theorems that become statable

### 6.1 Without the algebra (Tier A + session placement ii or fallback)

- Exact provenance ghost: grant/mark/validate ensures
  state the actual provenance including value,
  committed-or-own, Shared forcing committed. `09` steps
  1–2 exact at the provenance level; step 3 (cell =
  provenance value) still open and worded as such.
- Flush bound and clamp: `flush_exact` Ok ⇒ returned
  `synced ≥ target` with a synced WAL-opened session
  covering `[base, synced)`; `flush_clamp` Ok ⇒
  `synced ≥ min(target, next at entry)` in existential
  goal form. Commit Ok ⇒ `synced_shadow ≥ durable_end`.
  Write-back Ok ⇒ a `flush_exact(page_lsn)` with
  `synced ≥ page_lsn` preceded the page write in the same
  body, DB session covering the page range. Session
  identity at these boundaries is existential (placement
  ii) or Tier 2 (fallback); literal identity is not
  claimed here.
- Temporal repeatable read over the handle shadow,
  modulo the page tie: successive successful pinning
  calls compose by shadow-transition ensures, re-read of
  a pinned key returns the shadow value (correspondence
  check, section 5.2), pinned view stable across other
  transactions' commits by the `08` section 2.1 per-step
  lemmas plus exact provenance. The claim ends at
  finishing errors, drop and shutdown force-abort, with
  shadow invalidation ensures on the next call. Phantoms
  remain exactly as `08` section 1.3 states. The abstract
  trace theorem's correspondence is replaced by
  per-operation ensures for point keys; scan remains
  per-entry.
- Lock-table transition: **not** stated at this tier.
  Grant/denial/upgrade/release are proved over holder
  lists and entry invariants as today. Wording must not
  upgrade this to a table theorem.

### 6.2 With algebra fragments added (Tier B + placement iii)

- Cell bytes = provenance value for every key with an
  entry, and = abstract map value for every key in a
  resident page, at every linearization point the
  contracts name — **conditional on residency**: the
  page has not been evicted and loaded again since the
  relevant pin/fragment was issued, unless the owner
  chose runtime image comparison or trusted `Owns` at
  load (section 3.3), in which case the condition is
  dropped and the chosen cost is stated in the wording.
- Lock-table transition at grant/denial/re-lock/upgrade/
  release, in exchange form with pin counting, including
  release of one shared holder among many.
- Tree abstract map under the same residency condition:
  `get`/`lookup` value, `put`/`erase` map update, split
  map-preservation, locate range, scan ascending/in-range/
  no-duplicate with per-entry map-value-at-pin-moment.
- No dirty reads exact and repeatable read temporal
  without the modulo clause, for point keys whose pages
  satisfy the residency condition; scan phantoms
  unchanged.
- Literal session identity: commit ensures over the
  handle agree fragment (`synced ≥ durable_end` in the
  `Db` element's session), write-back WAL rule as ordered
  agree/auth statements across the two sessions.
- Recovery fold theorem (section 5.7), complete for
  rebuild, base-relative for normal recovery.
- Buffer pool: fetch returns the named page's content
  assertion; eviction/write-back preserve the assembled
  map; load per the chosen boundary resolution.

### 6.3 Still not claimed

- Load content under the default scope-out: a
  checksum-valid stale image after eviction/reopen is not
  excluded, and theorems in section 6.2 carry the
  residency condition until the owner chooses runtime
  comparison (semantics + memory) or trusted `Owns`
  (section 12). Deposit retention alone does not close
  this and must not be worded as if it does.
- Physical durability across crash/power loss; sync
  semantics of the storage stack; torn writes below the
  page/WAL granularity the format already handles by
  CRC/rebuild (tested, not proved).
- Scan snapshot equality / serializability / snapshot
  isolation. Phantoms are semantics, not a proof gap.
- Deadlock freedom and liveness: unlevelled mutexes and
  latch ordering remain design properties; No-Wait makes
  key-lock deadlock impossible by construction, latch
  deadlock is excluded by ordering discipline, neither is
  a contract theorem here. Token-mutex lock order
  (section 3.2) joins the ordering discipline to audit.
  (Leveled locks are a separate redesign; the counter
  example shows the vocabulary exists, at the cost of
  level annotations everywhere.)
- Second process on the same files, tx-id wrap, and —
  until section 7.3 lands — internal `pub` bypass.
- Literal session identity and table transition at tiers
  that do not include the mechanism that states them
  (section 6.1). Each tier's wording is separate; do not
  carry Tier B wording into a Tier A build.

## 7. API impact

### 7.1 Public API: brand-generic, or claims scoped out

The first version claimed the public API could stay
unchanged. That is false for any design that meets ghost
state across a mutex: name equality needs a brand trait
whose ghost names the invariants cite, instantiated from
caller-supplied pairs (section 2). The public shape is
therefore:

```rust
pub trait DbBrand {
    ghost wal_name: { ℕ };
    ghost db_name: { ℕ };
    ghost element_name: { ℕ };
}
pub struct Db<B: DbBrand> { ... }
pub struct Tx<B: DbBrand> { ... }
impl<B: DbBrand> Db<B> {
    pub fn open(path, pairs: BrandPairs) -> Result<Db<B>>;
    pub fn begin(&self) -> Result<Tx<B>>;
    pub fn shutdown(&self) -> Result<()>;
}
```

The caller defines a brand type (or uses `std::marker::
Brand` for a single instance in a program), creates two
`Half` pairs and one algebra element, passes them to
`open`, and instantiates the brand ghost names from the
pair arguments in their `proofs/Invariants.antt` — the
`with_names` pattern of the prototypes and rattle's
keyed-channel example. Two `Db` instances in one program
need two brand types; reusing one brand type for two
instances makes the second instance's invariants
unprovable, which is the mechanism working as intended.
Method signatures, errors and the liveness table are
otherwise unchanged; `Db<B>` stays cheap-clone
`Send + Sync`, `Tx<B>` stays `Send` not `Sync`. Proof
obligations for library users grow by exactly the brand
instantiation; the `IsDbPath` precondition precedent is
not extended. Whether an existential/dyn erasure can hide
`B` inside a non-generic `Db` without losing the invariant
tie at later `begin`/`shutdown` calls is unproven —
`dyn` ghost members have no generated proof today
(section 2) — and is not assumed; if the owner wants it,
it is a fourth prototype spot with its own gate, not a
design assertion.

If the owner rejects the brand API, the scoped-out
alternative is Tier A plus the no-brand session fallback
(sections 3.1, 3.2): public API unchanged, exact
provenance ghost, flush/commit/write-back bounds over
returned values, temporal shadow ensures, and explicit
wording that table transition, cell tie and literal
session identity remain unproved. That is a coherent
stopping point, not a failure mode.

### 7.2 Internal API: breaking, deliberately

Genericity in `B` throughout the internal types;
`LockManager::try_acquire` exchange signature (Tier B);
disk method token parameters; `WalFlusher` removal;
`flush_exact`/`flush_clamp` split; tree method fragment
parameters; `Tx::from_parts` removal; bundle fields in
`TxState`. All internal; CLI and test helper are fixed in
the same phases. Each change is listed in its phase
(section 9) so the diff is auditable against behaviour:
signatures change, semantics do not, except the enumerated
decisions in section 14.

### 7.3 Sealing the internal surface

Today `tree`, `lock_manager`, `tx::TxState` etc. are
`pub` modules, and every claim in `08`/`09` excludes
direct use of them. With fragments, bypass becomes harder
(a caller without a pin fragment cannot mark or validate),
but `Tree::put` without a key lock would still break the
map theorem's hypotheses. Making the modules `pub(crate)`
and re-exporting only `Db`, `Tx`, `Options`, errors and
`Entry` closes the exclusion and lets claim wording drop
it. Breaking change for external users of the internal
modules — in practice CLI and test helper — needs the
owner's explicit go-ahead, separate from the proof work.

## 8. Trust base audit

Current trust base (`docs/VERIFICATION.md`): rattle
compiler, its standard library contracts, AnTT, at the
pinned commit; no axioms; no user `unsafe impl Owns`;
no `#[unconfined]` in library or CLI. Per mechanism:

- **Brand trait ghost names: no new trust.** The brand
  trait has ghost members and no methods; instantiation
  from caller-supplied pairs is checked in the caller's
  `Invariants.antt`. A wrong instantiation makes the
  invariants unprovable, not false ensures provable. The
  cost is API surface (section 7), not trust.
- **`Half` session tokens: no new trust.** `Half` is
  `Element<Halves>`; its `Owns` impl is std's, already
  trusted like `Mutex`'s. User-written parts are specs
  encodings, ghost invariants, contracts and
  `Invariants.antt` ghost instantiations — all checked.
  A wrong encode/decode pair makes ensures unprovable,
  not false ones provable, as long as inverse lemmas are
  proved rather than assumed; phase gates require the
  lemmas, and mutation checks (section 9) verify the
  contracts have teeth.
- **`Element<A>` algebra fragments: one new definition,
  checked where it matters.** `unsafe impl Algebra`
  supplies only the ghost `compose`. It is `unsafe` so a
  type can keep it, not because its correctness is
  trusted: `split`/`exchange` require `IsAlgebra compose`
  and `MaySplit` as proof obligations at every use. Audit
  points: (i) `IsAlgebra` must be proved for the actual
  counted-multiset compose, not a simplification;
  (ii) validity must actually encode inconsistency and
  capacity — a compose that never returns `invalid`, or
  that forgets a capacity rule, satisfies `IsAlgebra`
  trivially and proves nothing, and worse, an update
  `MaySplit` that should fail will succeed against a
  compose that forgot pin counting; the gate is that
  section 6.2 ensures are proved *from* validity and
  mutation checks (drop each capacity/conflict rule,
  expect the build to refuse the corresponding exchange)
  verify each rule is load-bearing; (iii) `Element::new`
  initial part is a ghost argument instantiated in
  `Invariants.antt` — it must match the recovered/empty
  map construction, checked by the open ensures.
- **`unsafe impl Send/Sync` for token/brand phantoms:**
  same class as existing `Tx`/`Db` phantoms and the
  prototypes. Audit: token types contain only zero-size
  ghost state plus existing handle fields; no new interior
  mutability. Each new impl is listed in its phase diff.
- **Counter-style `unsafe impl Owns`: new trust, not in
  the default plan.** In the counter example,
  `Tally<Brand>` owns `is_sum (names_in Brand) count` and
  `Part<Brand>` owns the other half; the definitions are
  trusted assertions — a wrong `definition` makes false
  ensures provable and no goal checks it. Adopting this
  for `Tree`/`LockEntry`/frame/`Tx` means hand-auditing
  each definition as part of the trust base, forever,
  across rattle upgrades. Section 12 bounds that fallback
  if it is ever needed, including for the load boundary.
- **Axioms / `proved = False` / `#[unconfined]`:** none
  added. The test helper remains `proved = False` and
  outside the surface; `WalFlusher` removal changes stay
  in the helper.

## 9. Migration phases

Each phase: behaviour and file format preserved unless
listed as a decision; gate is verified build exit 0, no
axioms, run-all green, claim wording updated, and at
least one mutation check (break the new contract's
load-bearing step on purpose, confirm the build refuses,
revert). Prototype gates (section 15) precede the phases
that depend on them. Phases 0–4 are independent of the
algebra decision and valuable alone; phase 5 is the gate
for section 6.2; phases 6–8 build on whichever tier is in
place.

- **Phase 0 — decisions and specs.** Owner decisions:
  brand API or scoped-out alternative (section 7.1),
  exact-flush error semantics, load-boundary resolution,
  sealing. Then `specs/Map.antt`, exact `Prov`
  encode/decode, record/meta round-trips, validated-page
  invariant, `compare_bytes` order contract. No code
  behaviour change; contracts only. Gate: lemmas proved,
  existing build still green.
- **Phase 1 — session tokens / exact flush.** Brand
  genericity through disk/log/pool (or no-brand fallback),
  token mutex placement (ii), `flush_exact`/`flush_clamp`
  split, commit/write-back bound ensures, `dyn WalFlusher`
  removal (test-helper adjustment). Gate: section 6.1
  session statements proved; Tier 2 wording in `07`
  section 6 and `docs/VERIFICATION.md` updated; crash/
  compat suites green; mutation check: sync meeting
  removed or bound weakened by one, build refuses.
  Depends on prototype spot 1 (done, section 15.1) for
  the meeting/encoding shape; the token-mutex placement
  and spill/flush interleavings are not prototyped and
  are this phase's own risk, stated in its gate.
- **Phase 2 — exact provenance in entry (Tier A).**
  Count encoding with value and before-image, exact
  grant/mark/validate ensures, re-creation route (c) with
  its invariant. Observed/before shadows retired where
  ensures supersede them. Gate: `09` steps 1–2 exact at
  provenance level, step 3 wording unchanged; concurrency
  stress green; mutation checks on grant rule and mark
  guard.
- **Phase 3 — lock-table shadow.** Per-stripe shadow,
  shadow↔map agreement invariant. Gate: shadow transition
  ensures proved; memory note. (Table transition in
  exchange form waits for Tier B; this phase does not
  claim it.)
- **Phase 4 — `TxState` bundle and shadow temporal
  contracts.** Pinned map in `TxState`, handle shadow,
  correspondence check, generation invalidation,
  per-method shadow transition ensures, force-abort/drop/
  pending-undo bundle completion. Gate: prototype spot 3
  passed first (section 15.3); successive-read ensures
  chain proved in a worked example in proofs; drop/
  pending-undo/shutdown paths covered by existing tests
  plus bundle-completion ensures; mutation check:
  correspondence check removed, re-read ensures refused.
- **Phase 5 — algebra prototype gate (scratch, no staging
  code).** Prototype spot 2 (section 15.2):
  `specs/Algebra.antt` standalone with counted compose,
  `IsAlgebra`, `MaySplit` lemmas, two shared readers +
  writer exclusion + release-one + update, cell agreement
  under shared latch, session agree advance. Gate is a
  decision point for the owner with measured proof size:
  proceed to Tier B, or stop at Tier A with section 6.1
  wording. No staging change if stopped.
- **Phase 6 — page/tree fragments.** Frame fragments,
  deposit map, split redistribution, `TreeShape`,
  locate/get/put/erase/scan ensures of section 6.2 with
  residency condition (or chosen load resolution); entry
  halves replaced by `AuthKey`, pin issuance exchanges,
  session agree fragments (placement iii). Gate:
  abstract-map theorems proved under stated residency;
  split/evict/load paths under stress + compat; load
  wording explicit; mutation checks per capacity rule.
- **Phase 7 — recovery fold.** Initial element
  construction, redo/undo fragment exchanges, fold
  theorem (complete for rebuild, base-relative otherwise).
  Gate: crash harness green; recovered-map ensures proved
  for both open paths.
- **Phase 8 — sealing and wording.** `pub(crate)` internal
  modules (owner decision, section 7.3), remove scope
  exclusions now closed, final claim wording in README/
  `docs/VERIFICATION.md`/`08`/`09` boundary sections
  updated to the tier actually landed.
- **Phase 8b (optional) — WAL byte content in session
  encoding.** Only if the owner wants commit-record bytes
  in the synced-prefix statement; separate gate on proof
  size.

Ordering note: phases 1 and 2 touch disjoint subsystems
(disk/log/pool vs lock/tx) and can run in parallel once
phase 0 decisions land; phase 4 depends on the bundle
placement decision, not on the algebra; phase 6 is the
long pole and the only one that changes frame/tree types
pervasively. Brand genericity (phase 1) touches every
internal type signature once; doing it after Tier A
phases would repeat that churn, so if the brand is
accepted it lands first even though Tier A does not need
it.

## 10. Proof obligations per module

| Module | New obligations |
|---|---|
| `specs/` | Map algebra lemmas; Prov/session encode-decode inverses with pending bits; counted-multiset `IsAlgebra` + `MaySplit` helpers (phase 5); tree-shape assembly lemmas; residency predicate |
| `page.rt` | Validated image ⇒ abstract page invariant; cell insert/delete/split content transitions; meta round-trip |
| `log_record.rt` | Encode/decode round-trip for legal records; field truncation exactness |
| `disk.rt` | Wrapper invariant count↔shadows with pending bits; every file method meets token, transition ensures; close/truncate re-base; brand name invariants |
| `log_manager.rt` | Snapshot/flush meetings tie log token to watermarks; append spill/direct token transitions; exact bound and clamp ensures; sticky-error paths preserve invariants; token-mutex lock order |
| `buffer_pool.rt` | Frame fragment ownership; fetch/fetch_new ensures; eviction deposit, victim unpinned; write-back exact-flush bound + DB meeting/agree exchange; load boundary per chosen resolution, stated not proved under scope-out |
| `lock_manager.rt` | Tier A exact provenance transitions and re-creation invariant; Tier B pin issuance/return counting, denial no-exchange, upgrade, release-one-of-many; shadow↔map agreement |
| `tree.rt` | Locate range; get/put/erase map ensures under residency; split fragment redistribution + map preservation; scan ascending/in-range/per-entry; root swap shape transition |
| `tx.rt` | Bundle in `TxState`: pin/view transitions per method; shadow transition ensures + correspondence check; commit/rollback bundle completion; drop/pending-undo retention; error paths leave bundle/shadow as stated |
| `db.rt` | Begin fragment split into `TxState`; shutdown force-abort bundle completion for live and dropped handles; generation invalidation; open initial element + recovered map ensures; brand pair wiring |
| `recovery.rt` | Analysis bounds (existing) + fold construction; redo/undo per-record fragment exchange; rebuild vs normal base distinction |
| CLI | Brand definition, pair creation, ghost instantiation in its `Invariants.antt`; otherwise recompiling against `Db<B>`/`Tx<B>` |

## 11. Risks and alternatives

- **Abstract model only (status quo plus trace theorem).**
  Cheapest, already landed: per-step invariant + abstract
  induction + informal correspondence. The redesign's
  value over this is exactly the correspondence and the
  page tie becoming contracts. If the owner judges the
  informal bridge acceptable permanently, phases 1–2 are
  still worth it for the flush bound and exact provenance;
  phase 5+ is where the cost concentrates.
- **Brand API rejected.** Tier A + no-brand session
  fallback + shadow temporal ensures (sections 3.1, 3.2,
  5.2, 6.1). Public API unchanged; table transition, cell
  tie and literal identity scoped out in wording. This is
  the main alternative, not a degraded version of the
  brand design: several mechanisms simply do not exist
  without name equality.
- **Runtime shadow map.** Maintain a real
  `HashMap<String, Option<Vec<u8>>>` mirror of the
  database, check cell reads against it, `Corrupt` on
  divergence (`09` section 7.2). Proves exact observation
  by construction and closes the load boundary, at memory
  cost duplicating the data set and a semantics change.
  Rejected as default; the bounded variant — deposited
  page images compared on load — is the section 3.3
  runtime-comparison option and stays an owner decision.
- **Write-latch reads.** Meet the page ghost on every
  `get`/scan under the leaf write latch. Simpler algebra
  (no agree validity), but reader/reader and reader/writer
  concurrency on a leaf serialises; scan latch coupling
  must be re-audited. Behaviour change, rejected under
  section 1.
- **Global auth mutex.** One `Mutex<AbstractMap>`-style
  authoritative ghost state every operation meets.
  Serialises the proof-relevant state and, because
  meetings need the lock, effectively serialises
  operations or forces a lock-order redesign. Rejected.
- **Per-holder `Half` pairs.** Fixes shared-holder
  counting, fails naming (section 3.1). Rejected; recorded
  here so it is not re-proposed without a naming answer.
- **Assoc-list lock table / BTreeMap.** Replacing
  `HashMap` stripes with a canonical-order structure
  avoids the shadow but changes lookup cost or allocation
  behaviour on a hot path. Shadow keeps behaviour; revisit
  only if shadow maintenance proofs prove harder than
  expected.
- **Proof size and tactic fragility.** Encode/decode
  lemmas, `change` instantiation per call site, pending
  encodings, existential witnesses given explicitly to
  `grind` — all observed in the `09` prototypes and
  sections 13/15.1. Budget for `proofs/` growth comparable
  to the current 4,300 lines again across phases 1–7, with
  the algebra module the largest single piece. Incremental
  `.dev --only` per function is the working loop;
  whole-crate re-proof per edit is minutes, not seconds,
  at current size. Ghost count size: exact provenance
  encodes values up to 4025 bytes into a natural; proof
  terms manipulate these symbolically, never by computing
  the number, but `grind`/`omega` must not be asked to
  normalise them; lemma discipline in section 4 exists for
  this reason.
- **Token/fragment loss paths.** Drop, shutdown
  force-abort, poisoned commit, `BufferFull` abort,
  residual split-placement `ValueTooLarge`: every
  finishing path in `08` section 1.4 must complete or
  retain bundle meetings, now always reachable in
  `TxState` (section 5.2). A path that drops a pin
  fragment while holding the lock makes later exchanges
  unprovable (safe failure, build refuses) rather than
  unsound — the failure mode is proof blockage, not false
  theorems. That asymmetry is the main safety property of
  the token/fragment approach, and it holds only because
  capacity counting makes a lost pin visible to
  `MaySplit`; under set union it would not.
- **Concurrency placement risk.** Token mutex (placement
  ii) adds a lock to spill/flush/write-back paths. It is
  held only for one disk call and the wrapper mutex
  already serializes that call, but lock-order audit
  against `flush_mutex`, append mutex, frame latches and
  stripe mutexes is a phase-1 gate item, with stress
  tests as evidence; deadlock freedom remains a design
  property, not a theorem (section 6.3).

## 12. Fallback if `Owns` is unavoidable

Trigger: phase 5 gate fails (algebra proof too large or
`MaySplit` frame arguments do not close for split/evict),
or the owner requires the load-content boundary closed
without runtime comparison. The fallback is deliberately
minimal and isolated:

- Trusted definitions only where the mechanism gap is:
  frame/page content (`PageContent`-style definition over
  a brand, in the counter pattern) and, if load must
  close, the load step's content assertion. Lock table,
  session, provenance and `TxState` bundle stay on
  tokens/fragments or Tier A; do not migrate proved
  plumbing to `Owns` for uniformity.
- Definitions live in one module (`src/trusted.rt` or
  equivalent), each with a written audit note: what the
  definition asserts, why it is true of the runtime
  object, what false ensures a wrong version would admit,
  and the mutation check that demonstrates the current
  version's teeth where a check is possible.
- `docs/VERIFICATION.md` trust-base section lists every
  user `Owns` definition by name; README claim wording
  says "modulo the audited definitions in …" wherever the
  affected theorem is stated. No silent absorption into
  "formally verified".
- By-hand proofs unfolding the definitions are confined
  to the trusted module's interface; callers use contracts
  only, so a later algebra success can replace the module
  without touching call sites.

## 13. Earlier prototype result (brand token over a mutex table)

Scratch crate on the owner's machine (`/tmp/brand-proto`),
rattle tree `~/work/rattle`, proved build exit 0, run
exit 42, no axioms, no `#[unconfined]`, no user
`unsafe impl Owns` (only `Send`/`Sync` for the brand
phantom, as in the `09` prototypes). 279 lines code,
46 specs, 243 proofs/invariants.

Shape: the riskiest plumbing piece that had not been
shown before — a branded token over a `Mutex` table whose
transition and reread equality are contract-visible.
`Table<Brand>` behind `Mutex` holds 8 slots
(`Vec<u64>`, 0 = absent, `v+1` = present) and one `Half`;
its ghost invariant ties the count to `encode slots`
(base-256 fold), modulo a pending encoding
`encode (set_slot slots pk pv) + BIG` while a put is
between exchange and slot assignment. `Token<Brand>`
holds the other half; its invariant ties the half's name
to the brand trait's ghost name, instantiated from the
caller-supplied pair in `proofs/Invariants.antt`
(`with_names` pattern). `Db::put(&self, &mut Token, k, v)`
requires `bit (count token.old) ≡ 0` and ensures
`nth (view (count token.new)) k ≡ v+1`, other slots
unchanged in the token view, and bit back to 0;
`Db::get` ensures `result ≡ nth (view (count token.new)) k`
with the count unchanged. `run` puts slot 3, rereads it
on a spawned thread through the same token
(`thread::join` with closure requires/ensures over the
token view), rereads again on the main thread, checks an
absent slot, and ensures `result ≡ 42` — temporal
composition across calls and threads, stated as contracts
over the token, which is precisely what `Tx` cannot do
today. Negative variant (get ensures `result ≡ nth … + 1`)
is refused: 3 unproved goals, build failure.

What it shows: brand naming from a caller pair, token
threading through `&Mutex` methods, table transition and
reread equality as ensures, encode/decode inverse lemmas
by induction (`decode_len_encode`, `view_encode`,
bit lemmas) discharging through the default tactic
ruleset, and ghost `change` instantiation per helper
(`meet`/`pend`/`clear`) with the change threaded as a
ghost parameter where it depends on call arguments.

What it does not show, and the friction found:

- **One token only.** A second transaction needs a second
  fragment agreeing with the table; `Half` pairs do not
  split. This is the shared-holder defect that withdrew
  pin tokens (section 3.1); the algebra-fragment route is
  prototype spot 2 (section 15.2), untested here. Note
  also what this prototype did show and the first version
  of this document under-weighted: the token invariant
  ties the half's name to a brand ghost name instantiated
  from a caller-supplied pair. That is not decoration;
  without it the meeting's name-equality precondition is
  unprovable (sections 2, 7).
- **Pending-state encoding is load-bearing.** The first
  invariant (`count ≡ encode slots`) fails at the
  intermediate assignment; a boolean stale flag fails
  because the invariant alone allows a stored stale table
  that the next operation cannot distinguish. The working
  shape encodes pending-ness in the count itself (the
  `+ BIG` bit) and requires bit = 0 at operation entry,
  so the token proves cleanliness at the meeting. Expect
  the same pattern in pin/session encodings (section 4).
- **Helper-method shape matters.** Putting the logic in
  `Table::apply/read(&mut self, &mut Token)` — where
  `self.old.slots` is nameable in `prove!` — closed goals
  that the same code inline under a mutex guard did not,
  because guard-value field paths in proof clauses do not
  connect to the dereferenced table value without extra
  lemmas. Internal APIs should be shaped as `&mut`
  helper methods on the wrapped state, with the mutex
  layer thin.
- Bounded slots (8 × u8) and `Vec` instead of `HashMap`:
  dynamic keys, byte-string values, hash-table shadow and
  striping are untested; encode/decode over byte lists is
  the same induction with a length prefix.

## 14. Open decisions for the owner

1. **Brand API** (section 7.1): accept `Db<B>`/`Tx<B>`
   with caller-supplied pairs and per-instance brand
   types, or scope literal identity/table-transition/cell
   claims out and land Tier A + no-brand fallback with
   public API unchanged. Default recommendation: accept
   only if the section 6.2 wording is wanted; Tier A
   wording is honest without it. Gates phases 1 and 5+.
2. **Exact-flush semantics** (section 3.2): internal
   `flush_exact` errors on target past `next` instead of
   clamping (reachable commit/write-back behaviour
   unchanged), `flush_clamp` retained for clamp callers.
   Default: accept.
3. **Load-boundary resolution** (section 3.3): scope out
   with residency condition (default), runtime image
   comparison (`Corrupt` semantics + deposit memory), or
   trusted `Owns` (section 12).
4. **Pinned-view correspondence check** (section 5.2):
   abort/`Corrupt` on shadow↔state mismatch in a state
   correct operation never reaches, as the price of
   temporal shadow ensures. Default: accept.
5. Phase 5 gate criteria: maximum acceptable algebra
   proof size / schedule before stopping at Tier A
   (section 6.1 boundary as final).
6. Internal sealing `pub(crate)` (section 7.3): breaking
   API decision, independent of proof phases.
7. `WalFlusher` removal: test helper moves to a real log
   manager over scratch disk. Default: removal.
8. Entry re-creation route (section 3.1): (c) re-learn
   from cell under grant (default), (b) provenance shadow
   (memory), (a) never remove entries (memory).
9. Deposit map retention on eviction (section 5.4):
   keep deposits (memory ∝ distinct evicted pages) or
   drop clean deposits and widen the load scope-out.
   Default: keep, with the understanding that keeping
   deposits does not close load (section 3.3).
10. WAL byte content in session encoding (phase 8b):
    only if commit-record bytes in the synced statement
    are wanted.
11. Existential/dyn brand erasure prototype (section 7.1):
    only if hiding `B` from the public API is worth a
    fourth prototype spot with its own gate.

## 15. Prototype plan for the three key spots

Scratch crates on the owner's machine, rattle tree
`~/work/rattle`, `bazelisk` at `/tmp/bazelisk`. Each spot:
proved build exit 0, run exit as stated, no axioms, no
`#[unconfined]`, no user `unsafe impl Owns` (only
`Send`/`Sync` for brand phantoms), plus a negative variant
that the build refuses. A spot that passes only by
weakening its ensures, adding a `requires` the real caller
cannot discharge, or assuming the fact under test is a
fail, and the corresponding claim is scoped out in
section 6 wording instead of implemented.

### 15.1 Spot 1: session token / WAL rule — run

Shape: three brand-named `Half` pairs (WAL session, DB
session, log state), mates in wrapper structs behind
mutexes with pending-bit count encodings
(`enc2(covered, synced)`, DB page-write code,
`enc3(next, written, flushed)`), tokens in a caller-held
`Bundle<B>` whose invariant is the inequality chain
`flushed ≤ synced ≤ covered ≤ next`, `written ≤ covered`,
pending bits zero. Helpers are `&mut` methods on the
wrapped state: meet with identity `change` first (learns
token count = mate count and that the stored state is
clean), set pending fields, pend update, assign fields,
clear update. `LogManager::append` reserves under the
append mutex meeting the log token; `flush_exact(target)`
requires `target ≤ next` over the bundle, copy-writes
`[written, target)` meeting the WAL token, syncs meeting
it again, advances `flushed` meeting the log token, and
ensures `synced ≥ target ∧ flushed ≥ target`;
`flush_clamp(target)` ensures the existential goal form
`synced ≥ goal`, `goal = min(target, next)`.
`Pool::write_back(bundle, page_lsn, page)` requires
`page_lsn ≤ next`, calls `flush_exact(page_lsn)`, then
`write_page` meeting the DB token, and ensures
`synced ≥ page_lsn ∧ db_code = page + 1` at return —
the WAL-rule shape, order by body sequence. `run` appends
a 25-byte commit record and exact-flushes to its end
(`synced ≥ 25` by ensures chain), appends to 55, moves
the bundle to a spawned thread that write-backs page 7 at
`page_lsn = 55` (`synced ≥ 55`, DB code 8, `next = 55`
in the join ensures), clamp-flushes past `next`, checks
watermarks `(55, 55)`, returns 42.

Pass criteria: proved build and run as above; negative
variant (write-back ensures `synced ≥ page_lsn` with the
flush removed, or flush ensures `synced ≥ target + 1`)
refused. Fail criteria: meeting name equality needs
anything beyond the brand invariants; pending-state
encoding cannot exclude a stored pending state at
operation entry; exact-flush bound needs watermark
monotonicity across lock releases rather than the
in-call target check.

Result: scratch crate `/tmp/session-proto` on the owner's
machine, proved build (`/tmp/bazelisk build //:session`)
exit 0, run exit 42, no axioms, no `#[unconfined]`, no
user `unsafe impl Owns` (only `Send`/`Sync` for brand
phantoms). 769 lines code, 55 specs, 244
proofs/invariants. The `.dev` trial passed before the
proved build. Friction found, all consistent with the
design above: pending-ness must be a bit in the count
plus meet-first identity update, or a stored pending
state satisfies the invariant and the next operation
cannot prove cleanliness; ghost `change` instantiation
shape differs per call site (record vs `λ args` record)
depending on the caller's plain parameters; bundle
invariant preservation needs pend-bit and name-preservation
ensures on every helper, or the invariant goal fails at
the first call boundary. Negative variant (`/tmp/session-proto-neg`, flush call
removed from `write_back`, ensures unchanged): refused,
1 unproved goal (`impl-Pool-B-write_back` returns,
`synced ≥ page_lsn` with counterexample
`synced = 0 < page_lsn = 1`). The WAL-rule ensures have
teeth.

What it does not show, by construction: concurrent
callers sharing one session (single-owner bundle — the
placement limit that forces section 3.2 placements
(ii)/(iii) in real code); spill/oversized/condvar-wait
protocol and in-flight write intersection; real file I/O
and the IO claim (wrappers model covered/synced shadows
only, as `disk.rt` does); group commit; sticky-error
paths; `wal_set_len` re-base; byte contents. Phase 1's
gate therefore still carries token-mutex placement and
interleaving risk explicitly.

### 15.2 Spot 2: pin fragments with shared holders (algebra gate)

Shape: counted-multiset compose for a reduced assertion
set — `AuthKey(k, prov, pin_count)`, `Pin(tx, k, v)`,
`PageContent(page, cells)`, `TxView(tx, pinned)` for two
keys and one resident page, plus `AuthSession`/
`AgreeSynced` for the monotone agree rule — with
`IsAlgebra` proved standalone, then exchanges: grant S to
reader 1 and reader 2 on the same key (two pins counted),
writer X denied/no exchange, re-lock by reader 1
(`AlreadyHeld`, no second pin), release reader 1 while
reader 2 remains, writer update attempted with reader 2's
pin outstanding (must be unprovable: `MaySplit` fails
against the counted pin), release reader 2, writer X
grant + update exchange + page exchange, reader 3 grant
observing the new value by validity under a shared latch
model, session agree advance against outstanding agree
fragments. Negative variants: drop the pin-count budget
from compose (update with pin outstanding must become
provable — demonstrating the rule is load-bearing, then
restore), duplicate `AuthKey` by split (must be invalid
under capacity), set-union compose in place of counted
compose (update `MaySplit` must fail, reproducing the
review finding).

Pass criteria: `IsAlgebra` and all exchanges proved;
negatives behave as stated; measured specs/proofs size
reported for the owner's phase-5 decision. Fail criteria:
compose encoding cannot make validity hereditary with
pin budgeting; `MaySplit` helpers need holder facts
beyond compose validity; proof size beyond the owner's
gate. On fail: Tier A final, section 6.1 wording, no
staging algebra code.

### 15.3 Spot 3: force-abort bundle ownership

Shape: `TxState` behind `Arc<Mutex<..>>` in a registry,
bundle (pin fragments or Tier A pinned map) inside
`TxState`, handle with pinned-view shadow + valid flag +
generation shadow, `abort_transaction(&mut TxState)`
completing bundle meetings, shutdown force-abort over the
registry snapshot. Scenarios in one `run`: successive
`get` on one handle composing by shadow ensures (re-read
equals first read); shutdown force-aborts a second,
live, idle handle, whose next `get` answers the closing
error and clears its shadow (ensures stated); writing
handle dropped, pending undo retained in `TxState`,
shutdown retry completes it; read-only handle dropped,
locks/bundle released in `Drop`; commit and rollback
complete the bundle; correspondence check mismatch
variant refused or answered as designed. Negative
variant: bundle moved into the handle (force-abort
ensures must become unprovable for the live-handle
scenario, reproducing the review finding).

Pass criteria: all scenarios proved with bundle
completion ensures on every finishing path, no
authoritative ghost state in the handle, temporal ensures
compose across successful calls and invalidate after
force-abort. Fail criteria: shadow correspondence needs
an invariant across the mutex that cannot be stated and
the runtime check does not discharge it; scan-visitor
bundle access cannot serialize on the state mutex as
today; generation invalidation cannot be stated in
ensures. On fail: temporal claim stays at the `08`
boundary (per-step invariant + abstract trace), bundle
placement still moves to `TxState` for any Tier B work.
