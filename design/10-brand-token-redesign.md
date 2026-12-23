# 10. Brand/token redesign: connecting the abstract map to the code

Status (Tier B phase 7, final wording and evidence):
phases 0-6 have landed in code (master `9f20e4d` for
phase 6) and phase 7 removes the scope exclusions now
closed — internal bypass (sealed `pub(crate)` surface),
lock-table transition (conditional exchange form),
literal commit/write-back/begin-end identity,
relearn-after-removal for learned keys (deposit
retention), and tx-id wrap (AuthMaster allocation,
exhaustion answers `Corrupt`) — while keeping the
first-learn/base-map and physical-durability boundaries
explicit. Exact claims are section 6.2 as amended by the
conditional-fallback paragraph there; residuals are
section 6.3. The review history below is retained as the
design record.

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
  fold of the committed records recovery read, over a base
  whose exact status is stated (section 5.7).

The short answer: no single mechanism covers these. What
survives both reviews is:

1. **One brand per `Db` instance, one caller-supplied
   element.** Every meeting across a mutex
   (`Element::exchange`/`join`) requires proving the two
   ghost names equal. The only way to state that equality
   for objects separated by a mutex is a brand trait whose
   ghost name both sides' invariants cite
   (`#[keyed_by(BrandTrait)]`). A name created inside
   generic code is fresh and no invariant can cite it, so
   the element is created by the caller, passed to
   `open(elem)`, and `element_name` is instantiated from
   it in the caller's `proofs/Invariants.antt`
   (section 7.1). One fixed name for the whole `Db` fits
   this; a name per dynamic key does not, which is why
   dynamic state is fragments split from the one element,
   all sharing its name. The owner has authorized the
   `Db<B>`/`Tx<B>` API change. One brand type serves one
   `Db` instance for the life of the program, reopen and
   failed open included: a failed `open` burns its brand
   type, there is no verified reopen loop, and the number
   of instances a verified program can open is bounded by
   the brand types written in its source (section 7.1,
   findings M8/J6).
2. **Session agree fragments** (placement (iii),
   section 3.2): `AuthSession` in the WAL wrapper,
   `AgreeSession(covered, synced)` per `Tx` handle and
   per-call scratch agree fragments for write-back, spill
   and shutdown, separate write/sync meetings, commit
   ensures over the handle fragment. No `Half` pairs are
   needed for identity. Prototype-proved under concurrency
   (section 13).
3. **Capacity-counted algebra fragments**
   (`std::algebra::Element<A>`, one element name per
   `Db`): combined authoritative fragments per owner —
   stripe fragment (`AuthKey` assertions), pool page
   registry fragment (`LeafContent`/`InternalContent`/
   `OrphanPage` assertions), `TxState` bundle fragment
   (`TxView` + `Pin` assertions), `AuthMaster` fragment
   in `DbInner`, `TreeShape` fragment in `Tree`, session
   auth fragments in the disk wrappers. No authoritative
   bundle in the `Tx` handle. The compose function counts
   capacities (assertion-set union is unsound for the
   update frame arguments, section 3.3) and is landed and
   proved at 632f83f in its pre-review assertion set;
   section 4 lists the exact phase-0 delta this revision
   requires before any plumbing.

Pin tokens as originally designed — one `Half` pair per
granted key lock — remain **withdrawn**: a `Half` pair has
exactly two halves, so it cannot serve two shared holders
of the same key, and a dynamically created pair's name
cannot be cited by the token and entry invariants, so the
meeting's name-equality precondition is unprovable.
Per-holder pairs fix the first and not the second.

Two boundaries survive every variant and must stay in the
claim wording (section 6.3): bytes read from disk have no
content ensures in std's filesystem model, so a loaded page
image is tied to ghost state only per key, by the retained
Tier A validate comparison or by construction (split,
writer application), never wholesale by deposit retention
(section 3.3, finding C2); and physical crash durability is
a property of the storage stack, not of session histories.
The redesign recovers literal *session-history* statements,
not "data survives a crash" as a theorem about hardware.

## 0. Second-review disposition

The review verdict was "not ready for phase 0". Each finding
and its disposition in this revision:

| Finding | Disposition |
|---|---|
| C1. B-link split absence/shape validity contradiction: absence rule used `TreeShape` leaf chain to name the owning leaf, but a split sibling is unposted (separator posted later by re-descent) while the parent no longer holds the upper cells; shape validity also rejected the unposted sibling's `PageContent`; root latch described as guarding shape | Ownership range `[low, high)` moves into the leaf/internal assertions themselves, exact at split activation, so absence is a pairwise `AuthKey`/`LeafContent` rule needing no shape (sections 3.3, 5.3). `TreeShape(root, level, epoch)` carries no leaf chain and no separators and tolerates unposted siblings by construction. Root latch factual fix: it is `RwLock<PageId>`, held only to copy the id or, on swap, across the meta `set_root` write; it guards no ghost state. The shape fragment has its own mutex, exchanged after a swap returns, never under the root latch (from the focused re-review, still under the prepared root's held frame write latch, Critical 2). |
| C2. Residency was a runtime frame flag outside `PageContent`; writer re-entry claimed to re-tie a whole loaded page after updating one key (unprovable for the other keys, and the deposit exchange itself invalid when the stale deposit cell matched neither new value nor relearned before-image); internal pages had no residency story | Residency moves inside the assertions as per-key/per-separator tied sets (`tied_keys`, `tied_seps`, or full-range tied), reset on load, set only by construction or by a writer's own application (section 3.3). Whole-page writer re-tie is withdrawn. The sound re-entry option chosen is per-key tied state **plus retention of the Tier A validate comparison** (observed cell compared against known provenance under the stripe mutex; mismatch aborts, as landed). Runtime whole-image comparison at load is evaluated and rejected as the default (unbounded deposit memory, corrupt-media semantics change, reopen still open); it remains an owner option in section 14. Internal pages get the same treatment via `InternalContent.tied_seps`/`header_tied`; an untied internal page routes by its validated image header, and no ensures quantifies over its deposit separators. |
| C3. Recovery construction assumed one exchange splitting deposits for every recovered key and page: an unstated full open scan, including orphan and internal pages if done by page id, with cost/memory nowhere decided | Recovery construction is two-stage (section 5.7): stage B exchanges `initial_part` to base assertions only (master/session/shape, no key/page enumeration), redo/undo lazily create page assertions for routed pages and tie applied keys; first grant of an untouched key creates `AuthKey(Unknown)` and validate learns it, with the stale-relearn boundary stated exactly. Orphan pages are never fetched, hence never asserted; internal pages assert as `InternalContent`, never in map assembly. A full leaf-chain open scan buying unconditional first-read recovered equality is costed and left as an explicit owner decision (section 14), not assumed. |
| C4. Page creation via `AuthMaster.next_page` increment was not atomic against `MetaAllocator` (meta write under the allocator mutex, counter rollback and id reuse on failure, `fetch_new` failure after allocation, concurrent allocations exchanging out of order); leaf and internal pages shared one assertion; `next_page` invariant unstated | Creation exclusion rests on `AuthMaster.known_pages`, not on a counter increment: an `OrphanPage` assertion is created by exchange only after `allocate_page` returns `Ok` (so a rolled-back, reused id is never known), activation to leaf/internal happens in the joined registry+master exchange that publishes the right link (J1), and failure at any point leaves an excluded orphan (sections 3.3, 5.3, 5.4). Assertions split into `LeafContent`/`InternalContent`/`OrphanPage`, capacity-shared by page id. `page_bound` is a monotone ghost bound (J2): greater than every known page id, never decreased, equality with the allocator's `page_count` not required across the allocation window. |
| M1. `Pin` carried no lock mode; validity could not state shared-forces-committed or exclusive-is-sole | `Pin(tx, key, mode, obs)`; validity rules in section 3.1 (shared known pin forces committed provenance, an exclusive pin excludes every other pin for the key pairwise and forces `pin_count = 1` against the budget). |
| M2. Pin-value transitions unenumerated, duplicate write-set undo/commit marks unhandled | Full transition table in section 3.1, including pending observation, validate learn/compare, mark-before-put, duplicate undo steps in reverse order, and idempotent duplicate `mark_committed_keep`. `TxView.write_set` is a duplicate-preserving list; the ghost invariant ties the last entry for a key to the uncommitted before-image. |
| M3. Finishing paths' end exchanges not enumerated | Table in section 5.2: every finishing path, whether pins return, whether the bundle end exchange with `AuthMaster` runs, and the exactly-once bundle state machine. Pending undo and writing-drop retain the bundle and do not end it. |
| M4. Begin atomicity and tx-id source: `AtomicU64` counter separate from `AuthMaster`, closing race, id consumed on failed registration | The master fragment is the id source. Begin holds the lifecycle mutex across closing check, master exchange (id allocation, `active_set` insertion, `TxView`/`AgreeSession` split) and registration, so a begin either lands in shutdown's snapshot or fails consuming no id (section 5.2). Exhaustion is an explicit master state, not a wrap. |
| M5. Flush agree exchanges not enumerated per path; `wal_set_len` truncation premise false in this codebase | Per-path table in section 3.2 (copy-write+sync, sync-only, already-flushed learn meeting, clamp, exact-target error, sticky error, spill/direct, write-back, shutdown, open). `wal_set_len` is never called in normal operation — the WAL is never truncated, appends resume at `valid_log_end` overwriting the torn tail — so no in-life re-basing exists; the method is sealed `pub(crate)` and restricted to pre-publication, and the stale-agree-across-truncation hazard is removed by that restriction rather than by a meeting discipline. The always-meet rule is retained anyway for the already-flushed path, where it is what lets the caller learn the bound. |
| M6. Lock ordering graph incomplete; scratch agree fragment sharing unspecified | Full graph in section 3.4, including exchange-mutex nesting order (master last), eviction write-back under a split latch, and condvar waits. Scratch agree fragments are per-call: split fresh at `(0, 0)` from a source fragment under a brief mutex, used by one call, dropped. No shared scratch fragment is held across I/O. |
| M7. Sealing export list, inject methods and test mechanism unspecified | Exact export list, inject-method removal from the public surface, and a verification plan with a phase-1 mechanism spike and compile probes in section 7.3. A `pub test_support` re-export is explicitly rejected. |
| M8. Brand lifetime across reopen and `initial_part` requires unstated | One brand type per `Db` instance for the program's life, reopen included; reopening needs a fresh brand type (section 7.1). `open` requires the supplied element's part to be exactly `initial_part` and its name to be `B::element_name`; without that requires the open exchange and ensures are false for an arbitrary element. |
| M9. Section 6.2 mixed invariants with ensures; residency condition quantified over state no caller can name | Section 6 is split into composition-validity invariants, operation ensures over named fragments/shadows, and derived theorems. No ensures or derived statement quantifies over a frame flag; conditions are stated in pin/auth/tied terms at the operation's own linearization point. |
| M10. Stale text and the undefined "history component" | Removed. There is no history assertion; the mark-before-put sequencing plus before-image in `Prov` is the whole intermediate-state story (section 3.3). Superseded placements and shapes are labelled historical evidence in section 13 only. |

### Re-review disposition (K/J findings)

The re-review verdict on the revision above was again
"not ready for phase 0". Each finding and its disposition
in this revision; where a disposition below contradicts
the table above, this table and the sections it cites win:

| Finding | Disposition |
|---|---|
| K1. Split activation tied every cell on both pages (`FullRange` sibling) although the parent image may have been loaded stale: cells read under the write latch are not thereby tied to provenance, and absence was claimed for untied upper keys | Activation partitions the parent's previously tied set by group range, absence ties included, and adds only the triggering key; `FullRange` groups arise only from a `FullRange` parent (sections 3.3, 5.3). Section 6.2 split/absence wording weakened to match. Phase-0 mutation check: an activation helper tying a previously untied cell must be refused (section 4). |
| K2. Exchange join sets understated: learn joined no master, so a hypothetical page assertion for an unknown page id tying the key composed with `Unknown` and conflicted with the learned value; commit/undo/poisoned/duplicate marks joined neither registry nor master, so a hypothetical tied cell holding the other image conflicted with the committed mark; writer tie joined neither bundle nor stripe | Learn joins bundle+stripe+registry+master; commit, undo, poisoned-commit and duplicate marks join the same set; writer tie at tree application joins bundle+stripe+registry under the leaf write latch (sections 3.1, 3.3, 3.4). The false parenthetical in the old learn row is deleted and replaced by the registry-completeness plus master-tie argument. Phase 4 learn/marks join master; the registry join is added in phase 5 when page assertions exist (section 9). |
| K3. `AuthKey` carried no mode class, so its self-consistency could not state deposit (`pin_count = 0`, never uncommitted), shared (never uncommitted) or exclusive (`pin_count = 1`) states, and pin validity could not be stated by class | `AuthKey(key, prov, mode_class, pin_count)` with `mode_class ::= None \| Shared \| Exclusive`, self-consistency and pin-by-class validity in sections 3.1/3.3, class transitions in the section 3.1 table, section 4 delta and a phase-0 mutation check. |
| J1. Split activation and root publication join sets / lock order | Activation joins registry+master; root publication and the reservoir shape adjustment join registry+shape+master in that lock order (sections 3.4, 5.3, 5.7). |
| J2. Load assumed the known assertion's variant matched the loaded image; `page_bound` monotonicity; recovery tie join | Load exchange transitions any variant (leaf/internal/orphan) to the loaded variant with tied state empty (sections 3.3, 5.4); `page_bound` is a monotone ghost bound, never decreased and not an allocator mirror (section 3.3); recovery redo/undo application ties join registry+master (section 5.7). |
| J3. Base exchange and reservoir were phase-6 scope although phase 1 parks fragments at wiring; fragment-absent owner states; phase-2 handle agree source | Base exchange, reservoir reclaim/tied-reset and fragment-absent owner invariants move to phase 1 scope and gate; phase 6 keeps the fold theorem on real code. Phase 2 handle agree fragments split from the log manager's agree source at `(0, 0)` (sections 3.4, 9). |
| J4. End helper required `TxView(tx, [], [])`, but a writing commit leaves its write-set entries in the view | End helper takes `TxView(tx, [], ws)` for arbitrary duplicate-preserving `ws`; pinned emptiness, not write-set emptiness, excludes outstanding pins (sections 4, 5.2). |
| J5. Section 6.2 wording: poisoned-commit exclusion, `written_pages`, leaf/leaf agreement | Poisoned-commit marks are excluded from the observation/durability claims; `written_pages` is historical (ever written this session), not current disk content; leaf/leaf tied agreement is stated for `range_known` leaves including `FullRange` absence versus tied presence, with actual duplicate-tied exclusion carried by the registry invariant and the master joins (sections 3.3, 5.4, 6.2). |
| J6. Brand lifetime across failed open and reopen loops | A failed `open` burns the brand type; no verified reopen loop exists; instances are bounded by brand types in source (sections 7.1, 14). |
| Minors | Write-guard snapshot refresh after each registry exchange (section 5.4); agree-source lock edges (section 3.4); separator in-range precondition for the posting tie (sections 4, 5.3); sealing audit as a phase-1 gate (sections 7.3, 9); segment-key deposit costing note (sections 5.7, 14). |

### Focused re-review disposition

The focused re-review verdict on the K/J revision was again
"not ready for phase 0". Each finding and its disposition in
this revision; where a disposition below contradicts either
table above (in particular J1's activation join and J3's
phase-1 tied-reset), this table and the sections it cites win:

| Finding | Disposition |
|---|---|
| Critical 1. Leaf split activation joined only registry+master, although activation newly ties the triggering key: a hypothetical `AuthKey`/`Pin` for that key in `others` (the key is in `auth_keys`, so the master tie does not exclude it) composes with the old whole and conflicts with the newly tied cell, so the activation exchange is not `MaySplit` as joined | A transactional **leaf** split activation joins bundle+stripe+registry+master, in the lock order `TxState` → leaf write latch → stripe → registry → master, so the writer's exclusive pin and already-marked uncommitted provenance decide the new tie (sections 3.3, 3.4, 4, 5.3). **Recovery** leaf activation joins registry+master only, under the explicit helper precondition `auth_keys = ∅` (no bundle or stripe exists and the master tie then excludes every hypothetical `AuthKey`/`Pin`). **Internal** split activation is unchanged: it ties only a separator, no provenance assertion interacts with a separator tie, and registry+master remains its join. Phase-0/5 mutation check with an explicit `others` witness: the leaf activation helper stated against registry+master only must be unprovable (sections 4, 9). |
| Critical 2. Root publication was not serialized: the shape exchange ran after the root-latch swap returned and after the prepared root's write latch was dropped, so a second root installation (splitting the new root) could swap and publish before the first publication exchange, leaving `TreeShape` naming a stale root at a regressed epoch | The latch form is chosen over an idempotent publication helper. The prepared root's **frame write latch is held from construction through the durable flush, the swap, and the registry+shape+master publication exchange**, and released only after publication (or after a swap/flush failure decides the page is an orphan). A descent that copies the new root id then blocks on that latch, so no split of the new root — hence no second swap or publication — can interleave; a contender prepared above the old root fails the swap's expected-root check. The flush under the held latch uses a write-back variant that does not re-latch the frame. Every new lock edge is audited in section 3.4 (sections 3.4, 5.3, 5.4). The shape exchange still never runs under the root latch itself. |
| Major 1. Tie helpers assumed no other leaf tied the key and activation assumed range disjointness against the rest of the registry; neither is compose validity against a `range_known`-clear stale leaf, so the registry disjointness invariant was assumed where it had to be maintained | Tie helpers **normalize the registry in the same exchange**: tying key `k` in a leaf removes `k` from every other leaf's tied set (`Keys(S)` → `Keys(S \ {k})`; a `FullRange` leaf whose range contains `k` downgrades to `Keys((deposit ∩ old_range) \ {k})`, retaining in-range presence ties and dropping absence ties). Activation likewise normalizes instead of assuming a disjointness precondition: any non-group assertion whose `range_known` range overlaps a group range (leaf, or internal at the same level) has `range_known` cleared and `header_tied` cleared, with `FullRange` downgraded to `Keys(deposit ∩ old_range)`, and group tied keys are removed from non-group leaves as above. No registry-shadow disjointness precondition is needed or stated (sections 3.3, 4, 5.3, 5.4). |
| Major 2. Interim phases contradicted themselves: create-root, recovery-lazy and orphan page assertions were described at wiring/recovery although the registry fragment only enters in phase 5, and reservoir tied-reset was gated in phase 1 before any page assertion exists | Interim invariant for **phases 1–4: `known_pages = ∅` and the registry fragment contains no page assertions at all.** Create/rebuild-root assertions, recovery-lazy creation and orphan creation are all **phase-5** mechanisms; in phases 1–4 allocation, routing and recovery run exactly as today with no page assertion created. Reservoir tied-reset is correspondingly a phase-5 mechanism with its retest in the phase-5 gate; the phase-1 reservoir gate tests the empty-registry reservoir and shape adjustment only (sections 3.3, 3.4, 5.3, 5.4, 5.7, 9). |
| Minors | Claim-time tied reset releases the pool state mutex before taking registry → master, with the loading claim held across the release (sections 3.4, 5.4). The K1 mutation witness puts the untied key in `auth_keys`, without which the master tie excludes the witness `AuthKey` and the mutation proves nothing (section 4). Reservoir adjustment between open attempts resets `AuthKey` deposits and `auth_keys` together with tied state, so the final attempt starts with `auth_keys = ∅` and no deposit learned against a replaced DB file (section 5.7). `page_bound` is seeded and raised to at least `root + 1`, so shape validity `root < page_bound` holds at the base exchange even if the effective page count does not cover the root id (sections 3.3, 4, 5.7). |

### Further re-review disposition (Major A/B)

The further re-review verdict was again "not ready for
phase 0". Each finding and its disposition in this
revision; where a disposition below contradicts a table
above, this table and the sections it cites win:

| Finding | Disposition |
|---|---|
| Major A. Root publication activated the new root `FullRange` at level + 1 with no range normalization, so a stale non-group internal assertion at the new root level with `range_known` set overlapped the new root's whole range and broke same-level range disjointness in the publication exchange's own output | Root publication range-normalizes in the same registry+shape+master exchange, exactly as activation does: every non-group internal assertion at the new root level whose `range_known` range overlaps the new root range (the whole range, so every such assertion) has `range_known` and `header_tied` cleared, with `FullRange` downgraded to `Keys(deposit separators ∩ old_range)`, retaining in-range presence ties and dropping absence ties. Leaves and internal assertions at other levels are untouched. Sections 3.3, 4, 5.3, 6.2; phase-5 gate in section 9. |
| Major B. Writer/recovery tie normalized only the rest of the registry, not its own target: tying `k` in a leaf whose `range_known` range excludes `k` broke tied-in-range validity, and a copied header disagreeing with the assertion left a known range the image no longer matched | The writer tie and the recovery application tie normalize their own target in the same exchange: if `range_known` is set and either `k` lies outside the known `[low, high)` or the copied image header (`high`/`right`) disagrees with the assertion's header fields, `range_known` is cleared (a `FullRange` target downgrading to `Keys((deposit ∩ old_range) ∪ {k})`, since `FullRange` requires `range_known`); otherwise a known range is retained. Sections 3.3, 4, 5.7, 6.2. |
| Minors | Activation tie+range normalization composition is stated as one function: a non-group `FullRange` assertion hit by both normalizations ends at `Keys((deposit ∩ old_range) \ group_tied_keys)`, never resurrecting a group tied key (sections 3.3, 4, 5.3). Separator posting joins registry+master, stated at the tie, the helper and the call site (sections 3.3, 3.4, 4, 5.3, 5.7). The bundle+stripe plumbing into `split_leaf`/`split_leaf_chain` is given a signature shape (section 5.3). Activation range normalization is same-kind and, for internal groups, same-level only (sections 3.3, 4, 5.3). `tied_seps` absence semantics are defined (section 3.3). Flush-under-guard clears the guard's `dirty_requested` on success (sections 5.3, 5.4). The claim point is named exactly: victim `evicting` flag, page-table claim and pin under pool state, not the later `loading` flag (sections 3.4, 5.4). Normalization runtime cost is bounded by registry reverse indexes, not a whole-registry scan (section 5.4). |

### Latest re-review disposition (downgrade intersection, separator header)

The latest re-review verdict was again "not ready for
phase 0". Each finding and its disposition in this
revision; where a disposition below contradicts a table
above, this table and the sections it cites win. In
every downgrade formula, `deposit` is the assertion's
pre-exchange deposit cell/separator key set and
`old_range` is its pre-exchange known `[low, high)`
range, captured before `range_known` is cleared.

| Finding | Disposition |
|---|---|
| Major 1. Every `FullRange` downgrade materialized `Keys` from all deposit keys, but a deposit may hold stale keys outside the assertion's known range: `FullRange` tied only in-range presence/absence, so the downgrade newly tied out-of-range deposit cells/separators that were never tied, against provenance and duplicate-tie exclusion | Every downgrade formula intersects the deposit keys with the old known range: tie normalization of another leaf `Keys((deposit ∩ old_range) \ {k})`; activation range normalization `Keys(deposit ∩ old_range)`, composing with tie normalization to `Keys((deposit ∩ old_range) \ group_tied_keys)`; root publication `Keys(deposit separators ∩ old_range)`; writer/recovery own-target `Keys((deposit ∩ old_range) ∪ {k})`. Only in-range presence ties are retained, absence ties are dropped, and no out-of-range deposit key is newly tied. Propagated through sections 3.3, 4, 5.3, 5.7, 6.2 and 9, with phase-0/5 mutation checks (a downgrade omitting the intersection must fail against an out-of-range deposit key). |
| Major 2. Separator posting was stated to tie the copied header as well as the separator, with no own-target normalization for a copied header disagreeing with the assertion (the Major-B problem on internal pages) and no statement of what happens to `header_tied`/`range_known` | Chosen form: separator posting does **not** copy or update the header and does **not** set `header_tied`. It only adds the separator tie: the deposit entry for the posted key becomes the posted child and `tied_seps = Keys(S)` becomes `Keys(S ∪ {key})` (`FullRange` stays `FullRange` under the in-range precondition); header fields, `header_tied` and `range_known` are unchanged, a previously false `header_tied` staying false. Sections 3.3, 4, 5.3, 5.7, 6.2, 9; phase-0/5 mutation check: a helper mutated to copy the header or set `header_tied` must fail the header-unchanged ensures. |
| Minors | The `Keys(S)` → `Keys(S ∪ {k})` transition is stated explicitly for the writer/recovery tie target and for separator posting (sections 3.3, 4, 5.7, 6.2). The section-5.4 normalization bound carries the per-assertion and per-downgraded-key index-update log factors, and the reservoir adjustment's reverse-index clear/rebuild cost is stated as an open-path exception to that bound (sections 5.4, 5.7, 9). |

Recommendation: re-review this revision, then phase 0
(specs delta, section 4) with its mutation checks. A failed
gate at any phase stops at the corresponding scoped-out
boundary with claim wording updated, not at a weakened
contract.

## 1. Constraints

- **Behaviour and file format unchanged**, except where a
  phase explicitly lists a decision for the owner
  (section 14). Page format, WAL record format, meta page,
  error taxonomy, No-Wait SS2PL, scan phantom semantics,
  latch protocol and lock ordering are inputs, not
  variables. Ghost fragments are zero-size; runtime shadows
  already accepted as precedent (`durable_end`, the `09`
  observed shadows, Tier A exact-provenance fields) may
  grow only where listed: master runtime sets
  (`auth_keys`, `known_pages`), per-stripe deposit keys,
  page-registry tied sets and the registry reverse indexes
  that bound normalization cost (section 5.4). The candidate behaviour changes
  are enumerated, not smuggled: brand API at open and the
  one-brand-per-instance lifetime (section 7.1), internal
  sealing including removal of the public inject methods
  (section 7.3), exact-flush error on a target past
  `next_lsn` in states the current code clamps (landed in
  Tier A), validate-compare abort on provenance mismatch
  (landed in Tier A), a failed `begin` no longer consuming
  a tx id (section 5.2), deposit/registry memory growth
  (sections 5.1, 5.4), and — phase 5, waiting only, no
  semantics or format change — the prepared root's frame
  write latch held from construction through flush, swap
  and shape publication (Critical 2, sections 3.4, 5.3),
  so descents to a just-swapped root and flush-all of the
  prepared page wait for publication. Each needs the owner's go-ahead
  before its phase starts; several are already landed or
  already authorized, as section 14 records.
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
  a proof trick. Tx-id wrap is closed by construction in
  section 5.2 (exhaustion answers `Corrupt`, never wraps).
- **Each phase lands proved**: verified build exit 0, no
  axioms, `tests/run-all.sh` green including C++
  bidirectional compatibility, README/`docs/VERIFICATION.md`
  claim wording updated in the same round. No phase may
  weaken an existing ensures to make room; the new
  contracts are strengthenings or new statements over new
  ghost state.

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
  behind buffer-pool frame `RwLock`s and the disk files.
  The root latch is `RwLock<PageId>`, held only to copy the
  id out or, in `swap_root_page_id`, across the meta
  `set_root` write; it never guards page bytes and cannot
  guard ghost state either, because separator posting does
  not take it — posting re-descends to the parent and takes
  that node's write latch, and only root installation
  touches the root latch, at the swap. There is no
  contract-visible value an abstract-map ensures could
  quantify over; the `TODO(proof)` items in `tree.rt` are
  inexpressible, not merely unwritten.
- `Tx` state behind `Arc<Mutex<TxState>>`: `Tx::get`
  ensures can name the key, the result and shadow fields,
  never the read set, the locks held or what a previous
  `get` returned. Temporal composition is therefore not a
  contract, however good the per-step invariant is. Every
  `Tx` method and shutdown force-abort serialize on the
  `TxState` mutex, and a live handle can be idle in another
  thread while shutdown force-aborts it; any authoritative
  per-tx ghost state must therefore live in `TxState`, not
  in the handle (section 5.2).
- Disk wrappers behind `Mutex<DiskDbFile>` /
  `Mutex<DiskWalFile>`, `LogState` behind
  `Mutex<LogState>`: session identity, watermark-to-session
  tie and flush clamp are lost across lock releases
  (`07` section 6). The lock discipline matters for any
  token placement: the append mutex is never held across
  file I/O, spill/direct writes and flush write+sync run
  outside it, flushers serialize on `flush_mutex`, appends
  never take `flush_mutex`, and the disk wrapper mutex is
  held across each individual write/sync. Write-back holds
  a frame read latch, not the pool state mutex, across WAL
  flush and page write.
- `dyn WalFlusher`: `NoopWalFlusher` returns `Ok` without
  flushing, so a trait ensures "Ok ⇒ synced covering lsn"
  is false, and a ghost member on `dyn` has no generated
  proof. The write-back WAL rule cannot be stated at the
  trait boundary at all. It is removed in phase 2.
- `HashMap`'s contract model is its entry list, in no
  canonical order. Encoding a table into a ghost count
  therefore needs either an order-insensitive encoding or
  a maintained shadow whose lookup agrees with the map.
  The algebra part is a list of assertions, which is
  already order-insensitive under the canonical Model
  sort; runtime shadows are needed only where an exchange
  must construct the new assertion from runtime state
  (master sets, tied sets).
- Read latches: exchanging a ghost fragment inside a frame
  needs `&mut` on it, i.e. the leaf write latch, for
  `get`/scan. That changes concurrency behaviour. Any
  design that needs to *meet* the page ghost on every read
  is disqualified by section 1; the read side is discharged
  by agreement validity plus the validate comparison, not
  by meeting the page fragment (section 3.3). The one
  exception is validate-learn, which joins the page
  registry and master fragments — mutex exchanges, not a
  latch upgrade (section 3.1).
- Dynamic keys and naming: a `Half` pair's name is fresh at
  `Half::pair()`; a brand trait's ghost names are
  instantiated in `proofs/Invariants.antt` from
  caller-supplied element, fixed in count at construction.
  No proof term written beforehand denotes "the name for
  key `k`" for arbitrary `k`, and
  `Half::update`/`Element::exchange` require proving the
  two names equal. One brand-named element for the whole
  `Db`, split dynamically with every fragment inheriting
  the element name, is the only route found; it makes the
  brand API of section 7 a prerequisite, not an ergonomic
  option.
- Shared holders: a `Half` pair is two halves. One mate in
  the lock entry leaves exactly one token for however many
  shared holders the key has, and `Half` does not split.
  Any per-holder token design must give each holder its
  own counted fragment and handle re-lock, S→X upgrade,
  and release of one shared holder while others remain
  (section 3.1).
- `MaySplit` quantifies over all `others` models:
  `Element::split`/`exchange` require that every `others`
  validly composing with the old whole still composes
  validly with the new whole. Facts about actual holders
  do not restrict that quantification; only the compose
  function's validity does. An update argument of the form
  "no other pin can exist because the writer holds X" is
  therefore not a `MaySplit` proof unless compose validity
  itself excludes a pin fragment in `others` — which is
  what capacity counting is for (section 3.3). The same
  point kills two earlier drafts: creating a page fragment
  for an existing page id by split (a hypothetical
  duplicate in `others` composes with the old whole), and
  learning provenance by exchange that does not include
  the page registry fragment and the master fragment (a
  hypothetical tied cell with a different value, on a
  hypothetical page assertion for an unknown page id,
  composes with `Unknown` and conflicts with the learned
  value; registry alone does not exclude that page
  assertion, master alone does not decide the actual tied
  cell). Both are fixed by creation exclusion through
  `AuthMaster` and by joining registry+master at learn
  time, respectively (K2).

## 3. Mechanisms

### 3.1 Pin fragments: mode, observation, transitions

Tier A (landed) keeps exact provenance in the lock entry
with validate compare/learn. Tier B replaces the entry
halves with counted algebra fragments; the Tier A exact
ensures are restated over the fragments, not weakened, and
the validate comparison is retained as a runtime check
(section 3.3 explains why it is load-bearing).

Per key:

- `AuthKey(key, prov, mode_class, pin_count)` assertion in
  the stripe fragment, capacity 1 per key (K3).
  `mode_class` is `None | Shared | Exclusive`: the class of
  the holders the entry currently admits, carried in the
  assertion so that deposit, shared and exclusive states
  are self-consistency facts about `AuthKey` alone, not
  facts that vanish when a pin is dropped from a
  sub-multiset. `prov` is
  `Unknown | Committed(Option<Value>) |
  Uncommitted(tx, new, before)`. `Unknown` exists because
  recovery does not scan the tree by default (section 5.7):
  a key that existed before open and has not been locked
  since has no deposit, and its first grant cannot assert
  `Committed(None)` — the cell may hold a value. `Unknown`
  is learned exactly once, by validate, and never returns.
- `Pin(tx, key, mode, obs)` assertion in the holder's
  `TxState` bundle fragment, capacity 1 per `(tx, key)`,
  total pins for `key` at most `AuthKey.pin_count` when
  both compose. `mode` is `Shared | Exclusive` (M1).
  `obs` is `Pending | Known(Option<Value>)`: `Pending`
  from grant until the first pinning validation of that
  key by that transaction; `Known(v)` thereafter, updated
  by the transitions below. `TxView(tx, pinned, write_set)`
  mirrors the pins: `pinned` is a duplicate-free assoc
  list `key → (mode, obs)`, `write_set` is the
  duplicate-preserving list of `(key, before)` in write
  order, mirroring the runtime write set exactly.

Validity rules involving pins (section 3.3 gives the full
set; heredity over sub-multisets constrains every rule to
be pairwise or budget-shaped):

- `AuthKey` self-consistency by mode class (K3):
  `None` requires `pin_count = 0` and prov committed or
  `Unknown`, never `Uncommitted` (a deposit has no writer);
  `Shared` requires `pin_count ≥ 1` and prov committed or
  `Unknown`, never `Uncommitted`; `Exclusive` requires
  `pin_count = 1`, prov unrestricted. A pin composes with
  `AuthKey` for its key only in the matching class: a
  shared pin requires class `Shared`, an exclusive pin
  class `Exclusive`, and no pin composes with class
  `None`. Class transitions are grant (`None → Shared` /
  `None → Exclusive`, `Shared` unchanged on an additional
  shared grant), upgrade (`Shared → Exclusive`), and
  release (`Shared → Shared` while holders remain,
  `Shared → None` / `Exclusive → None` at empty); validate,
  learn, mark, commit-mark and undo-mark leave the class
  unchanged, so an uncommitted provenance always sits in
  class `Exclusive` and a poisoned-commit or undo mark
  returns prov to committed while the class is still
  `Exclusive` until release.

- A `Known` shared pin agrees with provenance:
  `AuthKey(k, Committed(v))` and pin obs `Known(v)`.
  A shared pin composing with `Uncommitted` provenance is
  invalid, known or pending: a writer's uncommitted state
  excludes every other holder, and the writer's own pin is
  exclusive. A shared pin composing with `Unknown` must be
  `Pending` (nothing has been learned yet; the first
  validate by any holder learns it and updates that
  holder's pin in the same exchange — other holders' pins
  stay `Pending` against now-known provenance until their
  own validate, which is why the next rule exists).
- A `Pending` pin of either mode composing with
  `Committed(v)` is valid (granted, not yet validated).
  Its validate exchange compares the observed cell against
  `v` and moves obs to `Known(v)`, or aborts on mismatch.
- An exclusive pin excludes every other pin for the key
  pairwise (pin/pin rule), and against the budget and
  class: `AuthKey(k, _, mode_class, pin_count)` composing
  with an exclusive pin requires `mode_class = Exclusive`
  and `pin_count = 1`; composing with a shared pin
  requires `mode_class = Shared`. Together these are what
  exclude a hypothetical second pin in `others` at every
  writer exchange; holder-list facts alone would not.
- An exclusive `Known` pin composing with
  `Committed(v)` has obs `Known(v)` (before-image
  validation, undo steps, post-commit-mark release window);
  composing with `Uncommitted(tx, new, before)` it is the
  writer's own pin (`holder = tx`) with obs `Known(new)`;
  composing with `Unknown` it is `Pending`.
- `Pin` implies the matching `TxView` pinned entry with
  the same mode and obs, when both compose. The converse
  (pinned entry implies a pin in the same fragment) is not
  validity — a sub-multiset may drop the pin — it is the
  `TxState` bundle invariant, maintained at every exchange
  site, and no `MaySplit` argument may assume it of
  `others`.
- `Uncommitted(tx, new, before)` composing with
  `TxView(tx, pinned, write_set)` requires pinned entry
  `(Exclusive, Known(new))` for the key and the *last*
  `write_set` entry for the key to carry `before`
  (duplicate writes chain before-images; section 3.1
  table). Composing with another transaction's `TxView`
  is unrestricted by this rule; exclusion runs on pins.

Grant is an exchange under the stripe mutex between the
stripe fragment and the requester's bundle fragment:
`pin_count` increments and a `Pin` appears in the bundle.
First grant of a never-locked key additionally exchanges
with `AuthMaster` (adding the key to `auth_keys`, creating
`AuthKey(k, Unknown, None, 0)` then granting against it in the
same joined exchange, class `None → Shared` or
`None → Exclusive` by the grant mode); a hypothetical
`AuthKey(k)` in
`others` was invalid against the old master
(`k ∉ auth_keys`), which is the creation exclusion
`MaySplit` needs. Grant against a deposit (entry removed
earlier, assertion retained in the stripe fragment)
withdraws nothing — the assertion never left the stripe
fragment; only the runtime holder entry is recreated.
Denial performs no exchange; the denial ensures (named
conflicting holder, bundle unchanged) plus the fact that
no fragment changed is the table-unchanged statement in
the only form contracts can state.

Pin transitions, exhaustively (M2). "Exchange" names the
fragments joined; all are under the `TxState` mutex the
caller already holds, plus the stripe mutex, plus the
registry/master mutex where stated, in the order of
section 3.4.

| Event | Pin / AuthKey / TxView transition |
|---|---|
| Grant S, prov known committed `v` | Pin `(Shared, Pending)` issued, `pin_count` +1, class `None → Shared` on first holder, `Shared` unchanged otherwise. Obs stays pending until validate even though prov is known: grant precedes the cell read for point operations, and the pin must not assert an observation not yet made. Scan grants under the leaf read latch and validates immediately, so its pin is `Known` before the visitor returns. |
| Grant S or X, prov `Unknown` (first grant, or deposit never learned) | Pin `(mode, Pending)` issued, class set by mode as above. No value is asserted anywhere. |
| Grant X, prov committed `v` | Pin `(Exclusive, Pending)`, `pin_count` becomes 1, class `None → Exclusive`. |
| Re-lock S holding S | `AlreadyHeld`, no exchange, obs unchanged. |
| Re-lock S holding X | `AlreadyHeld`, no exchange, mode stays `Exclusive` (never downgrade). |
| Re-lock X holding X | `AlreadyHeld`, no exchange. |
| Upgrade S→X, sole holder | Exchange stripe+bundle: mode `Shared → Exclusive`, class `Shared → Exclusive`, `pin_count` unchanged (1), obs unchanged (`Pending` or `Known(before)`). Prov unchanged. |
| Upgrade S→X, other shared holders | Denied by the grant rule before any exchange; caller aborts. |
| Validate, prov `Unknown`, observed `o` | Learn exchange joining bundle + stripe + **page registry + master** fragments (K2): prov `Unknown → Committed(o)`, pin obs `Pending → Known(o)`. Registry and master are both joined because a
hypothetical tied cell for the key with a different value
composes validly with `Unknown` and would conflict with
`Committed(o)`: the registry fragment brings every actual
page assertion into the exchanging whole (registry
completeness, section 5.4: exactly one page assertion per
`known_pages` id), and the master fragment excludes a
hypothetical page assertion in `others` — its page id
would have to lie in `known_pages` by the master tie and
then duplicate an actual assertion by capacity — as it
excludes a hypothetical `AuthKey`/`Pin`/`TxView` for a key
outside `auth_keys` or a transaction outside `active_set`.
The runtime observed value is the actual tied cell when
the key is tied, so the new whole is valid; pins in
`others` are pending against the new committed value or
invalid against the old `Unknown` whole if known, by the
validity rules above. Learn is sound for the observation claim because any uncommitted writer would hold the entry X and retain a known `Uncommitted` provenance; `Unknown` therefore means no writer since open or since creation, and the observed cell is committed-or-stale. The stale case is the stated boundary of section 5.7, not hidden. |
| Validate, prov `Committed(v)`, observed `o = v` | Compare passes (Tier A check retained). Exchange bundle+stripe: pin obs `Pending → Known(v)` (or already `Known(v)`, no-op exchange). This is the per-key re-entry after load: the observed cell is proved equal to provenance by the runtime comparison at this linearization point, whatever the page's tied state. |
| Validate, prov `Committed(v)`, observed `o ≠ v` | Compare fails: no exchange, caller aborts the transaction (existing Tier A behaviour). The pin returns through the abort path; prov stays `Committed(v)`. A stale or corrupt cell is never learned over a known provenance. |
| Validate own write, prov `Uncommitted(tx, new, before)`, observed `new` | Read-your-writes validation after tree put: pin already `Known(new)` from the mark exchange; compare passes; no transition. |
| Before-image validate in put/delete, prov committed or own-uncommitted | Obs becomes `Known(before)` where `before` is the committed value or the own previous `new` (duplicate write). This is the value the write-set entry records and the temporal ensures frame against. |
| Put/delete apply: WAL append, write-set push, then mark | Mark exchange bundle+stripe+registry+master (K2, the same join as learn and the other marks: on a duplicate write a hypothetical tied cell holding `prev_before` composes with `Uncommitted(tx, prev_new, prev_before)` and would conflict with `Uncommitted(tx, new, prev_new)`, so the transition is decided against the actual registry assertions with hypothetical page assertions excluded by master; the first mark from committed joins uniformly rather than taking a second, narrower path), sequenced **after the WAL append and before the tree put/erase**: prov `Committed(before) → Uncommitted(tx, new, before)` (or own `Uncommitted(tx, prev_new, prev_before) → Uncommitted(tx, new, prev_new)` for a duplicate write), pin obs `Known(before) → Known(new)`, `TxView.write_set` gains `(key, before)` at the end. Mark-before-put is required by validity: put-then-mark would compose a tied cell `new` against `Committed(before)`, and insert-then-mark a tied cell against `Committed(None)`, both invalid intermediates. The runtime provenance fields in the entry move with the ghost exchange; there is no ghost-ahead-of-runtime state. Crash visibility is unchanged: the WAL Update record is already appended, recovery undoes a loser either way, and no reader can validate meanwhile (writer holds X). The subsequent tree application ties the key by the writer-tie exchange bundle+stripe+registry under the leaf write latch (section 3.3); class stays `Exclusive` throughout. |
| Tree put/erase failure after mark (incl. residual split-placement `ValueTooLarge`) | Prov stays `Uncommitted(tx, new, before)`, cell is `before` (put atomicity) or a split may have redistributed cells value-preservingly; caller aborts; undo restores `before` and marks committed. No transition at the failure site. |
| Put value-too-large against per-operation limit (after before-validate, before WAL) | No mark, no write-set entry; pin `(Exclusive, Known(before))` retained; transaction stays active. |
| Commit mark, per write-set entry | `mark_committed_keep` exchange bundle+stripe+registry+master (K2: a hypothetical tied cell holding `before` composes with `Uncommitted` and would conflict with `Committed(new)`): prov `Uncommitted(tx, new, _) → Committed(new)`, pin obs stays `Known(new)`. **Duplicate entries are idempotent**: the second mark for the same key finds prov already `Committed(new)` and is a no-op exchange with the same ensures. The exchange precondition is therefore `prov ∈ {Uncommitted(tx, new, _), Committed(new)}`, never "must be uncommitted". |
| Abort undo step, per write-set entry in reverse order | Tree put/erase of `before` first (cell becomes `before`; prov still `Uncommitted(tx, new, before)`, tied cell agrees as the before-image), then mark exchange bundle+stripe+registry+master (K2, as commit mark with the images exchanged): prov `→ Committed(before)`, pin obs `Known(new) → Known(before)`, `TxView.write_set` pops that entry. Duplicate keys undo as a chain: entries `(k, b0), (k, b1)` with `b1` the first write's `new`; reverse undo restores `b1` and marks `Committed(b1)` with pin obs `Known(b1)`, then restores `b0` and marks `Committed(b0)`. Between the two steps prov is committed while the transaction still holds X and still has a pending undo entry for the key; validity admits this (exclusive known pin against committed), and the `TxView` rule ties only `Uncommitted` provenance to the last write-set entry, so no rule is violated. |
| Abort undo step failure (pending undo) | No mark for the failed or earlier entries; prov stays `Uncommitted` for not-yet-undone keys, committed for already-undone duplicate steps; pins and write set retained; bundle not ended (section 5.2). Retry resumes from the retained entries; already-undone steps are not repeated because their entries were popped. |
| Release one shared holder | Exchange bundle+stripe: pin removed, `pin_count` −1, class `Shared` while holders remain and `Shared → None` at empty, prov unchanged (committed or unknown), other holders' pins untouched. Budget and class validity are the frame argument. |
| Release exclusive holder at finish | As above; prov must already be committed or unknown (commit mark, undo mark, poisoned-commit mark, or never wrote). Release-to-empty removes the runtime holder entry; the `AuthKey` assertion stays in the stripe fragment as the deposit, class `Exclusive → None`, `pin_count = 0`. It is never dropped while the `Db` lives, so provenance survives entry removal exactly and relearn-after-removal does not exist in Tier B for a learned key. |
| Scan return of an already-pinned key | Mode and obs as held; validate compare as above; an own X pin returns the own `new` value. Scan of a key denied S | No pin issued; scan aborts the transaction through the normal abort path. |

Duplicate marks and the poisoned-commit mark are not
exceptions to the join discipline: a duplicate
`mark_committed_keep` and the mark on a poisoned commit
(append or flush failure, section 5.2) run the same
bundle+stripe+registry+master exchange as a first commit
mark, with the idempotent precondition above; neither is
a bundle+stripe shortcut (K2).

What this buys: the table transition at
grant/denial/re-lock/upgrade/release in exchange form,
exact `ObservedOk` with the real value tied to the cell at
the validate linearization point, and temporal composition
over the `TxState` bundle plus handle shadow (section 5.2).
What it costs: the algebra of section 3.3 and the brand
API of section 7.

Two prototype results fix details. Two shared S holders
with counted pins, release of one while the other remains,
and writer exclusion against the outstanding pin are
proved (section 13); this is the case pin `Half` tokens
could not express. And `TxView`/`Pin` agreement in algebra
validity is one-way and pairwise only, for the heredity
reason above; exclusion arguments run on pin counting,
mode rules and capacity only.

### 3.2 Session fragments: WAL rule, flush clamp, commit sync

Placement (iii) is the Tier B design, prototype-proved
under concurrency (section 13). No `Half` pairs are needed
for identity: the caller supplies one algebra element at
open (section 7.1), every fragment split from it carries
the brand `element_name`, and name equality at meetings is
discharged from that one invariant. `AuthSession(base,
covered, synced)` capacity-1 assertion in the WAL wrapper
fragment, `AuthDbSession(written_pages)` capacity-1 in the
DB wrapper fragment, and duplicable monotone agree
assertions:

```
AgreeSession(covered, synced)  -- per Tx handle; per-call scratch
AgreeDbWritten(page)           -- per write-back call, duplicable
```

`AgreeSession` carries both watermarks in one fragment:
the write meeting and the sync meeting are separate
exchanges with `AuthSession` inside the WAL wrapper mutex —
write advances agree `covered` to the auth value after the
write, sync advances agree `synced` to the auth value
after the sync — and one fragment is what lets commit
ensures state both bounds over the same handle state.
Validity: `agree.covered ≤ auth.covered` and
`agree.synced ≤ auth.synced` when both compose, and
`synced ≤ covered` as agree self-consistency; auth updates
are monotone within a `Db` life (base fixed at open,
section 5.7), so `MaySplit` for advancing
`covered`/`synced` holds against any agree fragments in
`others`. A fresh agree fragment is issued at `(0, 0)`
only (issuing a nonzero agree value by split would not be
`MaySplit`: a hypothetical `AuthSession` with a smaller
`synced` in `others` composes with the old whole and
conflicts with the new agree fragment; nonzero agree
values are learned only by meeting the auth fragment).
`flush_exact(target, &mut AgreeSession)` ensures
`agree.synced ≥ target` on `Ok`; commit ensures are then
over the handle's agree fragment:

```
commit Ok ⇒ agree.synced ≥ durable_end
          ∧ agree.name = B::element_name
```

literal same-session identity in contract form, composable
across calls on that handle, including concurrent
committers (group commit: another committer's flush
advances the auth fragment; this handle's exchange then
learns `synced ≥ target` at its own meeting — the bound is
learned at the meeting, never assumed from a watermark
read across a lock release). Write-back is ordered ensures
over the two sessions in one body: `flush_exact(page_lsn)`
with a per-call scratch agree fragment ensures
`agree.synced ≥ page_lsn` first, then the DB write
exchange adds `page` to `AuthDbSession.written_pages` and
issues `AgreeDbWritten(page)`, ensuring
`page ∈ written_pages` at return with the WAL bound
already established — the WAL rule as an ordered
conjunction, order by body sequence. `written_pages` is a
historical set (list) of page ids ever written in this
session, not current disk content (J5, section 6.2), and
not a mask: page ids are unbounded
over the life of a `Db`, and a fixed-width mask would
silently cap the statement.

**Per-call scratch agree fragments (M5, M6).** No caller
shares a scratch fragment across calls or holds one across
I/O. The log manager and the buffer pool each hold an
agree *source* fragment (`AgreeSession(0, 0)`) behind a
brief mutex; a call that needs a scratch fragment locks
the source mutex, splits a fresh `AgreeSession(0, 0)`
(duplicable, `MaySplit` by monotonicity), unlocks, uses
the fragment for that call's meetings, and drops it.
Shutdown and open/recovery do the same from the log
source. The `Tx` handle agree fragment is the only
long-lived agree fragment, issued at begin (section 5.2;
in phase 2 only, before the master begin exchange
arrives in phase 3, it is split from the log manager's
agree source at `(0, 0)`, J3).

**Per-path flush exchanges (M5).** `flush_up_to` today has
five exits; each gets a stated exchange discipline.
`flush_exact` is `flush_up_to` plus the exact-bound check,
restructured so the check and the agree meeting are inside
the call rather than a watermark read after it:

| Path | Exchange discipline |
|---|---|
| Copy-write + sync (buffered prefix covering goal) | Write meeting in the WAL wrapper mutex after `wal_write_at` succeeds: auth `covered` and agree `covered` advance to the wrapper's covered watermark. Sync meeting after `wal_flush` succeeds: auth `synced` and agree `synced` advance to auth `covered` at that meeting. Then append-mutex watermarks advance as today. |
| Sync-only (prefix already written by spill/direct/earlier flush) | No write meeting. Sync meeting as above. Agree `covered` is also overwritten from auth at the sync meeting, so a stale agree `covered` below the synced value cannot violate self-consistency. |
| Already flushed (`flushed_lsn ≥ target`, or clamp goal already flushed) | No disk I/O, as today — but the call still performs a **learn meeting**: exchange with `AuthSession` in the wrapper mutex, overwriting agree `covered`/`synced` from auth. This is what makes `agree.synced ≥ target` provable for group commit without a redundant sync, and it is never skipped on the basis of the agree fragment's existing value. Mutation check in phase 2: skip the learn meeting when `agree.synced ≥ target` already holds, commit ensures must be refused. |
| Clamp goal (`flush_clamp`, target past `next_lsn`) | Goal is `min(target, next at entry)` as today; write/sync/learn meetings as above against the goal; ensures state `agree.synced ≥ goal` with the goal existential and the disjunction, as in the prototype. The test helper's clamp use stays on this variant. |
| Exact target past `next_lsn` | Error and poison, as landed in Tier A. No sync meeting; agree fragment unchanged; sticky error set under the append mutex. Reachable commit (`commit_end` just appended) and write-back (page LSN is an appended record end) targets are never past `next`, so reachable behaviour is unchanged; a corrupt page LSN past `next` fails the write-back instead of writing the page ahead of the WAL. |
| Sticky error at entry or while waiting | No meeting; agree unchanged; error returned. |
| Write succeeds, sync fails | Write meeting has happened (agree `covered` advanced); no sync meeting; agree `synced` keeps its pre-call value; sticky poison set. Ensures state the error case explicitly; no bound is claimed. |
| Spill claim write / oversized direct write in `append` | Per-call scratch agree fragment split from the log source; write meeting in the wrapper mutex after `wal_write_at`; no sync meeting (appends never sync); scratch dropped. Fitting appends meet nothing and advance `next_lsn` in `LogState` only. |
| Write-back (`write_back_frame`) | Per-call scratch agree from the pool source; `flush_exact(page_lsn, &mut scratch)` meetings as above, frame read latch held, pool state mutex not held; then DB write exchange in the DB wrapper mutex. Scratch dropped at return. Concurrent write-backs each hold their own scratch fragment; they serialize only where they already did (flush mutex, wrapper mutexes). |
| Shutdown checkpoint flush, open/recovery WAL sync | Per-call scratch agree from the log source; meetings as above. Open's prefix sync happens before publication, single-threaded, and sets the auth base (section 5.7). |
| `close_files` | Final exchange of both auth fragments against a per-call scratch agree fragment, then files close. Shutdown ordering (force-abort, write-back, sync, checkpoint, close) is unchanged; meetings are inserted at existing sync points. |

`dyn WalFlusher` is removed: the buffer pool holds
`Arc<LogManager<B>>` directly and calls `flush_exact`;
`NoopWalFlusher` leaves the verified surface and the test
helper constructs a real log manager over a scratch disk
(section 7.3). A generic trait with a vacuous no-op token
is rejected: it would state the WAL rule only for the real
instantiation while keeping a second, meaningless
instantiation in the surface.

**The `wal_set_len` premise was false (M5).** Normal
operation never truncates the WAL: checkpoint appends a
record, recovery resumes appends at `valid_log_end`
overwriting the torn tail in place (`set_wal_end`), and
`wal_set_len` has no runtime caller. Earlier text that
re-based `AuthSession` at checkpoint/recovery truncation,
and worried about stale agree fragments across the
re-base, described a mechanism that does not exist. In
Tier B: `AuthSession.base` is fixed once at open
(`valid_log_end` for existing files, 0 fresh, after the
prefix sync), auth watermarks are monotone for the life of
the `Db`, `wal_set_len` becomes `pub(crate)` and is
restricted to pre-publication setup with no agree
fragments outstanding (or deleted if the relocated tests
do not need it; phase 2 decides by grep, not by keeping it
for symmetry), and `set_wal_end` additionally resets the
disk wrapper's base/covered/synced shadows to
`valid_log_end` before publication, so the wrapper
invariant and the auth assertion agree from the first
meeting. Reopen creates a new element under a new brand
type (section 7.1); no claim crosses `Db::open`.

Contents remain partial: occupancy and synced bounds do
not prove bytes. With the record encode/decode round-trip
lemma (section 5.6) and append ensures tying the appended
byte list to the record, "the write covering
`[lsn, durable_end)` carried the Commit record's encoding"
is statable at the append site. Byte content of the synced
prefix would need the session encoding to carry written
ranges with their byte lists — the whole WAL in ghost
state. Possible, listed as an optional separately-gated
phase (section 9), not assumed.

Historical placements, for the record only: a caller-held
bundle (prototype spot 1) proved the meeting shape but
cannot serve concurrent committers; a token mutex inside
`LogManager`/`BufferPool` was the no-algebra fallback
shape. Tier B implements agree fragments only; neither
fallback is built. If the brand API had been rejected, the
session phase would have reduced to the landed Tier A
bound (`flush_exact` runtime check, existential session
predicates); that state is the landed boundary until
phase 2 replaces its wording.

### 3.3 Algebra fragments: capacity counting, tied residency, abstract map

The page tie needs ghost state that (i) lives with the
cell wherever it moves (frame, split sibling, deposit on
eviction), (ii) agrees with the lock entry's provenance
and the transaction's pinned view without meeting on every
read, and (iii) splits/merges as pages split and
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

**Why set union fails.** A part as a set of assertions
with compose as union-or-invalid is idempotent, so `split`
can duplicate an authoritative assertion (`AuthKey` into
`AuthKey` + `AuthKey`) and an update exchange then cannot
prove `MaySplit`: `others` may contain the duplicate with
the old provenance, or a pin agreeing with the old value.
Holder-list facts do not restrict `others` (section 2).
Every authoritative assertion therefore needs capacity
counting, and every agree assertion needs either counting
against an authoritative budget or monotonicity.

**Part design.** As landed at 632f83f, with the phase-0
delta of section 4 applied: a part is literally a list of
assertions (a counted multiset); merge is append; compose
is append-or-`invalid`, where validity is a decidable Bool
(`valid_bool`) over the whole list. The Model encoding
canonicalizes by insertion sort under the Model-tree
order, so compose is commutative as a Model equality;
associativity is append associativity plus heredity of
validity. The assertion set after the delta:

```
Prov ::= Unknown
       | Committed(Option<Value>)
       | Uncommitted(tx, new, before)
Obs  ::= Pending | Known(Option<Value>)
Mode ::= Shared | Exclusive
ModeClass ::= None | Shared | Exclusive
Tied ::= Keys(set of keys) | FullRange

Assert ::=
    AuthKey(key, Prov, ModeClass, pin_count)
                                         -- stripe fragment,
                                         -- cap 1/key
  | Pin(tx, key, Mode, Obs)              -- TxState bundle,
                                         -- cap 1/(tx,key),
                                         -- total ≤ pin_count
  | LeafContent(page, low, high, right, cells,
                lsn, dirty, header_tied, range_known, tied)
                                         -- pool registry,
                                         -- cap 1/page (shared
                                         -- with the two below)
  | InternalContent(page, level, low, high, right,
                leftmost, separators, lsn, dirty,
                header_tied, range_known, tied_seps)
                                         -- pool registry
  | OrphanPage(page)                     -- pool registry:
                                         -- allocated, excluded
  | TreeShape(root, level, epoch)        -- Tree, cap 1
  | TxView(tx, pinned, write_set)        -- TxState, cap 1/tx
  | AuthMaster(next_tx, active_set, auth_keys,
               known_pages, page_bound)  -- DbInner, cap 1
  | AuthSession(base, covered, synced)   -- WAL wrapper, cap 1
  | AuthDbSession(written_pages)         -- DB wrapper, cap 1
  | AgreeSession(covered, synced)        -- handle / per-call,
                                         -- duplicable
  | AgreeDbWritten(page)                 -- duplicable, monotone
```

Field meanings that the review forced to be explicit:

- `LeafContent.low/high` is the ownership range
  `[low, high)` (`low = None` is −∞, `high = None` is
  +∞), carried in the assertion itself (C1). It is exact
  when `range_known` is set — at split activation, at
  create/rebuild root construction, or after an open scan
  if the owner chooses one — and is a stale deposit value,
  ignored by validity, when `range_known` is clear (lazy
  creation on load, section 5.4). `cells` is the deposit
  cell list; only tied entries claim equality with the
  frame image. `tied = Keys(S)` claims presence/value
  equality for exactly the keys in `S` (a tied key with no
  cell claims absence); `tied = FullRange` claims the
  whole range, presence and absence alike, and requires
  `range_known`. `header_tied` claims `high`/`right` (and
  level, implicit in the variant) equal the image header.
  `lsn`/`dirty` mirror the frame meta at the last
  exchange; they are bookkeeping for write-back ensures,
  not content claims.
- `InternalContent` is the same shape for routing pages
  (C4): `separators` is the deposit separator list,
  `tied_seps` the separator keys tied to the image (or
  `FullRange`), `header_tied` claims
  `level`/`high`/`right`/`leftmost`. Absence semantics
  mirror the leaf case exactly: `tied_seps = Keys(S)`
  claims, for each key in `S`, presence with the deposit
  child mapping if the deposit holds a separator for that
  key, and absence — the image holds no separator for
  that key — if it does not; `tied_seps = FullRange`
  (which requires `range_known`) claims the whole range,
  presence and absence alike: the deposit separators are
  exactly the image separators in `[low, high)`, and no
  other separator key in range is present in the image.
  Untied separator keys claim nothing, and a tied absence
  claims nothing about the key's presence in the tree, a
  child page, or routing — only that this page's image
  carries no separator for it. Downgrading `FullRange`
  to `Keys(deposit separators ∩ old_range)` therefore retains
  exactly the in-range presence ties and drops the
  absence ties (and ties no out-of-range deposit
  separator; latest Major 1, defined below).
  Internal assertions never enter abstract-map assembly.
- **`FullRange` downgrade, defined once (latest Major 1).**
  Every transition that downgrades a `FullRange` assertion
  to `Keys(…)` intersects the deposit keys with the old
  known range: `deposit` is the assertion's pre-exchange
  deposit cell/separator key set and `old_range` its
  pre-exchange known `[low, high)`, captured before
  `range_known` is cleared. A deposit may hold stale keys
  outside `old_range`; `FullRange` never tied them, so no
  downgrade may newly tie them. The forms are: another
  leaf under tie normalization,
  `Keys((deposit ∩ old_range) \ {k})`; a non-group
  assertion under activation range normalization,
  `Keys(deposit ∩ old_range)`, composing with tie
  normalization to
  `Keys((deposit ∩ old_range) \ group_tied_keys)`; a
  non-group internal assertion under root-publication
  range normalization, `Keys(deposit separators ∩
  old_range)`; and the writer/recovery tie's own target,
  `Keys((deposit ∩ old_range) ∪ {k})`. In each form only
  in-range presence ties are retained and absence ties
  are dropped (the own-target form additionally ties the
  applied key `k`, presence or absence as applied).
- `OrphanPage(page)` is an allocated page excluded from
  every content claim: prepared root that lost the swap,
  split sibling built but never published, allocated id
  whose `fetch_new` failed. It exists so that creation
  exclusion (`known_pages`) has an assertion to attach to
  from allocation until activation or forever, and so that
  range-disjointness and cell agreement never see it.
- `TreeShape(root, level, epoch)` records the last
  published root and a monotone epoch bumped at each root
  publication. It has no leaf chain and no separators, so
  an unposted split sibling — reachable through the right
  link, separator not yet posted by re-descent — is not a
  validity event at all (C1). Locate/scan ensures are
  derived from page headers and move-right, not from
  shape exactness. Validity ties `root < page_bound`
  against `AuthMaster` when both compose, and nothing
  else: in particular not that the root assertion is
  tied, reachable-complete, or range-full, because during
  root installation the runtime root changes before the
  shape exchange, and the old root's range is
  `[None, split_key)` after its split.
- `AuthMaster(next_tx, active_set, auth_keys, known_pages,
  page_bound)` generalizes the landed `AuthTxId(next)`.
  Validity ties, when `AuthMaster` composes with the
  assertion in question: every `TxView(tx)`/`Pin(tx, …)`
  to `tx ∈ active_set`; every `AuthKey(k, …)`, every
  `Pin(·, k, …)` and every pinned/write-set key of a
  `TxView` to `k ∈ auth_keys` (without the pin tie, a
  hypothetical pin for a never-locked key in `others`
  would break the first-grant budget); every page
  assertion for `page` to
  `page ∈ known_pages ∧ page < page_bound`; `TreeShape`
  root to `root < page_bound`; uncommitted provenance tx
  to `tx ∈ active_set` (a loser whose bundle ended cannot
  leave uncommitted provenance composing with the master —
  finishing paths mark committed before ending, section
  5.2, and pending undo does not end the bundle).
  `active_set`, `auth_keys` and `known_pages` are dynamic
  sets (lists), not masks: concurrency, distinct keys and
  distinct pages are unbounded, and a mask would cap both
  the statement and the system. `next_tx` is the next id
  begin will allocate, or one past `u64::MAX` in the
  exhausted state (ghost natural; runtime mirror is an
  `Option`).   `page_bound` is a monotone ghost bound (J2): greater
  than every known page id and greater than the shape root,
  and **never decreased** in any exchange, reservoir
  adjustment included (C4); it is updated only to
  `max(page_bound, id + 1)` at page-assertion creation
  exchanges, seeded at the base exchange to
  `max(effective page count, root + 1)` — the `root + 1`
  term is load-bearing, because shape validity requires
  `root < page_bound` in the base part itself and the
  effective page count is not proved to cover a root id
  read from a corrupt-but-checksum-valid meta page — and
  raised the same way, to at least `new_root + 1`, at every
  reservoir shape adjustment between open attempts. A load transition for an
  already-known page leaves it unchanged. It is deliberately not a mirror of the allocator
  counter: allocation and ghost creation are separate
  steps (section 5.3), and equality across that window is
  neither true nor needed, because creation exclusion
  rests on `known_pages` membership.

**Validity, in full.** A composed whole is valid iff every
assertion is self-consistent and every pair agrees:

- Self-consistency: `AuthKey` mode class against
  `pin_count` and prov (K3, section 3.1: `None` ⇒
  `pin_count = 0` and prov not uncommitted; `Shared` ⇒
  `pin_count ≥ 1` and prov not uncommitted; `Exclusive` ⇒
  `pin_count = 1`), and pin class agreement (shared pin
  only against class `Shared`, exclusive only against
  `Exclusive`, no pin against `None`); authoritative
  identities at most once
  (capacity; page assertions share identity by page id
  across the three variants); cell keys ascending and
  duplicate-free; separator keys ascending; pinned keys
  duplicate-free (write-set duplicates allowed); sets
  duplicate-free; `base ≤ synced ≤ covered` for
  `AuthSession`; `synced ≤ covered` for `AgreeSession`;
  tied keys/separators duplicate-free; `FullRange`
  requires `range_known`; `low < high` when both present
  and `range_known`.
- Pin budget and mode rules: section 3.1.
- Pin/provenance and pin/view agreement: section 3.1.
- Cell/provenance agreement, tied entries only: for a
  `LeafContent` and key `k` tied by `Keys(S ∋ k)` or by
  `FullRange` with `k ∈ [low, high)`, the deposit lookup
  of `k` (present value or absence) agrees with
  `AuthKey(k, prov)` when both compose: equal to the
  committed value; equal to `new` or `before` while
  uncommitted; unconstrained while `Unknown` (the learn
  exchange joins registry+master precisely so this case
  is decided by the actual assertions with hypothetical
  page assertions excluded, section 3.1, K2).
  Untied deposit entries are unconstrained: they are
  stale by definition after a load and claim nothing.
- Absence: the tied case above with deposit absence is
  the absence rule. If `AuthKey(k, Committed(Some v))`
  composes with a leaf assertion tying `k`, that leaf
  contains cell `k = v`; if `Committed(None)`, it
  contains no cell for `k`. No `TreeShape`, no chain, no
  third assertion is involved, so heredity is immediate
  and an unposted sibling satisfies absence exactly for
  the keys its activation tied — the partitioned
  previously-tied upper keys, absence ties included, plus
  the triggering key, and every upper key only when the
  parent was `FullRange` (K1) — from the moment of split
  activation, before any separator exists (C1). For an
  untied upper key no absence or presence claim is made
  by the sibling assertion; exactness for that key comes
  from validate compare/learn at its pinning moment, as
  for any untied cell. The dual
  intermediate states fix the mark order for writers
  (section 3.1): mark before tree put/erase,
  mark-committed after undo application.
- Range discipline: two leaf assertions with
  `range_known` have disjoint `[low, high)` ranges; two
  internal assertions at the same level with
  `range_known` likewise; tied cells lie in range when
  `range_known`; tied separators lie in range when
  `range_known`. Assertions with `range_known` clear, and
  orphans, are exempt — a lazily loaded page's deposit
  range may be stale, and excluding it from the rule is
  what makes load a valid exchange. Activation does not
  assume disjointness against the rest of the registry and
  states no registry-shadow precondition for it (Major 1):
  the activation exchange **normalizes** any non-group
  assertion of the **same kind** as the groups — and, for
  internal groups, at the **same level** — whose
  `range_known` range overlaps a group range, by clearing
  `range_known` and `header_tied` and downgrading
  `FullRange` to `Keys(deposit ∩ old_range)`,
  retaining in-range presence ties and dropping absence
  ties (latest Major 1: no out-of-range deposit key is
  newly tied).
  Assertions of the other kind, and internal assertions
  at other levels, are not range-normalized by an
  activation: no range-disjointness rule relates them to
  the groups, so there is nothing to repair. The two
  leaf-activation normalizations compose as one function,
  not as two passes whose order could matter: with
  `group_tied_keys` the union of the groups' tied keys,
  a non-group `FullRange` leaf hit by
  both the tie normalization and the range normalization
  ends at `Keys((deposit ∩ old_range) \ group_tied_keys)` —
  in-range presence ties retained, absence ties dropped,
  no out-of-range deposit key newly tied, and no
  group tied key resurrected by the range downgrade.
  Internal activation has no tie-normalization component
  (there is no tied-separator disjointness invariant to
  maintain), so its range downgrade is simply
  `Keys(deposit separators ∩ old_range)`.
  Root publication is the same discipline at the new
  root level (Major A): the publication exchange
  activates the new root internal assertion `FullRange`
  over the whole range at level + 1 and, in the same
  exchange, range-normalizes every non-group internal
  assertion at that level whose `range_known` range
  overlaps the new root range — the whole range, so
  every `range_known` internal assertion at the new root
  level other than the new root itself — clearing
  `range_known` and `header_tied` and downgrading
  `FullRange` to `Keys(deposit separators ∩ old_range)`. Leaves
  and internal assertions at other levels are untouched,
  for the same-kind/same-level reason above. Clearing
  and downgrading only relax validity, so both
  normalizations are `MaySplit` against any `others` the
  old whole admitted, and the group ranges themselves
  are pairwise disjoint by construction. The price is stated
  plainly: range disjointness is a theorem about
  split-constructed and scan-constructed pages, not about
  every resident page, and locate ensures do not rest on
  it (they rest on image headers under latch).
- Leaf/leaf tied agreement (J5): two leaf assertions
  with `range_known` that both tie a key agree on its
  presence or absence and, where both deposit a cell, on
  its value; in particular a `FullRange` absence for a
  key in range conflicts with a tied presence for that
  key in another `range_known` leaf, and a `FullRange`
  presence conflicts with a tied absence. (For
  `range_known` leaves this is close to a consequence of
  range disjointness plus tied-in-range; it is stated
  explicitly because the `FullRange`-absence case is the
  one claim wording must not overstate.) No leaf/leaf
  agreement is claimed as compose validity against a
  `range_known`-clear leaf: actual duplicate tied keys
  across leaf assertions are excluded by the registry
  owner invariant (tied key sets of distinct leaf
  assertions are disjoint, a `FullRange` range counting
  as its tied set; section 5.4), which the tie helpers
  **maintain by normalization in the same exchange**
  rather than assume (Major 1, below): every exchange that
  newly ties a key in a leaf removes that key from every
  other leaf's tied set, downgrading a `FullRange` other
  leaf to `Keys((deposit ∩ old_range) \ {k})`. Hypothetical
  page assertions are excluded at learn/mark by the
  registry+master joins and at leaf activation by the
  bundle+stripe+registry+master join (K2, Critical 1),
  which is where a conflicting tied cell would otherwise
  enter.
- Separator/child agreement is deliberately weak:
  a tied separator `(key, child)` claims the image maps
  `key` to `child`; it does not claim the child's range
  starts at `key`, because the child may be an unposted
  sibling whose assertion was activated with exact range
  while the parent separator did not yet exist, and
  conversely a separator may name a deleted key as a
  routing fence. Routing correctness is the B-link
  protocol's, proved per descent step from headers.
  A tied separator absence (`Keys(S ∋ key)` with no
  deposit separator, or `FullRange` with no deposit
  separator for a key in range) claims the image holds
  no separator for that key, and nothing more. The
  separator-tie exchange (posting, section 5.3) joins
  **registry+master**, in that mutex order under the
  internal node's write latch — the registry brings every
  actual page assertion into the whole and the master
  excludes a hypothetical page assertion for an unknown
  page id, as at learn — and has
  the in-range precondition that the separator key lies
  in the internal page's range — `low ≤ key < high`
  against the image header under the write latch, and
  against the assertion range when `range_known` — and
  is not already a tied separator with a different child;
  a separator outside the range is never tied, however
  the runtime posting path reached the page. The
  exchange's effect is exactly the separator tie and
  nothing else (latest Major 2, chosen form): the
  deposit entry for the posted key becomes the posted
  child, `tied_seps = Keys(S)` becomes `Keys(S ∪ {key})`
  explicitly, and `tied_seps = FullRange` stays
  `FullRange` (the in-range precondition keeps the tied
  separator in range, and the updated deposit entry
  replaces the absence tie for that key). It does
  **not** copy or update the header and does **not**
  set `header_tied`: the assertion's header fields
  (`level`/`low`/`high`/`right`/`leftmost`),
  `header_tied` and `range_known` are unchanged by
  posting, so a previously false `header_tied` stays
  false however exactly the image header was observed
  under the write latch, and no Major-B-style own-target
  header normalization is needed or performed. Header
  exactness for an internal page comes only from
  construction/activation (for a leaf, also the
  writer/recovery tie copying the header), never from
  posting or from load: the load transition clears
  `header_tied` (and `range_known`), so a loaded image
  header is never thereby tied.
- Master ties and session agree rules: above and
  section 3.2.

Heredity holds rule by rule: dropping assertions drops
pair obligations, budgets are upper bounds, tied sets only
shrink the constrained keys. `AuthKey` with reserved
`pin_count` alone is valid; a leaf assertion tying no keys
is valid against any provenance.

**Residency and re-entry (C2), decided.** Load transitions
the page assertion from **any variant** — leaf, internal
or orphan, whatever a previous life of the page id
asserted — to the loaded variant (leaf or internal by the
loaded image's type/level; a loaded page is never
asserted orphan) with tied state empty (J2):
`tied = Keys(∅)`, `tied_seps = Keys(∅)`,
`header_tied = false`, `range_known = false`, deposit
cells/separators taken from the loaded image but claiming
nothing, `known_pages` and `page_bound` unchanged for an
already-known id. The variant is a fact about the loaded
image, not about the deposit: a page id asserted leaf in
a previous attempt or before a rebuild and loaded as an
internal page (or the reverse) changes variant at this
exchange, and no tied claim survives the change. The frame image is then tied to
ghost state only where a later operation ties it:

- a writer applying put/erase to key `k` under the leaf
  write latch runs the writer-tie exchange joining
  bundle+stripe+registry (K2: the bundle and stripe
  fragments bring the writer's exclusive pin and the
  already-marked `Uncommitted(tx, new, before)` provenance
  into the exchanging whole, so the tied presence/value
  is decided against the actual provenance and pin class;
  no master join, because provenance stays uncommitted
  across the tie and a hypothetical tied cell holding
  `before` or `new` remains valid against it) to tie `k`
  with the applied presence/value and copies the current
  header into the assertion (`header_tied = true` at that
  moment). The target's tied transition is explicit: the
  deposit entry for `k` becomes the applied
  presence/value (an erase removes the deposit cell and
  ties the absence), `tied = Keys(S)` becomes
  `Keys(S ∪ {k})`, and `tied = FullRange` stays
  `FullRange` unless the own-target normalization below
  clears `range_known`, in which case it downgrades to
  `Keys((deposit ∩ old_range) ∪ {k})`. The same
  exchange **normalizes its own target**
  (Major B): a known range is retained only if it still
  describes the page being tied — if `range_known` is set
  and either `k` lies outside the known `[low, high)`
  (tying it would break tied-in-range validity in the
  exchange's own output) or the copied image header
  (`high`/`right`) disagrees with the assertion's header
  fields (the known range and the image header no longer
  describe the same page, and the low bound is not
  revalidated by the copy), then `range_known` is cleared
  in the same exchange, a `FullRange` target downgrading
  to `Keys((deposit ∩ old_range) ∪ {k})` — in-range
  presence ties plus the newly tied key, whose absence
  tie an erase must keep, with the remaining absence
  ties dropped — since
  `FullRange` requires `range_known`. If `k` lies in the
  known range and the copied header agrees, `range_known`
  is retained; if it was already clear it stays clear,
  and the copied header claims `high`/`right` only, never
  a range. Clearing only relaxes validity, so the
  own-target normalization is `MaySplit` like the rest.
  The same exchange **normalizes the rest of the
  registry for `k`** (Major 1): every other leaf assertion
  loses `k` from its tied set — `Keys(S)` becomes
  `Keys(S \ {k})`, and a `FullRange` leaf whose range
  contains `k` downgrades to
  `Keys((deposit ∩ old_range) \ {k})` with `range_known`
  retained, dropping its absence ties and tying no
  out-of-range deposit cell (latest Major 1). A stale duplicate
  tie on a `range_known`-clear leaf is thereby retired by
  the tie that supersedes it, in the same exchange, instead
  of the registry disjointness invariant being assumed
  against it. The normalization only relaxes the other
  assertions, so it is `MaySplit` against any `others` the
  old whole admitted. Other keys on the page stay exactly
  as tied or untied as they were. There is no whole-page
  re-tie. The recovery application tie (registry+master,
  section 5.7) normalizes identically, own target
  included — `Keys(S)` becoming `Keys(S ∪ {k})`
  explicitly, `FullRange` downgrading only as above:
  it copies the header and clears the target's
  `range_known` (downgrading `FullRange` as above) when
  the applied key lies outside the known range or the
  copied header disagrees with the assertion.
- a split builds both images from the merged
  cell/separator sequence read under the write latch, but
  reading a cell under the latch does not tie it (K1):
  the parent image may have been loaded stale, and its
  untied cells claim nothing however exactly they are
  copied into the sibling image. Activation therefore
  **partitions the parent's previously tied set by group
  range** — tied keys/separators, absence ties included,
  move to the group whose range contains them and leave
  the other groups — and **adds only the triggering key**
  (the put key that caused the split, tied with its
  applied presence/value in its group; for an internal
  split, only the separator whose posting caused the
  split, if it lands in a group). `FullRange` groups
  arise **only if the parent was `FullRange`**, in which
  case the partition of the full range is `FullRange` per
  group; a `Keys(S)` parent yields `Keys` groups however
  exact the sibling ranges are. Create/rebuild roots
  (constructed exact, empty or from known separators) and
  an optional open scan (deposits created from the same
  observed cells in the joined exchange) remain the only
  whole-page ties besides a `FullRange`-parent split.
  The activation join depends on what is newly tied
  (Critical 1). A transactional **leaf** activation newly
  ties the triggering key against its provenance, so it
  joins **bundle+stripe+registry+master** in the order
  `TxState` → leaf write latch → stripe → registry →
  master: the bundle and stripe bring the writer's
  exclusive pin and `Uncommitted(tx, new, before)` into
  the whole, without which a hypothetical
  `AuthKey(k, Committed(before), Exclusive, 1)` plus its
  exclusive pin in `others` — admitted because
  `k ∈ auth_keys` — composes with the old whole and
  conflicts with the newly tied `new` cell. Partitioned
  previously-tied keys need no such protection (their
  cells are unchanged, so any provenance that composed
  with the parent composes with the group), but they ride
  in the same exchange. **Recovery** leaf activation joins
  registry+master under the explicit precondition
  `auth_keys = ∅`: no transaction, bundle or stripe exists,
  and the master tie then excludes every hypothetical
  `AuthKey`/`Pin`, so the applied key's new tie is decided
  against the actual registry alone. **Internal** activation
  is unchanged at registry+master: it ties only the
  triggering separator, and no provenance or pin assertion
  interacts with a separator tie. Every activation also
  runs the Major-1 normalizations in the same exchange:
  group tied keys are removed from non-group leaves, and
  non-group assertions of the same kind (and, for
  internal groups, the same level) whose `range_known`
  range overlaps a group range are cleared with
  `FullRange` downgraded as above, the two composing to
  `Keys((deposit ∩ old_range) \ group_tied_keys)` on an assertion
  hit by both.
- separator posting into an internal page ties only
  that separator, by an exchange joining
  **registry+master** under the node's write latch
  (in-range precondition above): deposit entry for the
  posted key becomes the posted child,
  `tied_seps = Keys(S)` becomes `Keys(S ∪ {key})`,
  `FullRange` stays `FullRange`, and other separators
  stay as they were. It does **not** copy or update
  the header and does **not** set `header_tied`
  (latest Major 2): header fields, `header_tied` and
  `range_known` are unchanged by the exchange.
- a reader ties nothing. Its exactness comes from the
  validate comparison against known provenance, or from
  learn against `Unknown` with registry+master joined. A reader of a key whose provenance is known is
  therefore exact after any number of evict/load cycles,
  at the cost of aborting on a stale cell — behaviour
  already landed in Tier A. A reader of an unknown key
  learns the observed cell; equality of that cell to the
  recovered base map is the one scoped boundary
  (section 5.7), removable only by open scan or image
  comparison, both owner decisions in section 14.

Runtime whole-image comparison at load was the alternative
re-entry: deposit retains the 4096-byte image, load
compares and answers `Corrupt` on mismatch, after which
the whole page re-ties. It is rejected as the default for
the reasons already recorded — memory proportional to
distinct evicted pages at 4096 bytes each for the life of
the `Db`, defeating the buffer pool as the memory bound;
a corrupt-media semantics change (stale-but-checksum-valid
data today returned becomes `Corrupt`); and it closes only
intra-session eviction-load, not reopen. Per-key tied
state plus validate comparison closes the same
intra-session case for every key that has ever been
locked, at memory proportional to tied keys on known
pages and with no semantics change beyond Tier A's.

**Abstract map.** The map is defined in specs from the
composed assertions, not from residency: for a key with
`AuthKey` known committed, the map value is the committed
value; while uncommitted, the committed map value is the
before-image and the writer's own view is `new`; for a key
with `Unknown` or no `AuthKey`, the map value is the tied
cell if some leaf assertion ties it, and otherwise is the
base-map value of section 5.7 (existential, not
enumerated). Validity makes the tied-cell and provenance
definitions agree wherever both exist. `get`/`put`/`erase`/
scan ensures are stated over pin obs and provenance
transitions (section 6.2), which is the observable form of
the map theorem; the assembly definition is what the
derived statement of section 6.3 quantifies over.

**Where the proof weight sits.**

1. `IsAlgebra` over the counted-multiset encoding plus
   `MaySplit` helpers per exchange kind: done at 632f83f
   for the pre-review assertion set; phase 0 re-proves
   against the delta (section 4) with mutation checks that
   each new rule is load-bearing.
2. `MaySplit` at updates, discharged by counting, mode
   class and the join sets of K2: learn and every mark
   (mark-uncommitted, commit, undo, poisoned-commit,
   duplicate) join bundle+stripe+registry+master;
   writer tie at tree application joins
   bundle+stripe+registry under the leaf write latch and
   normalizes `k` out of every other leaf's tied set in
   the same exchange (Major 1); transactional leaf split
   activation joins bundle+stripe+registry+master
   (Critical 1), recovery leaf activation joins
   registry+master under `auth_keys = ∅`, internal split
   activation joins registry+master unchanged, and every
   activation range-normalizes overlapping same-kind
   (internal: same-level) non-group assertions in the
   same exchange, composing to
   `Keys((deposit ∩ old_range) \ group_tied_keys)` where both
   normalizations land; writer and recovery ties
   normalize their own target's known range in the same
   exchange (Major B); every `FullRange` downgrade in
   these normalizations intersects the deposit keys
   with the assertion's old known range, so no
   out-of-range deposit key is newly tied (latest
   Major 1); separator posting joins registry+master
   and ties only the separator (`Keys(S)` →
   `Keys(S ∪ {key})`), copying no header and setting
   no `header_tied` (latest Major 2); root
   publication joins registry+shape+master under the
   prepared root's held write latch (Critical 2) and
   range-normalizes non-group internal assertions at
   the new root level in the same exchange (Major A). The
   joins are sequenced — mark before tree application,
   application before undo mark — and their mutex sets
   overlap by design; no step is a bundle+stripe-only or
   registry-only exchange where provenance or a tied cell
   changes. Others cannot contain a second `AuthKey(k)`
   (capacity), a pin beyond the writer's own (exclusive
   pin rules, budget and class), a hypothetical page
   assertion (master `known_pages` tie against the actual
   registry assertions in the whole, registry
   completeness), a hypothetical `AuthKey`/`Pin` for the
   triggering key at leaf activation (the actual bundle
   and stripe are in the whole; in recovery, excluded by
   `auth_keys = ∅`), or a conflicting tied cell (the actual
   registry assertions are in the whole at every
   provenance transition, and tie/activation/root-
   publication normalization retires stale duplicate
   ties and overlapping known ranges — including the
   writer/recovery tie's own stale known range — in the
   same exchange rather than assuming them away). The earlier claim that mark
   and application could be sequenced with disjoint mutex
   sets is withdrawn.
3. Intermediate states: mark-before-put with before-image
   in provenance is the whole story. There is no history
   assertion and no version component (M10); every
   intermediate composition the proof can observe —
   including panic/abort paths and pending undo — is valid
   by the pairwise rules above, and section 5.2's bundle
   state machine names the fragment-absent intermediates
   inside exchanges.

**Interim invariant, phases 1–4 (Major 2).** The algebra
above is defined and proved in phase 0, but no page
assertion is plumbed until phase 5. In phases 1–4 the
registry fragment is parked empty and the master invariant
states `known_pages = ∅` outright: no create/rebuild-root
assertion at wiring, no recovery-lazy creation, no orphan
creation on allocation. Allocation, routing, split and
recovery run with no page assertion created, exactly as
today. This is what makes the phase-4 learn/mark join
(bundle+stripe+master, registry added in phase 5) sound as
stated: with `known_pages = ∅` the master tie excludes
every hypothetical page assertion, so there is no tied cell
in `others` for a registry join to decide. Page assertions
— and with them reservoir tied-reset — exist only from
phase 5 (sections 5.4, 5.7, 9).

### 3.4 Fragment ownership and lock ordering

Every owner's invariant is a disjunction with a named
fragment-absent state (J3): `Present(fragment)` in normal
operation, and an absent state — not yet wired, inside a
joined exchange, or reclaimed into the open reservoir —
discriminated by the owner's phase/state field where it
has one and by an explicit fragment-state field where it
does not (master, registry, shape, stripe, auth sessions,
agree sources; `TxState` bundle states in section 5.2).
Entry points treat the absent state as already-finished
or not-yet-published, never as a state to split a fresh
fragment into; only wiring (reservoir split at
`build_inner`) and reservoir reclaim (join back before a
failed attempt's inner is dropped) move an owner between
the states, in phase 1 (section 9). Invariants are checked
at every field assignment, so the absent state must be
named before the fragment field is cleared, not after.

Fragments are combined parts per owner, not one fragment
per assertion. An exchange joins the owners' fragments,
exchanges the joined part to the new assertion multiset,
and splits it back by ownership, all while holding the
owners' mutexes in the order below; each owner's invariant
names the fragment-absent intermediate state inside the
exchange, discriminated by the operation's phase fields
where the owner has them (section 5.2).

| Ghost state | Owner | Created | Destroyed / returned |
|---|---|---|---|
| The one element | caller, passed to `open(elem)` | caller, part exactly `initial_part` | held as open reservoir across attempts (section 5.7), split at each wiring, reclaimed on failed attempts; no claim crosses open |
| `AuthMaster` fragment + runtime mirror sets | `DbInner` master mutex, `Arc` shared to pool/tree/lock manager | stage-B open exchange | shutdown; dropped with `DbInner` |
| Stripe fragments (`AuthKey` assertions, entries + deposits) | each lock stripe mutex | first grant via master exchange | never while `Db` lives |
| Page registry fragment (leaf/internal/orphan assertions) | buffer pool registry mutex | **phase 5 only** (Major 2): orphan creation after allocation; lazy creation on first routed fetch; create/rebuild root at wiring. Phases 1–4 park the fragment empty with `known_pages = ∅` and create no page assertion | never while `Db` lives; load transitions variant/tied state in place (J2). Registry completeness invariant: exactly one page assertion per `known_pages` id (vacuous in phases 1–4), and leaf tied key sets pairwise disjoint, maintained by tie/activation normalization, with root-publication range normalization at the new root level (sections 5.3, 5.4) |
| `TreeShape` fragment | `Tree` shape mutex | stage-B open exchange | shutdown |
| `TxView` + `Pin` bundle fragment | `TxState` | begin exchange with master; pins at grant | end exchange with master, exactly once (section 5.2) |
| `AuthSession` / `AuthDbSession` fragments | WAL / DB wrapper mutexes | stage-B open exchange, re-based at open only | `close_files` final exchange |
| `AgreeSession` handle fragment | `Tx` handle | begin exchange, `(0, 0)` | dropped with handle; stale after force-abort, harmless |
| Agree source fragments + per-call scratch | log manager / pool source mutexes | stage-B open exchange | scratch dropped per call |
| `AgreeDbWritten` | write-back call | DB write exchange | dropped at return |

**Lock ordering graph (M6).** Locks: `close_mutex`,
lifecycle mutex, `TxState` mutex (one per transaction),
lock stripes (64, one at a time), master mutex, shape
mutex, root latch (`RwLock<PageId>`), meta allocator
mutex, pool state mutex, page registry mutex, frame
latches (parent→child, left→right, at most two held, scan
coupling included), log `flush_mutex`, log append mutex,
WAL wrapper mutex, DB wrapper mutex, agree source
mutexes. Condvars: log `cv` (waits release the append
mutex, `flush_mutex` may be held across the wait as
today), pool `load_cv` (waits release the pool state
mutex; a scan may hold its current leaf read latch across
a fetch wait for the right sibling, as today).

Edges (holder → acquires), existing protocol first, then
the exchange edges Tier B adds:

- `close_mutex` → lifecycle (brief), → `TxState`
  (force-abort pass, lifecycle released), → pool state /
  frame read latch (flush-all), → DB wrapper (sync), →
  log append/flush (checkpoint). Shutdown is the only
  `close_mutex` holder path.
- lifecycle → `TxState` (registry prune/snapshot phase
  checks), → master (begin exchange, M4). No path takes
  lifecycle while holding any of those.
- `TxState` → stripe (grant/validate/mark/release, one
  stripe at a time), → leaf/internal frame latches (tree
  operations; scan holds `TxState` across the whole scan),
  → log append/flush (record append, commit flush; the
  state mutex is held across commit flush as today),
  → master (end exchange, after stripe releases),
    → registry through the stripe edge below (learn/marks)
  and through the leaf write latch (writer tie; leaf split
  activation continues stripe → registry → master,
  Critical 1).
- Leaf read latch → stripe (scan visitor grant/validate),
  → registry (guard snapshot after latch acquisition;
  validate-learn exchange, then → master), → frame latch
  of right sibling
  (scan coupling; fetch may wait on `load_cv` holding the
  current leaf).
- Leaf/internal write latch → meta allocator (split
  allocation; meta → DB wrapper for the meta write),
  → pool state (fetch-new claim), → victim frame read
  latch (eviction write-back of the claimed victim while
  the split latch is held; victim is pinned by the claim
  and is never a page the holder has latched), → stripe →
  registry (writer tie, K2), → stripe → registry → master
  (transactional **leaf** split activation, Critical 1;
  `TxState` is already held outside the latch, so the full
  order is `TxState` → leaf write latch → stripe →
  registry → master), → registry → master (orphan
  creation, **internal** split activation, separator
  posting, recovery leaf
  activation under `auth_keys = ∅` — no stripe is taken on
  these paths). Write-back under a frame read latch
  → log flush → WAL wrapper, → DB wrapper, → pool state
  (dirty clear, F3 order preserved).
- **Prepared root write latch** (Critical 2): the new
  root's frame write latch, acquired at `fetch_new`
  construction, is held continuously through the durable
  flush, the root-latch swap and the publication exchange,
  and released only after publication or after a
  flush/swap failure decides the page is an orphan. Its
  outgoing edges, each audited against the graph: →
  pool agree source (write-back scratch split, a leaf
  lock), → log flush → WAL wrapper and → DB wrapper and
  → pool state (dirty clear) for the flush, which uses a
  write-back-under-write-guard variant that copies the
  image from the held guard and **never re-latches the
  frame** (`flush_page` as landed re-latches read-side and
  would self-deadlock under the held write latch; it is
  not used on this path, section 5.4), → root latch write
  → meta allocator → DB wrapper (swap), and → registry →
  shape → master (publication exchange, root latch already
  released). No cycle: descent copies the root id under
  the root latch read side and releases it before latching
  the root frame, so there is no root-latch → frame-latch
  edge to close a cycle with the installer's
  frame-latch → root-latch edge; a contender's swap holds
  the root latch only for meta/DB work and acquires no
  frame latch, registry, shape or master; flush, pool
  state, meta, registry, shape and master holders acquire
  no frame latch while holding those locks (pool state and
  registry/master are exchange- or table-only, above and
  below). The cost is waiting, not deadlock: after the
  swap, descenders copying the new root id block on the
  prepared root's latch until publication completes, which
  is exactly the serialization Critical 2 requires — no
  split of the new root, hence no second swap or shape
  publication, can interleave — and flush-all write-back
  of the prepared page waits for the same latch while the
  installer makes progress through locks shutdown does not
  hold during flush-all. Before the swap the prepared page
  is unreachable, so the held latch contends with nothing
  but flush-all.
- Root latch write → meta allocator → DB wrapper (swap).
  Root latch read is held only to copy the id; no edge out
  of the read side, and in particular no root-latch →
  frame-latch edge (descent releases the read side before
  fetching the root frame). Shape mutex is taken after the
  swap returns, never under the root latch, but — on the
  root-installation path — still under the prepared root's
  frame write latch (Critical 2):
  prepared root write latch → registry → shape → master
  (orphan activation joined with shape publication).
- Pool state mutex: held only for table/meta work and
  condvar waits; no latch, registry, master or wrapper
  acquisition while holding it. Fetch pins under pool
  state, latches after releasing it; lazy page-assertion
  creation (registry → master) happens after load with
  pool state released, before the loading flag is cleared
  under pool state again. The claim-time tied reset of a
  known page (section 5.4) follows the same discipline:
  the claim point is the victim reservation under pool
  state — victim frame's `evicting` flag set, its pin
  count set to 1, and the page-table claim
  (`table[target] = frame`) inserted while the victim's
  old mapping is still retained, exactly as landed; the
  `loading` flag is set only later, at remap, and is not
  the claim point — then **pool state is released before
  registry → master are taken** for the reset exchange,
  and pool state is re-taken afterwards to proceed with
  the load; the claim and pin are held across the
  release, so no second fetch can load, evict or latch the
  page meanwhile, and registry/master holders never take
  pool state, so the release introduces no cycle. There is
  no pool-state → registry or pool-state → master edge.
- `flush_mutex` → append mutex; append mutex released
  before WAL wrapper write/sync; spill/direct write takes
  WAL wrapper with append mutex released, re-takes append
  mutex after.
- Agree source mutexes are leaf locks with named incoming
  edges and no outgoing edge: lifecycle → log agree source
  (phase-2 handle agree issuance at begin, section 9);
  `close_mutex` → log agree source (shutdown scratch);
  frame read latch → pool agree source (write-back
  scratch), including eviction write-back under a split
  write latch (split latch → victim frame read latch →
  pool agree source) and the prepared-root flush under its
  held write latch (Critical 2); append/flush scratch fragments are
  split from the log source **before** taking the append
  or flush mutex, so there is no append → source or
  flush → source edge. A source mutex is held only to
  split a fresh `AgreeSession(0, 0)`, never across I/O or
  another acquisition, and no path takes a source mutex
  while holding master, registry, shape or a stripe.
- Exchange nesting order, whenever several owner mutexes
  are held for one joined exchange (K2/J1):
  lifecycle → master (begin);
  `TxState` → stripe → registry → master (learn,
  mark-uncommitted, commit/undo/poisoned/duplicate marks);
  `TxState` → leaf/internal write latch → stripe →
  registry (writer tie; the bundle is already held via
  `TxState`, and no master is taken);
  `TxState` → leaf write latch → stripe → registry →
  master (transactional leaf split activation, Critical 1;
  bundle and stripe joined, not merely held);
  leaf read latch → stripe → registry → master (scan
  validate-learn; first grant is stripe → master);
  leaf/internal latch → registry → master (orphan
  creation, internal split activation, separator posting,
  recovery leaf activation under `auth_keys = ∅`);
  registry → master (lazy page creation, load transition,
  claim-time tied reset with pool state released,
  recovery redo/undo tie);
  prepared root write latch → registry → shape → master
  (root publication, Critical 2; root latch released
  before registry is taken);
  registry → shape → master (reservoir shape adjustment,
  inside the combined reservoir exchange of section 5.7);
  `TxState` → master (end). **Master is always last**:
  no path acquires any other lock while holding master,
  and master is held only for the exchange itself, never
  across I/O, tree access or a condvar wait. Registry is
  likewise held only for the exchange; the long holds are
  the learn/mark exchanges joining
  bundle+stripe+registry+master, which are ghost-only
  work under mutexes the caller already holds or takes in
  the order above. Shape is taken only between registry
  and master, never under the root latch and never before
  registry.

Internal (mutex/latch/condvar) deadlock freedom is
claimed in the conditional form of design/12 section 5
(Phases A/B1-B3: this graph is subsumed by the rank
inventory there, blocking acquisition is rank-token
contract-enforced and sealing-audited, and the claim
rests on the named frame sub-potential bridge plus
condvar predicate, I/O and scheduler progress
assumptions); key-lock deadlock freedom is proved
separately in decision-level No-Wait form (design/08
section 2.3). The edges that deserve explicit
phase-gate attention are eviction write-back under a split
write latch (victim latch acquisition order is not
left-to-right in general; the existing protocol's safety
argument — victim pinned by claim, waiters wait before
latching — must be re-audited with registry/master edges
present), scan's leaf-read → stripe → registry → master
learn exchange (registry/master wait while holding a leaf
read latch and the state mutex; registry and master
holders never wait on a latch, stripe or state mutex, by
the graph above), and writer tie's leaf-write → stripe →
registry exchange (stripe wait while holding the leaf
write latch; a scan holding that stripe under a different
leaf's read latch can still complete its learn exchange,
because the writer has not yet taken registry or master,
and no path holds a stripe while acquiring a leaf latch).
Leaf split activation's `TxState` → leaf write latch →
stripe → registry → master nesting has the same shape one
lock deeper: a scan holding the triggering key's stripe
under another leaf's read latch can complete its learn
exchange while activation waits on the stripe, because
activation has taken neither registry nor master yet; and
no path holding a stripe acquires a leaf write latch, so
activation cannot be waited on in a cycle through the
stripe. Root publication's prepared-latch edges are
audited in the graph above; the phase-5 gate re-audits
them against the implemented flush-under-guard variant
and stress-tests root split against concurrent descent,
flush-all and a competing root installation.

## 4. Ghost state definitions and the phase-0 specs delta

Existing specs modules are reused or strengthened, not
replaced wholesale: `specs/Lib.antt` (Tier 2 cover,
provenance class), `specs/Page.antt` (page key sequence),
`specs/Recovery.antt` (analysis), `specs/Abstract.antt`
(abstract model theorems). New or changed:

- `specs/Map.antt`: `AbstractMap` as a sorted assoc list
  with `lookup`, `update`, `erase`, `range`, sortedness
  predicate and algebra lemmas. Keys/values are `List ℕ`,
  compared lexicographically as `compare_bytes` does; the
  comparison function's contract must be strengthened to
  state it decides the specs order (currently only the
  −1/0/1 range).
- `specs/Prov.antt`: exact `Prov` including `Unknown`,
  `CommittedOrOwn`, exact `ObservedOk`, and the Tier A
  in-entry count encode/decode (retained until phase 4
  replaces the halves; pending bit in the count, as the
  prototypes showed the invariant alone allows a stored
  pending state the next meeting cannot distinguish).
- `specs/Session.antt`: agree/auth transition predicates,
  exact-flush and clamp statements per path (section 3.2),
  strengthening the Tier 2 predicates. No runtime
  session-id predicate: a specs predicate over a runtime
  id not tied to the session history by construction would
  be meaningless identity wording.
- `specs/TreeShape.antt`: ownership ranges, tied sets,
  page-assertion assembly into `AbstractMap`, locate/scan
  characterisations from headers. No leaf-chain assembly:
  the chain is a runtime traversal, not a ghost index
  (C1).

**Phase-0 delta to `specs/Algebra.antt` /
`proofs/Algebra.antt`, exactly.** The landed algebra
(632f83f) has `auth_key`, `pin` (no mode/obs),
`page_content`, `tree_shape` (separators + leaf chain),
`tx_view`, `auth_session`, `auth_db_session`,
`agree_synced`, `agree_db_written`, `auth_tx_id`, with
present-cells-only page/provenance agreement. Phase 0
changes the assertion definitions and re-proves
`IsAlgebra` plus every `MaySplit` helper; no runtime code
changes. The delta:

1. `pin tx key mode obs` (M1/M2) and
   `auth_key key prov mode_class pin_count` (K3):
   mode/observation fields on the pin, mode class
   (`None | Shared | Exclusive`) on the auth key;
   pin/provenance, pin/pin, pin/view and pin-by-class
   validity plus `AuthKey` self-consistency per
   section 3.1; helpers for grant (class set), upgrade
   (class `Shared → Exclusive`), validate learn
   (bundle+stripe+registry+master joined, K2), validate
   compare, mark, commit/undo/poisoned/duplicate marks
   (same join as learn), writer tie
   (bundle+stripe+registry, with Major-1 normalization of
   the tied key out of every other leaf and Major-B
   own-target range normalization in the same
   exchange; target `Keys(S)` → `Keys(S ∪ {k})`
   explicitly, `FullRange` downgrading only to
   `Keys((deposit ∩ old_range) ∪ {k})`),
   transactional leaf split activation
   (bundle+stripe+registry+master joined, Critical 1),
   release-one (class to `None`
   at empty). Helper statements name the joined fragments
   explicitly; a helper proved against a narrower whole
   does not discharge the call site.
2. `page_content` splits into `leaf_content`,
   `internal_content`, `orphan_page` (C4) with ownership
   range, header/range-known flags and tied sets inside
   the assertions (C1/C2); same-id capacity across the
   three variants; tied-only cell/separator agreement;
   absence as the tied pairwise rule; range disjointness
   and leaf/leaf tied agreement for `range_known`
   assertions only, `FullRange` absence versus tied
   presence included (J5), `tied_seps` absence as defined
   in section 3.3; the normalization
   functions as specs definitions over the assertion list,
   every `FullRange` downgrade intersecting the deposit
   keys with the assertion's pre-exchange known range
   `old_range` (latest Major 1; `deposit` is the
   pre-exchange deposit key set, so no stale
   out-of-range deposit key is newly tied)
   — tie normalization (remove `k` from every non-target
   leaf's tied set, `FullRange` containing `k` downgraded
   to `Keys((deposit ∩ old_range) \ {k})`), range
   normalization (clear `range_known`/`header_tied` on
   non-group assertions of the same kind, and for
   internal assertions the same level, overlapping a
   group range, `FullRange` downgraded to
   `Keys(deposit ∩ old_range)`), their leaf-activation
   composition
   (`Keys((deposit ∩ old_range) \ group_tied_keys)` on a leaf hit
   by both), the root-publication form of
   range normalization (non-group internal assertions at
   the new root level, Major A), and own-target range
   normalization for the writer/recovery tie (clear the
   target's `range_known`, downgrading `FullRange` to
   `Keys((deposit ∩ old_range) ∪ {k})`, when `k` lies outside
   the known range or the copied header disagrees,
   Major B) — with
   relaxation lemmas (`MaySplit` against any `others` the
   old whole admitted); helpers for lazy creation,
   load transition from any variant to the loaded variant
   with tied state empty (J2), writer tie and recovery tie
   (both tie-normalizing and own-target-normalizing),
   split activation in its three
   join forms — transactional leaf
   (bundle+stripe+registry+master, Critical 1), recovery
   leaf (registry+master under the precondition
   `auth_keys = ∅`), internal (registry+master, separator
   only, unchanged) — each with parent tied
   set partitioned by group range, absence ties included,
   only the triggering key/separator added, `FullRange`
   groups only from a `FullRange` parent (K1), chain form
   included, and tie+range normalization of same-kind
   (internal: same-level) non-group
   assertions in the same exchange with **no**
   registry-disjointness precondition;
   separator tie joined registry+master with the in-range
   precondition (section 3.3) and the exact effect of
   latest Major 2 — deposit entry for the posted key
   becomes the posted child, `Keys(S)` → `Keys(S ∪
   {key})` explicitly, `FullRange` stays `FullRange`,
   and the helper does **not** copy or update the
   header and does **not** set `header_tied`, its
   ensures stating header fields, `header_tied` and
   `range_known` unchanged — orphan
   creation/activation, recovery
   redo/undo tie (registry+master joined, J2,
   tie-normalizing and own-target-normalizing, target
   `Keys(S)` → `Keys(S ∪ {k})` explicitly).
3. `tree_shape root level epoch`: separators and leaf
   chain deleted (C1); validity only against master
   bound; helper for root publication joined
   registry+shape+master with orphan activation and
   Major-A range normalization of non-group internal
   assertions at the new root level (`range_known`/
   `header_tied` cleared, `FullRange` downgraded to
   `Keys(deposit separators ∩ old_range)`) in the same exchange,
   stated
   against the predecessor shape (`TreeShape(split_page,
   level, epoch)` → `TreeShape(new_root, level + 1,
   epoch + 1)`) — the helper is deliberately **not**
   idempotent or stale-tolerant, because serialization is
   provided by the prepared root's held write latch at the
   call site (Critical 2, sections 3.4/5.3), and a helper
   that silently absorbed a stale publication would mask
   exactly the interleaving the latch excludes; reservoir
   shape adjustment helper joined the same way inside the
   combined reservoir exchange, including `AuthKey`
   deposit reset and `page_bound` raised to at least
   `new_root + 1` (section 5.7).
4. `auth_tx_id` replaced by
   `auth_master next_tx active_set auth_keys known_pages
   page_bound` (C3/C4/M4): master validity ties per
   section 3.3; helpers for begin (active insertion, id
   allocation, view/agree split), end (active removal
   against `TxView(tx, [], ws)` for arbitrary
   duplicate-preserving `ws`, J4; pin exclusion by the
   one-way pin/view rule against the empty pinned list,
   write-set entries historical), first-grant key
   creation, page creation (orphan and lazy; plumbed in
   phase 5 only, with `known_pages = ∅` and no page
   assertions as the phases 1–4 interim invariant,
   Major 2), monotone
   `page_bound` update (never decreased, J2; seeded and
   reservoir-raised to at least `root + 1`).
5. `agree_synced s` replaced by `agree_session covered
   synced` with separate write/sync/learn advance helpers
   and scratch issuance at `(0, 0)` (M5).
6. `Prov` gains `unknown`; `tx_view` pinned entries gain
   mode/obs and `write_set` becomes duplicate-preserving
   with the last-entry before-image rule (M2).
7. `initial_part` defined: exactly
   `[AuthMaster(1, ∅, ∅, ∅, 2), AuthSession(0, 0, 0),
   AuthDbSession(∅), TreeShape(1, 0, 0),
   AgreeSession(0, 0), AgreeSession(0, 0)]`
   (master, both auth sessions, shape, and the two agree
   sources; the create path's root leaf assertion is
   created at wiring by exchange against `known_pages`
   **in phase 5 only** — in phases 1–4 `known_pages`
   stays empty and no root assertion is created,
   Major 2; section 5.7). Stage-B open exchange helper: from
   `initial_part` to any base part satisfying the
   section 5.7 shape — including
   `page_bound = max(effective page count, root + 1)` and
   `known_pages = auth_keys = ∅` — `MaySplit` against
   `others` excluded
   by capacity and master ties. The `open` requires over
   the supplied element (part exactly `initial_part`, name
   exactly `B::element_name`) is stated in section 7.1
   and is part of this delta's contract surface (M8).

Encoding discipline, from the prototypes: every encode
has a decode and an inverse lemma on bounded inputs,
proved by induction in `proofs/`; intermediate states
inside an operation get explicit named states in owner
invariants, because struct invariants are checked at every
field assignment, not only at lock release; helper methods
are shaped `&mut self` on the wrapped state with the mutex
layer thin, because guard-value field paths in proof
clauses do not connect to the dereferenced value without
extra lemmas (section 13).

Phase-0 gate: helpers proved; mutation checks — drop the
active-set tie (begin helper unprovable), drop the
`auth_keys` tie (first-grant creation unprovable), drop
the `known_pages` tie (page creation unprovable), drop
the exclusive-pin pairwise rule (phase-0 scratch
result: a writer update with a reader pin outstanding
stays refused even without it, because pin-by-class
agreement and the pin budget already exclude a shared
reader pin against an exclusive writer class; the
pairwise rule is retained as defense in depth, not as a
load-bearing rule, and this check now records that
redundancy rather than demonstrating load-bearingness),
drop tied-only agreement back to present-cells (load
transition helper or absence lemma must fail), drop the
absence rule (erase/get-absence lemma must fail), issue a
nonzero agree fragment by split (must be unprovable);
split activation tying a previously untied cell — a
`Keys(S)` parent yielding a `FullRange` sibling, or a
group tied set larger than the partitioned parent set
plus the triggering key — must be refused (K1), with the
mutation witness stated exactly: the untied key `k` is
**in `auth_keys`** in the master assertion of the whole
and `others` contains
`AuthKey(k, Committed(v'), None, 0)` with `v'` differing
from the deposit cell (or `Some v'` against a tied
absence), which composes with the old whole precisely
because `k` was untied and conflicts with the mutated
new whole; a witness with `k ∉ auth_keys` is excluded by
the master tie and proves nothing, so the check is void
without the membership. Leaf activation stated against
registry+master only must likewise be unprovable
(Critical 1), witness `others` =
`AuthKey(k, Committed(before), Exclusive, 1)` plus the
writer's exclusive `Pin(tx, k, Exclusive, Known(before))`
with `k ∈ auth_keys` and `tx ∈ active_set`, composing
with the old whole and conflicting with the newly tied
`new` cell; the same helper with the recovery
precondition `auth_keys = ∅` and no bundle/stripe must
prove, and the internal separator-only helper against
registry+master must prove unchanged. Tie and activation
helpers with normalization omitted must fail their
ensures: a stale other leaf tying `k` (writer/recovery
tie) or a same-kind (internal: same-level) non-group
`range_known` assertion overlapping
a group range (activation) is in the registry whole, so
the un-normalized helper leaves duplicate tied keys or
overlapping known ranges in its own output (Major 1);
the activation composition mutated to
`Keys(deposit ∩ old_range)` on an assertion hit by both
normalizations must likewise fail, resurrecting a group
tied key in a non-group leaf; a root-publication helper
with the Major-A normalization omitted must fail its
ensures against a stale `range_known` internal assertion
at the new root level in the registry whole, leaving
two same-level known ranges overlapping the new root's
whole range; and a writer/recovery tie helper with the
Major-B own-target normalization omitted must fail
against a target whose known range excludes `k` (tied
key outside its known range in the output) or whose
copied header disagrees with the assertion (known range
retained over a mismatched header); every downgrade
mutated to omit the `old_range` intersection must fail
(latest Major 1): tie normalization mutated to
`Keys(deposit \ {k})`, activation composition mutated
to `Keys(deposit \ group_tied_keys)`, root-publication
range normalization mutated to `Keys(deposit
separators)`, and own-target downgrade mutated to
`Keys(deposit ∪ {k})`, each against a witness assertion
whose deposit holds a stale key outside its old known
range — the mutated helper newly ties that key, which
`FullRange` never tied, and its ensures (tied set
exactly the intersected formula) refuse it; and a
separator-tie helper mutated to copy/update the header
or to set `header_tied = true` must fail (latest
Major 2) against a witness internal assertion with
`header_tied = false` and deposit header fields
differing from the image header, the mutated output
violating the header-fields/`header_tied`/`range_known`
unchanged ensures, while the unmutated helper proves
with `Keys(S)` → `Keys(S ∪ {key})` and header state
untouched;
`AuthKey` mode-class mutations must be refused: drop
pin-by-class agreement (a shared pin against class
`Exclusive`, or any pin against `None`, becomes provable
in scratch), drop class self-consistency (uncommitted
provenance in class `Shared`/`None`, or class `Exclusive`
with `pin_count ≠ 1`, becomes provable in scratch), then
restore (K3); learn and commit/undo mark helpers stated
against bundle+stripe only, and against
bundle+stripe+registry without master, must be
unprovable (K2).

## 5. Plumbing per module

### 5.1 `lock_manager.rt`

Stripes stay `Mutex<HashMap<String, LockEntry>>`; each
stripe struct additionally holds the stripe fragment
(`AuthKey` assertions for live entries and deposits alike)
and a runtime deposit key set mirroring which assertions
have no live holder entry. Tier B replaces the entry
halves with the assertion; runtime exact-provenance fields
(`prov_value`/`prov_before`/`prov_known`) are retained as
the exchange-construction shadow and must agree with the
assertion at every stripe-mutex boundary — the entry
invariant states the agreement, including `Unknown` ⇔
`prov_known = false` for a never-learned deposit.
`try_acquire` takes `&mut` bundle fragment (from the
requester's `TxState`, passed by `acquire_lock`) and
returns `Granted` / `AlreadyHeld` / `Denied(conflicting
holder)`, performing the section 3.1 exchanges. First
grant exchanges with `AuthMaster` (stripe → master order,
section 3.4); the lock manager holds an `Arc` to the
master state for this. `validate` performs learn/compare
as tabled: learn joins bundle+stripe+registry+master,
compare joins bundle+stripe (K2). The lock manager
therefore also holds `Arc`s to the pool registry state
and the master state, or learn/marks are sequenced in
`tx.rt` where all are reachable — phase 4 chooses by
which keeps the stripe → registry → master edge in one
place, and records the choice in the diff; in phase 4,
before page assertions exist, learn/marks join
bundle+stripe+master and the registry join is added in
phase 5 (section 9). `mark_*` (uncommitted, committed,
undo, poisoned-commit, duplicate) take the bundle
fragment and exchange with the K2 join, with
`mark_uncommitted` sequenced after the WAL append and
before the tree put/erase (section 3.1); release takes
the bundle fragment and exchanges bundle+stripe with the
class transition; the runtime provenance fields
move in the same critical section. Release-to-empty
removes the holder entry and records the deposit key; the
assertion is never dropped. Deposit memory is keys only,
proportional to distinct keys ever locked. Stripe index,
No-Wait rule and holder transitions are unchanged;
`grantable`/`merged_holders`/`without_holder` contracts
are reused verbatim, now also discharging the runtime
mode facts that set `pin_count` and pin mode correctly.
They are not the frame argument; validity is.

### 5.2 `tx.rt` / `db.rt`: bundle in `TxState`, shadow in the handle, begin and finishing paths

The authoritative per-transaction ghost state — `Pin`
assertions and the `TxView` assertion in the bundle
fragment — lives in `TxState`, behind the mutex every
finishing path already takes: `Tx` methods, read-only
`Drop`, writing `Drop` (pending-undo marking), shutdown
force-abort over the registry snapshot, and pending-undo
retry by rollback or shutdown. `abort_transaction(inner,
&mut TxState)` therefore always has the bundle, whether
the handle is live in another thread, dropped, or driving
the abort itself. The registry needs no deposit slot.

The `Tx` handle carries only runtime shadows: id,
`durable_end`, `synced_shadow`, the `AgreeSession`
fragment (monotone, droppable, harmless stale), and the
pinned-view shadow plus view-valid flag (Tier A, landed).
Temporal ensures are over the shadow; the correspondence
check and generation invalidation that make the shadow
honest are landed Tier A mechanisms and are unchanged,
except that the `TxState` pinned map they check against
is now also the bundle invariant's mirror (pinned keys =
pins held, modes and obs equal, `lock_keys` = pinned keys,
write-set keys ⊆ exclusive pinned keys while active or
aborting).

Bundle state machine, named in the `TxState` invariant as
an explicit disjunction discriminated by phase and a
bundle-state field, because invariants are checked at
every field assignment:

- `PresentActive`: bundle fragment present, phase
  `Active`. Pins return one by one only on finishing
  paths, which first move to `PresentFinishing`.
- `PresentFinishing`: bundle present, phase `Committed` /
  `Aborted` / `Aborting` with finishing in progress or
  pending undo retained. Pending undo stays here across
  retries; the bundle is not ended.
- `AbsentEnded`: bundle fragment exchanged back to
  `AuthMaster`, `tx ∉ active_set`. Every entry point
  treats this as already-finished (closing error, no-op
  in `Drop`), never as a state to split a new bundle into.
  The end exchange runs exactly once, guarded by the
  state transition under the `TxState` mutex; a second
  finishing attempt observes `AbsentEnded` and exchanges
  nothing.

**Begin (M4).** `Db::begin` no longer allocates from a
separate `AtomicU64`. Sequence: lock lifecycle; if closing
or closed, fail `DbClosed` consuming no id; check poison
(sticky WAL error; lifecycle → append-mutex brief edge,
section 3.4) and fail consuming no id; exchange with
`AuthMaster` under the lifecycle mutex — allocate
`id = next_tx` (or fail `Corrupt` in the exhausted state,
consuming nothing), insert `id` into `active_set`, split
out `TxView(id, [], [])` into the new bundle fragment and
`AgreeSession(0, 0)` into the handle; construct `TxState`
with the bundle; register it; unlock lifecycle. Because
registration and the master exchange are inside the same
lifecycle hold that shutdown's `set_closing` + snapshot
serialize against, a begun transaction is either in
shutdown's force-abort snapshot with its bundle, or begin
failed before any exchange. There is no
registered-but-no-bundle or bundle-but-unregistered
window. The seed is `seed_after_wal` as today, installed
in the master at stage-B open; `next_tx` increments
checked, exhaustion is `next_tx = u64::MAX + 1` in ghost
terms with runtime mirror `None`, and begin then answers
`Corrupt` forever rather than wrapping to 0. Behaviour
difference from today, stated in section 14: a failed
begin (closing, poisoned, exhausted) consumes no id.

**Finishing paths (M3), exhaustively.** "End exchange" is
the joined bundle+master exchange that removes `tx` from
`active_set` against `TxView(tx, [], ws)` for arbitrary
duplicate-preserving `ws` (J4) with all pins already
returned: a writing commit does not pop its write-set
entries, so the view at end carries them as history, and
requiring `ws = []` would make the commit end exchange
unprovable as stated. A hypothetical outstanding pin in
`others` conflicts with the empty pinned list by the
one-way pin/view rule, which is the exclusion the end
helper needs; `ws` keys remain tied to `auth_keys` by
master validity and no uncommitted provenance for `tx`
composes with the master after the marks above. Shadow clearing and generation increment
are runtime handle/state effects as landed; the handle
shadow is cleared by the finishing method itself or, for
force-abort, on the handle's next call via generation
mismatch.

| Path | Provenance / pin completion | End exchange |
|---|---|---|
| Commit `Ok`, writing | Commit record appended, `flush_exact` with handle agree; `mark_committed_keep` per write-set entry (duplicates idempotent); all pins released | Yes, after releases |
| Commit `Ok`, read-only | No record, no flush; pins released (shared, committed-or-unknown prov) | Yes |
| Commit append failure (poisoned) | `mark_committed_keep` per write-set entry before release (committed-or-poisoned class; poisoned observations excluded by `check_usable`); pins released; no runtime undo | Yes |
| Commit flush failure (poisoned) | As append failure; agree fragment keeps pre-flush synced value | Yes |
| Rollback, active | `abort_transaction`: Abort record if owed, undo steps with marks (section 3.1), pins released | Yes, on undo completion |
| Rollback retry, `Aborting` | Resumes retained undo; Abort record appended at most once (`abort_record_done`) | Yes, on completion; no exchange on a further pending-undo failure |
| Abort from conflict / validate mismatch / scan denial / tree apply failure / corrupt observation | Same `abort_transaction` path as rollback | Yes, on completion; pending undo retains bundle |
| Put per-operation `ValueTooLarge` | Not a finishing path: pin retained, transaction active | No |
| `Drop`, read-only active | Pins released in `Drop` (stripe exchanges, no I/O); phase `Aborted` | Yes, in `Drop` (master exchange is ghost-only, no I/O; ordering `TxState` → stripe → master as tabled) |
| `Drop`, writing active | Marked `Aborting`, abort record owed, write set and pins retained; no undo attempted (Drop does no I/O) | **No** — bundle retained for shutdown force-abort or rollback retry through the registry |
| `Drop`, already `Aborting` | No-op; bundle retained | No |
| `Drop`, committed/aborted/ended | No-op | No (already ended exactly once) |
| Shutdown force-abort, active or aborting, undo completes | `abort_transaction` through `TxState`, live idle handle included; handle shadow/agree stale afterwards | Yes |
| Shutdown force-abort, undo fails (pending) | Bundle retained, shutdown stops before write-back/checkpoint (H1 gate unchanged), retry resumes | No, until a retry completes |
| `abort_transaction` on already `Aborted` | Runtime no-op as today; bundle already `AbsentEnded` | No second exchange |
| `abort_transaction` on `Committed` | `TxNotActive` error as today; no exchange | No |
| Last `Db`/`Tx` handle drop without shutdown | Drop does no I/O; dirty pages and unflushed WAL buffer are lost as today; bundle fragments drop with `TxState`/`DbInner` when the last `Arc` goes. No end exchange is performed and no claim is made across the drop; recovery at next open is the loser-undo path. | No |

Poisoned commit, `BufferFull` abort, residual
split-placement `ValueTooLarge` and every other finishing
path in `08` section 1.4 complete or retain the bundle
exactly as they retain locks today; the audit table is
`09` section 6.2's transition coverage extended with the
bundle column above. Panic paths: fragment types are
`Drop` without panicking and without I/O, so drop order
cannot introduce the `Drop` + `requires claim` problem
`07` section 4 solved for files. `Tx::from_parts` is
removed or made `pub(crate)` taking state and id only,
with the id checked against `TxState` under the mutex at
first use.

### 5.3 `tree.rt`: split activation, separator posting, root installation, scan

`Tree<B>` holds the `TreeShape` fragment under its own
shape mutex. The root latch remains `RwLock<PageId>` for
the runtime id only (C1): read side copies the id, write
side in `swap_root_page_id` holds across the meta
`set_root` write, and no ghost state is guarded by it.
Everything in this section that creates or transitions a
page assertion — orphan creation, split activation,
separator tie, root publication — is **phase-5 plumbing**
(Major 2): in phases 1–4 `known_pages = ∅`, the registry
fragment is empty, and allocation, split, posting and root
installation run exactly as today with no page assertion
created and no activation exchange. The root-installation
latch hold below is likewise a phase-5 change, landed with
the publication exchange it serializes.

`locate` ensures the returned page's image range contains
the key — `low ≤ key < high` where `low` is the previous
page's high key along the descent/move-right path and
`high` is the returned page's image high key — and its
level is the stop level. This is derived per descent step
from validated image headers under latch, not from
`TreeShape` and not from deposit ranges, so it holds for
untied internal pages and unposted siblings alike.
`get`/`lookup` ensure the result is the cell observed
under the leaf read latch, stated over the caller's pin
fragment passed from `TxState`; exactness against
provenance is established at the subsequent validate
(compare or learn), and the composed ensures are section
6.2's. `put`/`erase` ensure the registry-fragment
transition tying the applied key — target `Keys(S)`
becoming `Keys(S ∪ {k})` explicitly, tie normalization
of other leaves downgrading `FullRange` to
`Keys((deposit ∩ old_range) \ {k})`, and Major-B
own-target range normalization of the leaf tied in
(downgrading `FullRange` to
`Keys((deposit ∩ old_range) ∪ {k})`; section 3.3) —
and split activation below. Scan ensures are per-entry exact
`ObservedOk`, strictly ascending keys, no duplicates,
every key in range, every value validated at its pin
moment under the leaf read latch. A snapshot-equality
scan theorem is false under phantom semantics and is not
claimed. The scan visitor holds `TxState` (outer), the
leaf read latch, and takes stripe (grant/validate) and,
on learn or first grant, registry/master in the section
3.4 order; force-abort waits for the scan on the state
mutex, as it waits for any operation.

**Split activation (C1/C4).** The ghost sequence mirrors
the runtime publication points, never ahead of them:

1. Allocate: `meta.allocate_page` under the meta mutex
   (meta page write inside, counter rollback on failure).
   Only after it returns `Ok(id)` does the orphan-creation
   exchange run (registry + master: `id` added to
   `known_pages`, `OrphanPage(id)` asserted,
   `page_bound` raised to `max(page_bound, id + 1)`).
   Orphan creation is phase-5 only (Major 2); before phase
   5 allocation creates no assertion and `known_pages`
   stays empty. A failed allocation reuses the
   id later with no ghost trace, exactly as the allocator
   intends. Concurrent allocations exchange in any order;
   `known_pages` membership, not counter order, is the
   exclusion.
2. Build: `fetch_new` zero-fills a frame (eviction
   write-back of the victim proceeds as today, under the
   split latch; section 3.4 edge), the sibling image is
   constructed exact from the merged sequence. The
   assertion stays `OrphanPage` throughout the build: the
   page is unreachable, and no content claim is made for
   it yet. Any failure here — `BufferFull`, cell-insert
   `Corrupt`, chain partition failure after some siblings
   are built — leaves built siblings as orphans and the
   parent image untouched, matching today's runtime
   outcome.
3. Activate: parent image rewritten to its half with the
   right link naming the sibling (chain form: every
   sibling built first, then the parent rewritten naming
   the first sibling), and in the same latch hold the
   joined activation exchange transitions the
   parent assertion to its shrunken half and each sibling
   `OrphanPage → LeafContent` (or `InternalContent`). The
   join is by split kind (Critical 1): a transactional
   **leaf** activation joins **bundle+stripe+registry+
   master**, mutexes taken in the order `TxState` (already
   held) → leaf write latch (already held) → stripe →
   registry → master, because activation newly ties the
   triggering key and its `AuthKey`/`Pin` must be in the
   exchanging whole — against registry+master alone the
   exchange is not `MaySplit`, witness in section 4. A
   **recovery** leaf activation joins registry+master
   under the precondition `auth_keys = ∅` (section 5.7:
   no bundle or stripe exists, and the master tie excludes
   every hypothetical `AuthKey`/`Pin`). An **internal**
   activation joins registry+master unchanged: only a
   separator is newly tied and no provenance assertion
   interacts with it; the caller's `TxState` mutex may be
   held, but the bundle fragment is not joined into the
   exchange whole and no stripe is taken.
   Sibling ranges are exact (`[split_key, old_high)`,
   chain groups likewise). Tied state is **partitioned,
   not constructed** (K1): each group's tied set is the
   parent's previously tied set restricted to that
   group's range — absence ties included, so a tied
   absence for an upper key moves to the sibling and
   leaves the parent — plus only the triggering key in
   its group, tied with the applied presence/value
   agreeing against the already-marked uncommitted
   provenance (for an internal split, only the separator
   whose posting caused the split, if it lands in a
   group). `FullRange` groups arise only if the parent
   was `FullRange` (which requires its range known; the
   groups' ranges are then exact and the partition of
   the full range is `FullRange` per group). A `Keys(S)`
   parent — the loaded-stale case — yields `Keys` groups
   however exact the sibling ranges and however exactly
   the images were copied: untied cells copied into the
   sibling claim nothing, and no absence is claimed for
   an untied upper key. The parent's high key becomes
   the split key exact in the image; its assertion range
   is known after activation only if it was known before
   (or the parent was `FullRange`), and an unknown low
   bound must not be asserted as `-∞` against a left
   sibling's known range. Activation is atomic in ghost
   state: there is no composition in which a previously
   tied upper key is tied in both parent and sibling, or
   in neither while a committed provenance for it
   composes — absence for previously tied upper keys is
   satisfied by the sibling assertion from activation
   onward, before any separator is posted; absence for
   untied upper keys is not claimed until validate
   compare/learn or a writer tie. The same activation
   exchange runs the Major-1 normalizations over the rest
   of the registry, with no disjointness precondition
   assumed or checked against a shadow, and every
   `FullRange` downgrade intersecting the deposit keys
   with the assertion's old known range (latest
   Major 1): group tied keys
   (partitioned keys and the triggering key) are removed
   from every non-group leaf's tied set, a `FullRange`
   non-group leaf containing such a key downgrading to
   `Keys((deposit ∩ old_range) \ group_tied_keys)`; and
   any non-group
   assertion of the same kind as the groups — internal
   groups: at the groups' level — whose `range_known`
   range overlaps a group
   range has
   `range_known` and `header_tied` cleared with
   `FullRange` downgraded to `Keys(deposit ∩ old_range)`. The
   two compose as one function on a leaf activation: a
   leaf hit by both
   ends at `Keys((deposit ∩ old_range) \ group_tied_keys)`, with
   `group_tied_keys` the union of the groups' tied keys,
   so the range downgrade never resurrects a group tied
   key the tie normalization removed. Both
   normalizations only relax the non-group assertions, so
   activation remains `MaySplit` against any `others` the
   old whole admitted, and the registry disjointness
   invariants hold of the output by construction.
4. Post: both pages unlatched, separator posted by
   re-descent to the parent internal node (write latch on
   that node only), or root installation if the split
   node is still root. Posting ties the posted separator
   in the internal assertion by an exchange joining
   **registry+master**, mutexes taken in that order under
   the node's write latch, under the in-range
   precondition (separator key in the node's image range
   under the write latch, and in the assertion range when
   `range_known`; section 3.3), and ties only the
   separator (latest Major 2): the deposit entry for
   the posted key becomes the posted child,
   `tied_seps = Keys(S)` becomes `Keys(S ∪ {key})`
   explicitly (`FullRange` stays `FullRange`), and the
   exchange does **not** copy or update the header and
   does **not** set `header_tied` — header fields,
   `header_tied` and `range_known` are unchanged, a
   previously false `header_tied` staying false; it
   changes no leaf assertion and no shape assertion. Posting failure (duplicate
   separator `Corrupt`, split of the parent recursing
   through the same activation protocol) leaves the
   sibling reachable by right link and tied; the tree
   remains B-link correct, as today.

Internal split is the same protocol at its level: sibling
orphan at allocation, exact separator construction,
activation joined with the node assertion at
registry+master (separator-only, Critical 1 unchanged),
moved-up separator posted by re-descent. Chain forms
allocate every sibling id first (orphan exchange per id as
each allocation succeeds), build one guard at a time, and
activate all groups in one joined exchange at parent
rewrite — bundle+stripe+registry+master for a
transactional leaf chain (one triggering key, one stripe),
registry+master under `auth_keys = ∅` for a recovery leaf
chain, registry+master for an internal chain — tied sets
partitioned and non-group assertions normalized as above.
Signature shape: phase 5 threads the activation join
through the tree call path rather than reconstructing it
at the split site — `split_leaf` and `split_leaf_chain`
gain an activation-context parameter (shape:
`split_leaf(&self, leaf, merged, stamp, ctx: &mut
LeafActivationCtx<B>)`, forwarded unchanged to the chain
form) carrying, for a transactional split, the `&mut`
bundle fragment borrowed from the caller's held `TxState`
guard and the stripe access path (lock manager plus
triggering key, the stripe mutex itself taken only at
activation, in the order above), and, for a recovery
split, the explicit no-bundle/no-stripe variant whose
helper precondition is `auth_keys = ∅`; `Tree::put`
takes the same context from its transactional or
recovery caller, and `split_internal`/
`split_internal_chain` take no such context, their
activation joining registry+master only.

**Root installation (Critical 2: latch-serialized
publication).** Prepare the new root as an orphan
(allocation exchange), and **hold the prepared root's
frame write latch continuously from `fetch_new`
construction through the durable flush, the swap, and the
publication exchange**; it is released only after
publication completes, or after a flush/sync/swap failure
decides the page is an orphan. The split parent's latch is
already dropped before posting, so the prepared latch is
the only frame latch held. Concretely, replacing today's
drop-guard-then-`flush_page` sequence: build the exact
internal image under the write guard; flush it with the
write-back-under-write-guard variant (section 5.4: image
copied from the held guard, WAL flush, DB write, dirty
clear under pool state briefly and the guard's
`dirty_requested` cleared on success, so the guard's
later drop does not re-mark the flushed page dirty,
**no frame re-latch** —
landed `flush_page` re-latches read-side and must not be
called under the held write latch) plus `sync_db` as today
(C1 ordering: root page durable before meta names it);
then `swap_root_page_id` under the root latch write side,
prepared latch still held; on swap success, with the root
latch released and the prepared latch still held, the
joined registry+shape+master exchange, mutexes taken in
that order, activates
`OrphanPage → InternalContent` full-range tied over the
whole range (the new
root image is constructed exact from known separators,
so this whole-page tie is by construction, K1),
range-normalizes the rest of the registry at the new
root level in the same exchange (Major A, exactly as
activation range normalization: every non-group internal
assertion at level + 1 whose `range_known` range
overlaps the new root's whole range — that is, every
`range_known` internal assertion at that level other
than the new root — has `range_known` and `header_tied`
cleared, with `FullRange` downgraded to
`Keys(deposit separators ∩ old_range)`, retaining in-range
presence ties and dropping absence ties, tying no
out-of-range deposit separator (latest Major 1);
leaves and internal
assertions at other levels are untouched, and the
normalization only relaxes, so publication remains
`MaySplit` against any `others` the old whole admitted),
and
publishes `TreeShape(new_root, level + 1, epoch + 1)`
against the predecessor shape, with
`new_root ∈ known_pages` and `new_root < page_bound`
decided against the actual master assertion in the
whole; only then is the prepared latch released.
Serialization argument: a descent that copies the new root
id after the swap blocks on the prepared root's write
latch, so it cannot latch, split or re-install above the
new root before publication; a contender prepared above
the old root fails the swap's expected-root check and
publishes nothing. Shape publications therefore occur in
swap order, each against its predecessor shape, and the
publication helper needs no idempotent/stale-tolerant form
(section 4). Between the runtime swap and the ghost
exchange no descent can observe the new root image at all
(it waits on the latch), so locate ensures are unaffected
and the orphan assertion's silence in that window is
unobservable. The observable cost is bounded waiting:
descents to the new root and flush-all write-back of the
prepared page wait across the flush/sync/swap/publication
sequence; before the swap the page is unreachable and the
held latch contends with nothing but flush-all. Lock
edges are audited in section 3.4. On swap failure (root
changed meanwhile) or flush/sync failure, the prepared
latch is released with no publication exchange and the
page stays `OrphanPage` forever —
excluded from range disjointness against the winning
root, from map assembly, and from recovery (never
fetched). This is the orphan exclusion C3/C4 require, in
operation and at open alike.

### 5.4 `buffer_pool.rt`: registry fragment, load transition, write-back

The pool holds the page registry fragment under its
registry mutex — **parked empty through phases 1–4**,
with `known_pages = ∅` and no page assertion created by
fetch, allocation, create/rebuild wiring or recovery
(Major 2); every mechanism in this section that creates or
transitions a page assertion is phase-5 plumbing — plus
runtime mirrors the exchanges need:
per-page tied sets and deposit cells/separators are
reconstructed from the assertion at exchange time where
the specs encoding allows, or mirrored in runtime maps
keyed by page id where it does not; phase 5 chooses and
the invariant states the mirror agreement. Normalization
is not a whole-registry scan: the registry runtime mirror
also carries **reverse indexes** — a tied-key index
(key → leaf page ids tying it by `Keys(S)`) and a range
index keyed by kind and, for internal assertions, level
(`range_known` ranges, `FullRange` ranges included, which
is how a `FullRange` leaf containing `k` is found) — so
the assertions a tie, activation or root-publication
normalization must touch are looked up, not searched
for. The bound, with `P` known pages, `a` assertions
actually normalized and `D` the total deposit size of
the `FullRange` assertions downgraded (materializing
each intersected `Keys` set and inserting its keys
into the tied-key index): every index lookup, removal
and insertion is a `log P`-factor operation (the
tied-key index is keyed by key, so read `log P` as
logarithmic in the index size, bounded by total tied
keys plus known pages), and no term below drops that
factor. A writer/recovery tie costs
`O((a + D + 1) log P)`: one tied-key/range lookup for
`k`, one index update per normalized assertion, and
one insertion per key of each downgraded intersected
set. An activation with `g` groups costs
`O((|group_tied_keys| + g + a + D + 1) log P)`: one
lookup per group tied key, one range-index lookup per
group range, one update per normalized assertion,
insertions as above. Root publication costs
`O((a + D + 1) log P)`, `a` there being the
`range_known` internal assertions at the new root
level: one range-index lookup enumerating them, then
one update per assertion and insertions as above. No
normalization holds the registry mutex for work
proportional to `P` or to the total tied keys of
unaffected pages. The one exception is not a
normalization: the reservoir adjustment between open
attempts (section 5.7) resets every page assertion's
tied state and clears `range_known`, so the reverse
indexes are rebuilt empty for the next attempt (the
failed attempt's pool mirror is dropped with its inner
and the next attempt's pool starts with both indexes
empty, reflecting the reset assertions exactly), at
cost proportional to `P` plus the total tied keys
being dropped — open-path, single-threaded, once per
attempt, and stated here so the bound above is never
read as covering it. The indexes are runtime mirrors
only, never ghost state: the registry invariant states
they reflect exactly the assertions' tied sets and
`range_known` ranges by kind/level, every exchange that
changes a tied set or a known range updates them in the
same registry critical section, and index memory is
proportional to total tied keys plus known pages. Frames
themselves hold no fragment; a `PageGuard` carries the
page id, mode, and a snapshot model of the page assertion
taken under the registry mutex after the latch is acquired
(frame latch → registry edge, section 3.4; a snapshot
taken before latching could predate a writer's tie
exchange). A read guard's snapshot is the assertion model
**as of latch acquisition**, and its stability is stated
exactly: every transition that strengthens or rewrites a
page's own assertion requires either its write latch held
(writer tie, split activation, separator tie) or its pin
count zero under pool state (load transition, orphan
activation of an unreachable page), and a guard pins the
frame — but normalization is a relaxing transition
performed by *another* page's tie or activation exchange
or by root publication at this page's level (Major A),
and it can remove a key from this page's tied set,
downgrade its `FullRange`, or clear its `range_known`
while a read guard is held. A read snapshot therefore
never claims currency of the tied set or known range;
ensures quantify over it as a historical model, and any
tied claim an operation relies on is re-established at its
own validate compare/learn or tie exchange, not read off
the snapshot. Normalization only relaxes, so no snapshot
claim becomes false of the image under the latch; it can
only become stronger than the current assertion. A **write
guard's snapshot is refreshed after every registry
exchange the guard performs** — writer tie, split
activation (parent guard refreshed to the shrunken
assertion; each sibling guard is created with the
activated sibling assertion as its snapshot), separator
tie, load transition — by re-reading the assertion model
under the registry mutex before the exchange's ensures
are stated or the guard is used again; ensures after a
mutation quantify over the refreshed snapshot, never the
pre-exchange one, and a stale snapshot is not retained
across an exchange for later comparison. Read guards
expose the snapshot for ensures; write guards exchange
through the pool registry method while holding the write
latch. The registry owner invariant states completeness
(exactly one page assertion per `known_pages` id; vacuous
while `known_pages = ∅` in phases 1–4) and
leaf tied-set disjointness (distinct leaf assertions'
tied key sets are disjoint, a `FullRange` range counting
as its tied set), maintained **by construction** —
activation partition plus tie/activation normalization of
non-group and non-target leaves in the same exchange
(Major 1), writer/recovery tie normalization including
the target's own known range (Major B), root-publication
range normalization at the new root level (Major A),
load
transition to tied-empty, and orphan exclusion — never
assumed against a stale duplicate tie or an overlapping
known range; learn
and mark exchanges rely on it together with the master
join (K2/J5).

`fetch` on a hit: pin under pool state, latch after
releasing it, snapshot from the registry (phase 5; in
phases 1–4 there is no assertion and no snapshot claim).
`fetch` on a
miss: claim and victim reservation as today (F1/F3
protocol unchanged), victim write-back, remap, load and
validate image, then — before clearing the loading flag —
the registry exchange, joined with master (phase 5 only;
phases 1–4 create no assertion here and `known_pages`
stays empty): if the page
is unknown, lazy creation (`known_pages` insertion,
`page_bound` raised monotonically to `max(page_bound,
id + 1)`;
assertion is leaf or internal by the loaded image's
type/level, tied state empty, header untied, range
unknown, deposit cells/separators from the loaded image
claiming nothing); if known, load transition from
whatever variant the assertion currently is — leaf,
internal or orphan — to the loaded variant with tied
state empty, header untied, range unknown, deposit from
the loaded image, `known_pages`/`page_bound` unchanged
(J2). Load failure (`Corrupt` checksum/structure, short
read) creates no assertion and adds nothing to
`known_pages`; a known page's tied state is reset at
claim time, before the load attempt, so a failed load
cannot leave stale tied claims for the next successful
load to inherit, and the variant transition then happens
at the successful load exchange. The claim-time reset
ordering is exact, and the claim point is named as
landed: under the pool state mutex the victim frame's
`evicting` flag is set, its pin count is set to 1, and
the page-table claim `table[target] = frame` is inserted
while the victim's old page stays mapped (the F1/F3
reservation; the `loading` flag is set only later, at
remap, and naming it as the claim point would misplace
the reset after victim write-back). Then **pool state
is released before
registry → master are taken** for the reset exchange
(tied state emptied, header untied, range unknown, variant
unchanged), then pool state is re-taken to proceed with
victim write-back/remap/load under the still-held claim;
if victim write-back then fails and the claim is unwound
(table entry removed, `evicting` cleared, pin released),
the already-run reset stands — it only relaxed the
target assertion, so no stale tied claim is restored by
the unwind. The reset is a load-claim mechanism only:
`fetch_new`'s claim for an allocated id changes no
assertion, the orphan assertion included.
No registry or master acquisition happens while pool state
is held (section 3.4: there is no pool-state → registry
edge), and the claim held across the release
excludes any second fetch, eviction or latch of the page
meanwhile. `fetch_new` for an allocated id requires the
orphan assertion to exist (allocation exchange precedes
it, section 5.3; phase 5 only — in phases 1–4 no orphan
assertion exists or is required) and changes no assertion;
the caller builds the image and activation follows. Eviction
deposits nothing new: the assertion stays in the registry
fragment, tied state intact, until a later load
transition resets it (any variant to the loaded variant,
J2).
Load ensures state the loaded variant and tied-empty
snapshot; no ensures quantifies over the pre-load
variant. Registry assertions are retained for the life
of the `Db`:
dropping one would make the page's later writer tie or
learn exchange unprovable in the same way fragment
creation on load is, so retention is not optional in
Tier B. Memory is page ids, tied sets and deposit
cells/separators for known pages — proportional to
distinct pages ever routed to, stated in section 14.

Write-back calls `flush_exact(page_lsn, &mut scratch)` on
`Arc<LogManager<B>>` directly (`dyn WalFlusher` removed,
section 3.2) with a per-call scratch agree fragment, then
`write_page` exchanging `AgreeDbWritten`/`AuthDbSession`;
ensures are the ordered conjunction of section 3.2. It
holds no DB fragment across the WAL flush and changes no
page assertion (dirty flag clearing is runtime meta; the
assertion `dirty` mirror is updated at the next registry
exchange for that page, and no ensures rests on its
freshness between exchanges — phase 5 either updates it
in the dirty-clear critical section via a registry
exchange under the frame read latch, or drops `dirty`
from the assertion; the choice is recorded, not assumed).
Clock eviction, pin counts and latch modes are unchanged;
`pick_victim_locked` ensures gain "victim unpinned" in
fragment terms, closing the existing `TODO(proof)` there.
One write-back variant is added in phase 5 for root
installation (Critical 2): write-back under a held frame
**write** guard, used only for the prepared root. It
copies the image from the guard, splits its scratch agree
fragment from the pool source, runs `flush_exact(page_lsn)`
and the DB write exchange exactly as ordinary write-back,
clears dirty under pool state briefly, and on success
clears the guard's `dirty_requested` flag — the flushed
image is exactly the guard's image, the write latch is
held throughout so nothing mutates it between copy and
clear, and without the clear the guard's drop would
re-mark the just-flushed page dirty through
`unpin(dirty_requested)`; on flush/write failure
`dirty_requested` is left set, so drop still marks the
page dirty, and any mutation after a successful flush
must `mark_dirty` again through the usual stamp path —
all without
re-latching the frame, which landed `flush_page` does
read-side and which would self-deadlock under the held
write latch. Its ensures are the same ordered conjunction;
its lock edges (prepared write latch → pool agree source /
log flush / DB wrapper / pool state) are audited in
section 3.4. Ordinary write-back under a read latch is
unchanged.

### 5.5 `log_manager.rt` / `disk.rt`

As section 3.2. `DiskManager<B>` takes the
`AuthSession`/`AuthDbSession` fragments split from the
stage-B base part at wiring and places them in the WAL/DB
wrappers; wrapper invariants tie assertion components to
the runtime shadows (`base`/`covered`/`synced`,
written-page set) with named intermediate states per
section 5.2's discipline. Every disk method that touches
a file exchanges with the corresponding auth fragment
inside the wrapper mutex — write and sync meetings
separate for WAL, learn meeting on the already-flushed
path, per-path table in section 3.2. `append` ensures
record occupancy (existing) plus, on spill/direct write,
the scratch-agree write meeting; fitting appends meet
nothing. Sticky-error paths preserve wrapper invariants
and leave auth assertions at their last meeting values,
with ensures stating the error case explicitly.
`wal_set_len` is sealed and pre-publication only
(section 3.2); `set_wal_end` resets wrapper shadows to
`valid_log_end` before publication. Recovery/open paths
that sync before `Db` publication use a per-call scratch
agree fragment directly (single-threaded phase).

### 5.6 `log_record.rt` / `page.rt`

Pure-codec lemmas, no fragments: encode/decode round-trip
for legal records and meta pages, page invariant from
successful validation (cell order, non-overlap, keys below
high key, level/type match — validation already runs on
every load; the missing piece is the ensures that a
validated image satisfies the abstract page invariant,
which tied-state construction needs), cell
insert/delete/split content transitions over
`LeafData`/`SepData` lists. Prerequisites for sections
5.3/5.7; can land early and independently. The
validated-page invariant is about the image's internal
structure, not about equality with any deposited image; it
does not close the load boundary, and no wording may
present it as doing so.

### 5.7 `recovery.rt` / open paths: two-stage construction

Recovery construction is two-stage (C3). Stage A is
today's analysis and validation, unchanged: WAL analysis
before the meta page is trusted, meta decode, effective
page count `max(meta.page_count, file_pages)`, root
checksum/structure pre-check, WAL prefix sync, tx seed.
Stage B constructs ghost state and runs redo/undo, in
this order:

1. **Base exchange.** The supplied element's whole
   fragment, whose part is exactly `initial_part`
   (section 7.1 requires), is exchanged to the base part:
   `AuthMaster(next_tx = seed, active = ∅, auth_keys = ∅,
   known_pages = ∅,
   page_bound = max(effective page_count, root + 1))` —
   the `root + 1` term makes shape validity
   `root < page_bound` hold in the base part even when the
   effective page count does not cover the root id read
   from the meta page,
   `AuthSession(base = covered = synced = valid_log_end)`
   (0 for a fresh database), `AuthDbSession(∅)`,
   `TreeShape(root = meta.root_page_id, level = root
   image level, epoch = 0)`, and the two agree sources.
   `MaySplit` against `others` is excluded by capacity
   (duplicate auth/shape assertions) and master ties: a
   hypothetical pin/view assertion composes invalidly with
   the initial master (active set empty), a hypothetical
   `AuthKey` or pin for any key likewise (auth-key set
   empty, section 3.3 pin tie), a hypothetical page
   assertion likewise (known-page set empty), and a
   hypothetical nonzero agree assertion conflicts with the
   initial auth sessions. No key or page enumeration
   happens here.
2. **Wiring.** Fragments split to their owners
   (section 3.4). **Phase 5 only** (Major 2): create path
   root leaf page 1 is constructed exact by the create
   code, so its assertion is created tied `FullRange` with
   empty cells by a registry+master exchange against
   `known_pages` at wiring (constructed exact, K1
   exception), `page_bound` already covering `root + 1`
   from the base exchange; rebuild path, same for the
   fresh root leaf; existing path, no page assertion yet,
   root included. In **phases 1–4** none of these
   assertions is created on any path: the registry
   fragment is parked empty, `known_pages = ∅` throughout
   wiring, recovery and publication, and the interim
   invariant of section 3.3 holds.
3. **Redo/undo.** `run_recovery` / `replay_committed`
   apply images through the tree as today. In phases 1–4
   this creates no page assertion at all (Major 2:
   `known_pages = ∅`, recovery-lazy creation is phase-5
   plumbing, and no recovery claim wording attaches until
   then). From phase 5: routed fetches
   lazily create untied page assertions (section 5.4);
   applied put/erase ties the applied key by a
   registry+master exchange with Major-1 tie
   normalization (another leaf's `FullRange` downgrading
   to `Keys((deposit ∩ old_range) \ {k})`, latest
   Major 1) and Major-B own-target range normalization
   (target `Keys(S)` becoming `Keys(S ∪ {k})`
   explicitly; the target's `range_known` cleared,
   `FullRange` downgraded to
   `Keys((deposit ∩ old_range) ∪ {k})`, when the applied
   key lies outside its known range or the copied header
   disagrees with the assertion; section 3.3)
   (J2: recovery has no bundle
   or stripe fragment to join — no transaction is active
   and no `AuthKey` deposit is created — so master is
   what excludes a hypothetical page assertion at the
   tie, as at learn); splits activate with partitioned
   tied sets (K1: a recovery split of a loaded-stale
   parent ties no more than the parent had tied plus the
   applied key), a recovery **leaf** activation joining
   registry+master under the explicit precondition
   `auth_keys = ∅` (Critical 1: the master tie then
   excludes every hypothetical `AuthKey`/`Pin`, which is
   what the transactional bundle+stripe join provides in
   operation) and an internal activation joining
   registry+master unchanged, both with tie+range
   normalization of same-kind (internal: same-level)
   non-group assertions (activation downgrades
   intersecting deposit keys with `old_range`, latest
   Major 1, composing to
   `Keys((deposit ∩ old_range) \ group_tied_keys)`);
   separator posting ties posted separators by a
   registry+master exchange under the in-range
   precondition, tying only the separator
   (`Keys(S)` → `Keys(S ∪ {key})`, `FullRange` staying
   `FullRange`) and neither copying/updating the
   header nor setting `header_tied` (latest Major 2:
   header fields, `header_tied` and `range_known`
   unchanged). No `AuthKey` deposits are created for
   touched keys: provenance for every key starts
   `Unknown`-on-first-grant, and the first validate learns
   the recovered value. This is sound for the observation
   claim (section 3.1 learn rule) and keeps recovery
   memory proportional to the replay segment and routed
   pages, as today.
4. **Publication.** `Db::open` ensures: fragments carry
   `B::element_name` from the supplied element; the
   abstract map is the fold statement below; `auth_keys`
   is empty — deposits are reset between attempts, below,
   so the final attempt starts and, absent the phase-6
   deposit option, publishes with `auth_keys = ∅` — and,
   from phase 5, `known_pages` is the pages routed to
   during recovery across attempts (plus create/rebuild
   root), while in phases 1–4 `known_pages = ∅` at
   publication as throughout; no fragment from a previous
   instance can meet it (brand lifetime, section 7.1).

**Multiple inner instances inside one open.** The existing
open path constructs up to three `DbInner` instances under
one supplied element: the first recovery attempt, the
torn-page rebuild temporary inner, and the final reopen
attempt. Fragments cannot be created fresh per attempt
(one element, one name) and cannot be dropped with a
failed attempt and recreated. Open therefore holds a
fragment reservoir: the element's combined fragment,
stage-B exchanged once at the first wiring with that
attempt's root/page-bound/seed parameters. Each attempt
splits owner fragments from the reservoir at `build_inner`
and, on failure, reclaims them by joining every owner
fragment back into the reservoir before the inner is
dropped (single-threaded, no transaction has begun, agree
scratch fragments already dropped; file closing on drop is
unchanged). Between attempts the reservoir is adjusted by
exchange, never reset wholesale — a reset of
`written_pages` or auth watermarks would not be `MaySplit`
against hypothetical agree assertions the earlier attempt
made valid, and is not needed: auth base is
`valid_log_end` in every attempt, watermarks and
`written_pages` are monotone facts about the same WAL and
page ids, `known_pages` and orphan assertions carry over
(allocated ids stay allocated), and `page_bound`/`next_tx`
only grow — `page_bound` raised at each adjustment to at
least `next_root + 1` as well as never decreased, so the
exchanged shape satisfies `root < page_bound`. What must
not carry over is tied content **or `AuthKey` deposits**:
the rebuild replaces the DB file, so before a subsequent
attempt — the final attempt included — the combined
reservoir exchange resets every page assertion's tied
state (tied empty, header untied, range unknown), removes
every `AuthKey` deposit from the stripe fragments and
clears `auth_keys` to `∅` in the master, and exchanges
`TreeShape` to the next attempt's root and level. A
deposit learned or deposited against a replaced DB file
must not survive into the final attempt as known
provenance, and the final attempt's recovery leaf
activations rely on the resulting `auth_keys = ∅`
precondition (Critical 1). The registry reverse
indexes follow the reset assertions: they are rebuilt
empty for the next attempt (failed attempt's pool
mirror dropped with its inner, next pool starting with
both indexes empty), at open-path cost proportional to
known pages plus total tied keys dropped, outside the
section-5.4 normalization bound. The reset is `MaySplit`: tied
reset only relaxes validity; deposit removal is decided
against the actual stripe fragments in the combined
reservoir whole (capacity excludes a duplicate `AuthKey`
in `others`), a hypothetical pin/view is excluded by
`active = ∅`, and clearing `auth_keys` only makes
hypothetical key assertions invalid against the new
master. Segment-key deposits or open-scan deposits, if
the phase-6 options are taken, are therefore created in
the **final attempt only**, after the last reset.
Base exchange and this reservoir discipline are phase-1
scope and gate, not phase 6 (J3, section 9): phase 1
parks fragments at wiring, so the reservoir, reclaim and
fragment-absent owner states must exist and be tested
there, before any exchange call site depends on them —
with the Major-2 staging that in phases 1–4 the reservoir
contains no page assertions and recovery creates no
deposits, so tied/deposit reset is vacuous there and its
**retest is a phase-5 gate item**, when page assertions
and deposits can actually exist in the reservoir across a
rebuild attempt. The final
attempt's publication ensures above are stated over the
carried reservoir state, with tied claims and deposits
arising only
from that attempt's own applications and constructions.

The fold theorem, stated with its base honestly:
`recovered_map = fold apply base_map segment_records`,
where for torn-page rebuild `base_map` is empty and the
segment is the whole committed prefix (complete theorem),
and for normal recovery the segment is the
post-checkpoint committed/loser segment and `base_map` is
the map assembled from the DB file pages as loaded during
recovery, certified for pre-checkpoint keys by the
checkpoint protocol (no transaction spans a checkpoint,
pre-checkpoint effects durable in the DB file). The
theorem does not enumerate `base_map`. Consequences,
stated rather than smoothed over: a key untouched by the
segment and never locked since open has no `AuthKey`; its
first validate learns the observed cell. If that cell is
stale-but-checksum-valid (evicted and loaded again before
first lock, or stale in the file at open), the learned
provenance is the stale value and equality to
`base_map` for that key is **not** claimed. From the learn
onward the key is known and validate comparison protects
every later observation. Keys touched by the segment are
tied at application; if evicted and loaded before first
lock, their provenance is still `Unknown` (no deposit was
created), so the same learn boundary applies — creating
deposits for segment-touched keys at publication would
close that sub-case and is listed as a phase-6 option,
not assumed; if taken, the deposits are created in the
final attempt only, after the reservoir deposit reset
above. Costing note: the deposits are
`AuthKey(k, Committed(v), None, 0)` assertions plus
`auth_keys` membership for every distinct key the
segment touched, retained for the life of the `Db` like
every deposit, so memory is proportional to distinct
segment keys (keys and values, not pages) and open time
grows by one joined registry+master+stripe exchange per
stripe touched at publication; it buys first-read
exactness only for segment-touched keys evicted and
loaded before first lock, nothing for untouched keys,
and the deposit set is exactly the set a later first
grant would have created as `Unknown` and learned.

**Open scan, costed and left as a decision (C3).** The
alternative stage B′ walks the leaf chain from the root
following right links before publication, depositing
`AuthKey(k, Committed(v), None, 0)` for every key and
`LeafContent` tied `FullRange` with exact ranges for
every leaf, optionally traversing internal nodes for
`InternalContent`, deposits and tied assertions created
together from the same observed cells in the joined
reservoir exchange (registry+master+stripes) before
publication, in the final attempt only after the deposit
reset above — the K1 whole-page-tie exception, sound
because provenance is learned from the observed cells in
the same exchange, not asserted over a stale deposit. Following the chain (not page-id
order) excludes orphan pages by construction and asserts
internal pages only as internal. Cost: open time and I/O
proportional to database size, frame thrash through the
buffer pool, memory proportional to distinct keys plus
pages for the life of the `Db`, and a behaviour change in
failure classification — a corrupt leaf deep in the chain
fails open (or triggers rebuild) where today open succeeds
and the corruption surfaces on first access. Benefit:
every key's provenance is known at publication, validate
comparison protects the first read of every key, and the
recovered-map equality holds unconditionally at first
observation. Recommendation: do not scan by default; the
lazy boundary above is one stated sentence in the claim
wording, and the scan's cost is paid by every open forever
to remove it. Owner decision before phase 6
(section 14); if chosen, it is a separate gated sub-phase
with its own failure-classification audit.

Checkpoint/shutdown writes the checkpoint LSN as today;
no truncation or re-basing occurs (section 3.2).

### 5.8 CLI

The CLI defines a brand type, creates one element with
part `initial_part`, and instantiates `element_name` in
its `proofs/Invariants.antt` from the element argument.
One open per process fits the brand lifetime rule. Its IO
claim threading is otherwise untouched; it imports only
the sealed export list (section 7.3), including
`is_db_path` re-exported at the crate root. This is the
visible cost of the brand API, accepted by the owner:
every library user does what the CLI does here, and a
user who reopens in-process defines a second brand type.

## 6. Theorems that become statable

Invariants, ensures and derived statements are kept apart
(M9). An invariant is a validity fact about composed
fragments; it is not an ensures and no caller observes it
directly. An ensures quantifies only over values the
contract names: arguments, results, handle shadows, and
the models of fragments the caller holds or passes. No
statement in this section quantifies over a frame flag, a
residency bit, or any other state a caller cannot name;
where an earlier draft said "while the page has been
continuously tied since the pin", the condition is now
expressed at the operation's own linearization point in
pin/provenance/tied terms.

### 6.1 Without the algebra (Tier A, historical — superseded by 6.2)

- Exact provenance ghost in entry: grant/mark/validate
  ensures state the actual provenance including value,
  committed-or-own, shared forcing committed; validate
  compare/learn with relearn after entry removal/reopen
  scoped out. Cell = provenance value (`09` step 3) still
  open and worded as such.
- Flush bound: `flush_exact` Ok ⇒ returned
  `synced ≥ target`; commit Ok ⇒
  `synced_shadow ≥ durable_end`; write-back flushes the
  exact page LSN before the page write. Session identity
  existential (Tier 2), not literal.
- Temporal repeatable read over the handle shadow, modulo
  the page tie, with correspondence check and generation
  invalidation. Phantoms as `08` section 1.3.
- Lock-table transition: **not** stated at this tier.

### 6.2 With algebra fragments (Tier B)

**Composition-validity invariants** (section 3.3 rules,
restated as the theorem surface): capacity and budget
counting; `AuthKey` mode-class self-consistency and
pin-by-class agreement (K3); exclusive pin excludes other
pins and forces class `Exclusive` with `pin_count = 1`;
shared known pin forces committed provenance equal to
its obs; tied cell presence/value agrees with known
provenance, absence included **for tied keys only** — an
untied key on a leaf, including an untied upper key on a
fresh split sibling, carries no presence or absence claim
(K1); range disjointness among `range_known` leaf
assertions and same-level internal assertions; leaf/leaf
tied agreement among `range_known` leaves, including
`FullRange` absence versus tied presence and `FullRange`
presence versus tied absence (J5; against a
`range_known`-clear leaf the exclusion is the registry
tied-disjointness invariant plus the registry+master
joins, not compose validity); master membership ties;
agree watermarks at most auth watermarks. These hold of
every composition of fragments split from the one element,
at every intermediate state the proof can observe,
including unposted-sibling and pending-undo states. Two
registry invariants are maintained by construction rather
than by compose validity and are stated with the operation
ensures below: leaf tied key sets are pairwise disjoint,
no non-group same-kind (internal: same-level)
`range_known` range overlaps a freshly
activated group range, and no non-group internal
assertion at a freshly published root's level retains a
`range_known` range overlapping the new root's whole
range — all because tie, activation and root-publication
exchanges normalize the rest of the registry in the same
exchange (Major 1, Major A), not because a stale duplicate was
assumed absent; and every `FullRange` downgrade in those
exchanges intersects the deposit keys with the
assertion's old known range, so no stale out-of-range
deposit key is newly tied by a normalization (latest
Major 1). In phases 1–4 the page-assertion part of
this surface is vacuous: `known_pages = ∅` and no page
assertion exists (Major 2), and no wording from this
section attaches to those phases.

**Conditionality (phase 7 final wording).** Every
exchange-form statement in this section attaches where
the exchange succeeds. Exact conditional fallback: if an
exchange cannot be made (absent fragment, mirror or
agreement disagreement, unknown/non-target page,
candidate or partition failure, bound/level/epoch
overflow, or publication disagreement after a successful
runtime swap), the runtime operation proceeds with its
exact stated result, mirrors/fragments are unchanged by
the failed exchange, a writer/undo bundle is dropped
where applicable, and no Tier B exchange claim attaches
to that operation; public-API ensures still hold. This
conditionality is part of the final claim, not a scope
exclusion to be removed.

**Operation ensures**, over named fragments and shadows:

- Grant/denial/re-lock/upgrade/release: bundle fragment
  transition exactly as tabled in section 3.1; denial
  leaves bundle and stripe fragments unchanged and names
  a conflicting holder; first grant creates
  `AuthKey(k, Unknown, class, ·)` through the master
  exchange, class set by the grant mode.
- Validate: on success pin obs becomes `Known(o)` where
  `o` is the observed cell, and provenance is
  `Committed(o)` (learned or compared) or own
  `Uncommitted(tx, o, before)`; on compare mismatch the
  operation aborts and no fragment changes.
- Put/delete: before-image obs, WAL append, mark exchange
  to `Uncommitted(tx, new, before)` with pin obs
  `Known(new)` and write-set entry appended, registry
  exchange tying the applied key — target
  `Keys(S)` becoming `Keys(S ∪ {k})` explicitly,
  `FullRange` staying `FullRange` unless downgraded
  below — normalizing that key
  out of every other leaf's tied set in the same exchange
  (Major 1: after the exchange no other leaf ties the key,
  a `FullRange` other leaf having downgraded to
  `Keys((deposit ∩ old_range) \ {k})`, latest Major 1:
  no out-of-range deposit cell newly tied), and
  normalizing the target leaf's own known range in the
  same exchange
  (Major B: after the exchange the target's `range_known`
  is retained only if the applied key lies in its known
  range and the copied header agrees with the assertion;
  otherwise it is clear, a `FullRange` target having
  downgraded to `Keys((deposit ∩ old_range) ∪ {k})`);
  result ensures pin obs
  `Known(new)` and shadow transition as Tier A. The
  recovery application tie ensures the same target
  transition (`Keys(S)` → `Keys(S ∪ {k})` explicitly)
  and own-target postcondition over its
  registry+master exchange.
- Get: result equals the validated observed value; pin
  obs `Known(result)` on success, `Known(None)` on
  `NotFound`; successive successful calls compose by
  shadow substitution, and a re-read of a pinned key
  returns the shadow value (correspondence check plus
  validate compare/learn at each pinning call).
- Scan: per returned entry, pin issued and validated
  under the leaf read latch with obs equal to the returned
  value; keys strictly ascending, duplicate-free, in
  range; no statement about unreturned keys.
- Commit: `agree.synced ≥ durable_end ∧
  agree.name = B::element_name` on writing-commit Ok
  (poisoned commit excluded, below); bundle ended exactly
  once on every finishing path in the section 5.2 table,
  retained on pending undo, end exchange against
  `TxView(tx, [], ws)` for arbitrary `ws` (J4).
- Begin/end: begun id is fresh (`next_tx` allocation,
  `active_set` insertion, no prior `TxView`/`Pin` for it
  by master validity); after end, id removed from
  `active_set` and no pin/view for it composes with the
  master.
- Write-back: `agree.synced ≥ page_lsn` established
  before `page ∈ AuthDbSession.written_pages`, ordered
  conjunction over the per-call scratch fragments.
  `written_pages` is **historical** (J5): it records
  pages written at least once in this session, in the
  order the WAL bound was established for that write; it
  does not state that the page's current disk image
  equals its deposit, that the page is still dirty or
  clean, or that a later load returns the written image.
  Current-content claims run through tied state and
  validate compare/learn only.
- Fetch: guard names the page id and mode, and carries
  the page assertion snapshot model as of latch
  acquisition (write guards:
  refreshed after each registry exchange, section 5.4;
  a read snapshot claims no currency of tied set or known
  range, which another leaf's normalization may relax
  while the guard is held);
  load ensures the loaded variant with tied state empty
  in the snapshot, whatever variant the page was asserted
  as before (J2), the claim-time reset having run with
  pool state released before registry+master (section
  5.4); split activation ensures sibling exact
  range with tied set equal to the parent's previously
  tied set partitioned by group range plus the triggering
  key — `FullRange` only from a `FullRange` parent —
  and the parent's partitioned tied set and shrunken high
  key, in the activation fragment transition joined
  bundle+stripe+registry+master for a transactional leaf
  split, registry+master under `auth_keys = ∅` for a
  recovery leaf split, and registry+master for an internal
  split (K1, Critical 1), with same-kind (internal:
  same-level) non-group assertions
  tie- and range-normalized in the same exchange
  (Major 1), a leaf hit by both ending at
  `Keys((deposit ∩ old_range) \ group_tied_keys)`.
  No split ensures claims presence, absence or value for
  a previously untied cell copied into a sibling, and
  no activation downgrade newly ties an out-of-range
  deposit key (latest Major 1).
- Separator posting: the registry+master exchange
  under the internal node's write latch, under the
  in-range precondition, ensures exactly the separator
  tie — deposit entry for the posted key is the posted
  child, `tied_seps = Keys(S)` becomes
  `Keys(S ∪ {key})` explicitly, `FullRange` stays
  `FullRange` — and ensures header fields,
  `header_tied` and `range_known` **unchanged**
  (latest Major 2): posting copies/updates no header
  and sets no `header_tied`, so no ensures may claim
  header exactness from a posting.
- Root installation: on success the shape transition is
  `TreeShape(split_page, level, epoch)` →
  `TreeShape(new_root, level + 1, epoch + 1)` with the
  prepared root activated full-range tied and, in the
  same publication exchange, every non-group internal
  assertion at the new root level range-normalized
  (Major A: `range_known` and `header_tied` cleared,
  `FullRange` downgraded to
  `Keys(deposit separators ∩ old_range)`, latest Major 1:
  no out-of-range deposit separator newly tied; after
  the exchange no
  internal assertion at that level other than the new
  root retains a known range overlapping the root's
  whole range, and leaves and other levels are
  unchanged), and the call
  site ensures the prepared root's write latch was held
  from construction through flush, swap and publication
  exchange, so no second root publication interleaves and
  publications occur in swap order against predecessor
  shapes (Critical 2); on swap/flush failure no shape
  transition occurs and the prepared page remains
  `OrphanPage`.
- Open: section 5.7 publication ensures, including the
  fold statement with its base status.

**Derived theorems** (wording for README/VERIFICATION,
each condition in observable terms):

- No dirty reads, exact: a successful pinning observation
  returns a value that is committed provenance or the
  observer's own uncommitted `new`, established at the
  validate linearization point by compare or learn.
  **Poisoned exclusion (J5):** a poisoned commit (append
  or flush failure) marks its writes committed-or-poisoned
  and ends the bundle, but no durability ensures attaches
  to that mark, the poisoned value is not claimed
  observable by any later transaction, and `check_usable`
  excludes pinning observations on the poisoned `Db` from
  this claim entirely; the claim covers successful
  observations on a non-poisoned `Db` and the writer's own
  observations before the poison. The
  learn case carries the section 5.7 boundary: equality
  of a first-learned value to the recovered base map is
  claimed only when the key was tied at application or
  scan-deposited; otherwise the claim starts at the learn.
- Repeatable read, temporal: successive successful reads
  of a pinned key on one handle return the same value
  across other transactions' commits, until a finishing
  path, drop or force-abort ends the claim with shadow
  invalidation ensures on the next call. Phantoms
  unchanged.
- Abstract map: `get` returns the map value as defined in
  section 3.3 at its validate point; `put`/`erase` update
  the map at the key and frame other keys' provenance;
  split preserves the map as defined from provenance and
  tied cells, tying no previously untied cell and
  claiming no new absence (K1), with the leaf activation
  join and registry normalization above; root publication
  preserves the map (its Major-A normalization only
  relaxes non-group internal assertions at the new root
  level) and advances the shape epoch exactly
  once per successful swap, in swap order (Critical 2);
  locate returns a page whose
  image range contains the key; scan is ascending,
  in-range, duplicate-free with per-entry map value at
  pin moment. For keys with known provenance these are
  unconditional; for unknown keys the map value is the
  tied cell or base value as defined, with the learn
  boundary above.
- Lock-table transition in exchange form, including
  release of one shared holder among many, first-grant
  creation, and deposit retention across entry removal
  with provenance intact.
- Literal session identity for commit and the write-back
  WAL rule, as ensures above.
- Recovery fold: complete for rebuild, base-relative for
  normal recovery, exactly as section 5.7 states.

### 6.3 Still not claimed

- Any Tier B exchange claim for an operation that took
  the exact conditional fallback (above), locate
  image-range/level as a guard ensures, and a tree-layer
  abstract map alone.

- First-learn equality to the recovered base map for an
  untouched, untied key (section 5.7), unless the owner
  chooses the open scan or image comparison
  (section 14). Deposit retention alone does not close
  this and must not be worded as if it does.
- Cell equality for untied deposit entries, separator
  equality for untied separators, range disjointness for
  pages whose range is unknown. These are excluded by
  construction of the validity rules, not overlooked.
- Physical durability across crash/power loss; sync
  semantics of the storage stack; torn writes below the
  page/WAL granularity the format already handles by
  CRC/rebuild (tested, not proved).
- Scan snapshot equality / serializability / snapshot
  isolation. Phantoms are semantics, not a proof gap.
- Liveness/fairness -- livelock or starvation under
  abort-and-retry, and BufferFull abort-undo park-retry
  success -- remains unproved. Internal deadlock
  freedom is no longer in this list: it is claimed in
  the conditional form of design/12 section 5 (Phases
  A/B1-B3: rank-ordered blocking acquisition,
  token-enforced and sealing-audited, plus frame
  sub-potential, condvar predicate progress and
  scheduler progress, imply no deadlock on internal
  locks, condvars or the BufferFull park; the frame
  sub-potential / wait-step reading is a documented
  bridge and predicate, I/O and scheduler progress are
  assumptions). Key-lock deadlock is separately a
  contract theorem in decision-level form: every
  request resolves grant-or-deny exactly once
  (`proofs/NoWait.antt`, design/08 section 2.3), so no
  key-lock wait-for edge forms.
- Second process on the same files; literal session
  identity and table transition at tiers that do not
  include the mechanism that states them (section 6.1).
  Each tier's wording is separate; do not carry Tier B
  wording into a Tier A build.

## 7. API impact

### 7.1 Public API: one caller element, one brand per instance (decided, M8)

The owner has authorized this API change (Tier B
commission, 2026-12-21):

```rust
pub trait DbBrand {
    ghost element_name: { ℕ };
}
pub struct Db<B: DbBrand> { ... }
pub struct Tx<B: DbBrand> { ... }
impl<B: DbBrand> Db<B> {
    pub fn open(path, options, elem: Element<DbAlgebra>)
        -> Result<Db<B>>
        requires { elem.part ≡ initial_part
                   × elem.name ≡ B::element_name };
    pub fn begin(&self) -> Result<Tx<B>>;
    pub fn shutdown(&self) -> Result<()>;
}
```

The caller defines a brand type (or uses
`std::marker::Brand` for a single instance in a program),
creates one element whose ghost part is exactly the
specs-defined `initial_part` (section 4), passes it to
`open`, and instantiates `element_name` from the element
argument in their `proofs/Invariants.antt`. The `requires`
is load-bearing (M8): an element with an arbitrary part —
a pre-populated `active_set`, a synced watermark from
nowhere, a second shape assertion — would make the
stage-B base exchange unprovable against `others` and the
open ensures false. `Element::new(initial_part)` at the
call site plus the `Invariants.antt` instantiation is how
the caller discharges it; a library helper that creates
the element inside generic code is not offered, because
the fresh name it would create is exactly what the caller
must instantiate from the element they hold.

**Brand lifetime.** One brand type serves one `Db`
instance for the life of the program, including across
shutdown and reopen. The mechanism is the instantiation:
`element_name` is fixed in the caller's
`proofs/Invariants.antt` to the first element's name; a
second element for a reopened instance has a fresh name,
its fragments cannot satisfy invariants citing
`B::element_name`, and the second `open` under the same
`B` is unprovable — the mechanism working as intended,
now stated as a restriction instead of discovered as a
proof failure. Consequences, stated plainly:

- Reopening in-process (tests, REPL restart, reopen after
  shutdown) requires a fresh brand type per instance.
  Callers that open many instances define brand types per
  open site; a macro that defines the brand struct and its
  instantiation together is the expected ergonomic answer
  and phase 1 provides one in the CLI/test-helper shape if
  the toolchain supports it, or documents the manual
  pattern if it does not.
- **A failed `open` burns the brand type (J6).** The
  element is consumed and `element_name` is instantiated
  from it whether `open` returns `Ok` or `Err` (corrupt
  files, rebuild failure, I/O error after wiring); a
  retry under the same brand type with a fresh element is
  unprovable for the same reason a reopen is, and no
  element is returned on the error path to retry with.
  Error recovery in verified code therefore spends a
  brand type per attempt, success or failure.
- **There is no verified reopen loop (J6).** A loop that
  opens, shuts down and reopens — or retries a failed
  open until it succeeds — cannot be written in verified
  code under one brand type, and brand types are static:
  the number of `Db` instances a verified program can
  ever open, failed attempts included, is bounded by the
  number of brand types written in its source. Unbounded
  reopen/retry is outside the verified surface; a caller
  that needs it runs the loop outside verified code
  (process restart, or an unverified driver spawning
  verified instances), and claim wording must say so
  rather than implying reopen is merely inconvenient.
- Two concurrent `Db` instances need two brand types, as
  before. A `Tx<B>` from a shut-down instance keeps its
  `Arc<DbInner>` and answers closing errors; it can never
  meet fragments of a reopened instance, under any brand.
- `shutdown` does not return the element and drop does not
  reassemble fragments; there is no element-reuse path.
  Existential/dyn erasure of `B` is not assumed (`dyn`
  ghost members have no generated proof today) and is not
  part of Tier B; if hiding `B` is later wanted it is a
  separate prototype with its own gate, and it would have
  to answer the lifetime restriction, not just the syntax.

Method signatures, errors and the liveness table are
otherwise unchanged; `Db<B>` stays cheap-clone
`Send + Sync`, `Tx<B>` stays `Send` not `Sync`. Proof
obligations for library users grow by exactly the brand
instantiation and the `initial_part` requires. The
scoped-out alternative (Tier A, public API unchanged)
remains the landed state until phase 1, and its wording
stays in force until each Tier B phase replaces it.

### 7.2 Internal API: breaking, deliberately

Genericity in `B` throughout the internal types;
`LockManager::try_acquire`/`validate`/`mark_*`/release
exchange signatures; disk method agree parameters;
`WalFlusher` removal; `flush_exact`/`flush_clamp` split
with agree parameters; tree/pool fragment parameters and
guard snapshot; `Tx::from_parts` removal; bundle field in
`TxState`; master state shared by `Arc` to pool, tree and
lock manager; `wal_set_len` sealed and restricted. All
internal; CLI and test helper are fixed in the same
phases. Signatures change, semantics do not, except the
enumerated decisions in section 14.

### 7.3 Sealing the internal surface (decided: `pub(crate)`, M7)

Historically every module was `pub` and claims in
`08`/`09` excluded direct use of them; sealing landed in
phase 1 and that exclusion is removed in final wording. With
fragments, bypass becomes harder (a caller without a pin
fragment cannot mark or validate), but `Tree::put` without
a key lock would still break the map theorem's hypotheses.
The owner has authorized the breaking change. The exact
public export list after sealing is:

- Types: `Db<B>`, `Tx<B>`, `DbBrand`, `DbAlgebra` (the
  algebra type parameter callers name to construct the
  element), `Options`, `Entry`, `Error`, `ErrorState`,
  `OsError`, `Result`.
- Functions: `is_db_path` (re-exported at the crate root;
  the CLI's one internal import today, changed to the root
  path).
- Constants: `VERSION_MAJOR`, `VERSION_MINOR`,
  `CREATED_WITH_VERSION`, `MAX_KEY_SIZE`, `MAX_VALUE_SIZE`,
  `DEFAULT_FRAME_COUNT`.
- Methods on `Db`/`Tx` as today minus the inject methods
  below. `initial_part` is a specs definition callers
  reference in ghost position, not a runtime export.

Everything else is `pub(crate)`, including all modules
above and `DbInner`, `TxState`, `Tree`, `BufferPool`,
`LockManager`, `LogManager`, `DiskManager`,
`MetaAllocator` and the recovery functions. Claim wording
then drops the internal-bypass exclusion.

**Inject methods.** `Db::inject_wal_write_failure_for_test`,
`Db::inject_wal_flush_failure_for_test` and
`Db::inject_tree_put_failure_for_test` are public today
and used by the test helper. They are removed from the
public surface in the sealing phase; the underlying
`DiskManager`/`Tree` inject methods become `pub(crate)`
and are called only by in-crate tests. Keeping them public
would leave a documented bypass in the sealed surface —
a caller could poison a `Db` the claims describe as
healthy — so retention is not an option; this is listed
as a breaking-change consequence in section 14.

**Test mechanism and verification plan.** The test helper
is a separate crate importing internal modules for unit
tests; `pub(crate)` breaks those imports, and a
`pub test_support` re-export would reopen exactly the
bypass sealing closes, so it is rejected in advance.
Phase 1 begins with a mechanism spike, in preference
order, and does not proceed past sealing until one is
demonstrated working with run-all at unchanged check
count:

1. A Bazel binary/test target inside the `jomodb` crate
   compiling the same `src/` modules with `pub(crate)`
   visibility, `proved = False`, driven by
   `tests/run-all.sh` exactly as the helper is today.
2. Conditional-compilation test modules in-crate
   (`cfg(test)`-style) if the rattle toolchain supports
   them, with the test entry built as a separate target.
3. A `pub(crate)` unit-test entry function in the library
   plus a binary crate root inside `crates/jomodb/` that
   includes the library modules by path — no library
   export added.

Whichever mechanism lands: internal unit tests move
in-crate, the helper keeps only public-API/integration
suites (crash harness, stress, compat, REPL transcript),
and each suite that opens a `Db` gets its own brand type
(section 7.1). Verification of sealing itself is a
**phase-1 audit gate**, not a later cleanup: phase 1 does
not pass until the audit below is run, kept as a script
in the tree, and green. The audit is compile probes plus
a surface grep:
a scratch crate importing each internal module path must
fail to compile; a scratch crate importing exactly the
export list above and opening a database must compile and
run; a grep audit over `lib.rt` shows no `pub mod` and
`pub use` only for the export list. The phase-1 gate is run-all
green with the same check count as before sealing, so
coverage cannot silently shrink, plus the audit script
green: no `pub mod`, `pub use` only for the export list,
inject methods absent from the public surface, internal
module paths unimportable, export-list crate compiling
and running. A sealing diff that has not run the audit
has not passed phase 1, however green the build is. If no
mechanism in the list works, sealing stops at its gate
and returns to the owner with the spike evidence; the
fallback is not a public test-support surface by default.

Sealing lands with the brand plumbing (phase 1), while
signatures are already changing, not as a separate later
break.

## 8. Trust base audit

Current trust base (`docs/VERIFICATION.md`): rattle
compiler, its standard library contracts, AnTT, at the
pinned commit; no axioms; no user `unsafe impl Owns`;
no `#[unconfined]` in library or CLI. Per mechanism:

- **Brand trait ghost names: no new trust.** The brand
  trait has ghost members and no methods; instantiation
  from the caller-supplied element is checked in the
  caller's `Invariants.antt`. A wrong instantiation makes
  the invariants unprovable, not false ensures provable.
  The cost is API surface and the lifetime restriction
  (section 7.1), not trust.
- **`Element<A>` algebra fragments: one new definition,
  checked where it matters.** `unsafe impl Algebra`
  supplies only the ghost `compose`. It is `unsafe` so a
  type can keep it, not because its correctness is
  trusted: `split`/`exchange` require `IsAlgebra compose`
  and `MaySplit` as proof obligations at every use. Audit
  points: (i) `IsAlgebra` must be proved for the actual
  counted-multiset compose with the phase-0 assertion set,
  not a simplification; (ii) validity must actually encode
  inconsistency and capacity — a compose that never returns
  `invalid`, or that forgets a capacity/mode/tied rule,
  satisfies `IsAlgebra` trivially and proves nothing, and
  worse, an update `MaySplit` that should fail will
  succeed against a compose that forgot pin counting; the
  gate is that section 6.2 ensures are proved *from*
  validity and the phase mutation checks (drop each rule,
  expect the build to refuse the corresponding exchange)
  verify each rule is load-bearing; (iii) the element's
  initial part is a ghost argument constrained by the
  `open` requires (section 7.1), checked at the call site,
  not trusted.
- **Runtime shadows that construct exchanges** (master
  sets, tied sets, deposit keys, provenance fields): a
  wrong shadow makes the constructed new part invalid or
  the owner invariant unprovable, not false ensures
  provable, provided the invariant states shadow/assertion
  agreement and every exchange constructs from the shadow
  under the owner mutex. Phase gates audit that agreement
  statement exists for each shadow; a shadow with no
  invariant tie is a review finding, not a shortcut.
- **`unsafe impl Send/Sync` for fragment/brand phantoms:**
  same class as existing `Tx`/`Db` phantoms and the
  prototypes. Audit: fragment types contain only zero-size
  ghost state plus existing handle fields; no new interior
  mutability beyond the mutexes in section 3.4. Each new
  impl is listed in its phase diff.
- **Counter-style `unsafe impl Owns`: new trust, not in
  the default plan.** In the counter example, the owned
  definitions are trusted assertions — a wrong `definition`
  makes false ensures provable and no goal checks it.
  Adopting this for tree/lock/frame/`Tx` means
  hand-auditing each definition as part of the trust base,
  forever, across rattle upgrades. Section 12 bounds that
  fallback if it is ever needed, including for the load
  boundary.
- **Axioms / `proved = False` / `#[unconfined]`:** none
  added to library or CLI. The test helper and any in-crate
  test target remain `proved = False` and outside the
  sealed surface.

## 9. Implementation phases (Tier B plumbing order)

Tier A and both prototype gates are landed. What remains
is the phase-0 specs delta and plumbing, in the order
below. The order is dependency-driven: specs delta first
because every exchange helper must exist before call
sites; brand genericity and sealing once, before fragment
fields are added to types; session fragments before lock
fragments because they are disjoint and prototype-proved;
master begin/end and the `TxState` bundle before grant
exchanges, because grant exchanges with the bundle; lock
fragments before page fragments, because pin counting and
mode rules are what exclude other writers in the page
update `MaySplit` — with the one dependency noted in
phase 5, that validate-learn and the marks gain their
registry join when page assertions enter the algebra
(master join already in phase 4, K2); base exchange and
reservoir land in phase 1 with the wiring that parks the
fragments (J3), under the interim invariant that phases
1–4 keep `known_pages = ∅` with no page assertions —
create/rebuild-root, recovery-lazy and orphan assertions
and reservoir tied-reset are phase-5 mechanisms
(Major 2); page/tree before
recovery, because the fold theorem's redo/undo exchanges
are page exchanges. Each phase: behaviour and file format
preserved unless listed as a decision in section 14; gate
is verified build exit 0, no axioms, no new
`Owns`/`#[unconfined]` in library or CLI, run-all green
including C++ bidirectional compatibility, claim wording
in README/`docs/VERIFICATION.md` updated in the same
commit to exactly what the phase proves, at least one
mutation check (break the phase's load-bearing step on
purpose, confirm the build refuses, revert), agent review
of the diff, then commit and push. No phase may weaken an
existing ensures to make room.

- **Phase 0 — specs delta.** Section 4 exactly: pin
  mode/obs, leaf/internal/orphan assertions with tied
  state inside, shape without chain, `AuthMaster`,
  `AgreeSession`, `Unknown` provenance, duplicate-preserving
  write set, `initial_part` and the stage-B base exchange
  helper, `AuthKey` mode class (K3), split-activation
  tied-set partition (K1), the K2 join-set helper
  statements, the three activation join forms
  (transactional leaf bundle+stripe+registry+master,
  recovery leaf registry+master under `auth_keys = ∅`,
  internal registry+master; Critical 1), tie+range
  normalization definitions and relaxation lemmas
  (Major 1) including the activation composition
  `Keys((deposit ∩ old_range) \ group_tied_keys)`, same-kind/
  same-level range normalization, own-target range
  normalization (Major B) and the root-publication form
  at the new root level (Major A), every `FullRange`
  downgrade intersecting deposit keys with the old
  known range — tie `Keys((deposit ∩ old_range) \
  {k})`, activation `Keys(deposit ∩ old_range)`
  composing to `Keys((deposit ∩ old_range) \
  group_tied_keys)`, root `Keys(deposit separators ∩
  old_range)`, own-target `Keys((deposit ∩ old_range)
  ∪ {k})` (latest Major 1) — writer/recovery target
  and separator `Keys(S)` → `Keys(S ∪ {k})` explicit,
  the separator-tie helper joined registry+master
  tying only the separator, copying/updating no header
  and setting no `header_tied` (latest Major 2), and
  the non-idempotent
  predecessor-shape
  root-publication helper (Critical 2). Specs/proofs only,
  no runtime code. Gate:
  helpers proved and the section 4 mutation checks behave
  as stated, including tying an untied cell at activation
  refused **with the witness key in `auth_keys`**,
  leaf activation against registry+master only refused
  with the section-4 `AuthKey`/`Pin` witness while the
  recovery (`auth_keys = ∅`) and internal forms prove,
  normalization omitted from tie/activation helpers
  refused by their own ensures, activation composition
  mutated to `Keys(deposit ∩ old_range)` refused, root-
  publication normalization omitted against a stale
  same-level internal assertion refused (Major A),
  own-target normalization omitted against a known range
  excluding `k` or a disagreeing copied header refused
  (Major B), any downgrade omitting the `old_range`
  intersection refused against an out-of-range deposit
  witness (latest Major 1, section 4), separator-tie
  helper mutated to copy/update the header or set
  `header_tied` refused against a `header_tied = false`
  witness with differing deposit header (latest
  Major 2, section 4),
  mode-class mutations refused, and learn/mark
  helpers against narrower joins unprovable. **Entry
  gate: re-review of this revision passes.** All
  previous verdicts were not-ready-for-phase-0;
  implementing phase 0 against an unreviewed revision
  repeats the error the reviews caught.
- **Phase 1 — brand plumbing + sealing + base/reservoir.**
  `Db<B>`/`Tx<B>`/`open(path, options, elem)` with the
  `initial_part` requires (section 7.1), genericity
  through `DbInner`, `Tree`, `BufferPool`, `LogManager`,
  `DiskManager`, `LockManager`, registry; **stage-B base
  exchange and the fragment reservoir** (J3, moved from
  phase 6): element exchanged once to the base part,
  owner fragments split at each `build_inner` wiring and
  reclaimed by join into the reservoir on a failed
  attempt, and the combined reservoir adjustment between
  attempts (shape exchanged, `page_bound` raised to at
  least `root + 1`, `AuthKey` deposits and `auth_keys`
  reset, tied state reset — the last two vacuous in this
  phase, see gate), fragments parked in
  their owners (master, shape, auth sessions, agree
  sources, registry, stripes) with **fragment-absent
  owner invariants** named for every owner (section 3.4)
  but no exchange call sites yet beyond open/shutdown.
  **Interim invariant (Major 2), phases 1–4:**
  `known_pages = ∅`, the registry fragment is parked
  empty, and no create/rebuild-root, recovery-lazy or
  orphan page assertion is created at wiring, allocation,
  routing or recovery; those are phase-5 mechanisms.
  sealing per section 7.3 including the test-mechanism
  spike, inject-method removal, export list and the
  sealing audit gate; CLI defines its brand and passes
  one element; test suites get per-instance brand types.
  Gate: build + run-all green at unchanged check count;
  sealing audit script green; reservoir reclaim across
  attempt/rebuild/reopen tested with the empty-registry
  interim invariant (`known_pages = ∅`, no page assertion
  created on any open path) and shape adjustment between
  attempts, and no fragment dropped or recreated per
  attempt — reservoir tied-reset and deposit-reset
  **retest is deferred to the phase-5 gate** (Major 2),
  when page assertions and deposits can exist in the
  reservoir; fragment-absent states exercised on failed
  wiring; no claim wording change (Tier A wording still
  exact); mutation checks: second instance under one
  brand type refused in scratch, and retry of a failed
  `open` under the same brand type refused in scratch
  (J6).
- **Phase 2 — session fragments.** `AuthSession` exchanges
  in the WAL wrapper per the section 3.2 path table (write,
  sync and learn meetings separate), `AuthDbSession`
  written-pages set in the DB wrapper, per-call scratch
  agree fragments from log/pool sources, handle
  `AgreeSession(0, 0)` issued at begin, split in phase 2
  from the **log manager's agree source** under that
  source mutex at `(0, 0)` (J3: the log source, not the
  pool source and not a `DbInner` source — there are
  exactly the two sources in `initial_part`;
  lifecycle → log agree source edge, section 3.4;
  `MaySplit`-sound by monotonicity; the master begin
  exchange takes over issuance in phase 3), `flush_exact(target, &mut AgreeSession)`,
  commit ensures over the handle fragment, write-back
  ordered ensures, `dyn WalFlusher` removed,
  `wal_set_len` sealed/restricted and `set_wal_end` shadow
  reset. Gate: literal-identity wording for commit/
  write-back only; concurrent-committer, spill/flush and
  already-flushed group-commit interleavings under stress;
  mutation checks: sync meeting removed (commit ensures
  refused), learn meeting skipped when agree already
  covers target (commit ensures refused). Interim
  invariant held: `known_pages = ∅`, no page assertions
  (Major 2).
  Landed, with these implementation deviations recorded:
  (a) the auth fragments live in their own `KeyedMutex`es
  nested inside the file mutexes (file mutex first, then
  auth mutex, positioned write/sync and exchange inside
  the nesting; learn takes the auth mutex alone), because
  a generic state holding a `File` cannot sit in a
  `KeyedMutex` inside a generic containing type (the
  `File` ghost parameters would be unspecified);
  (b) the log manager additionally retains a watermark
  agree fragment (split from the log agree source at
  wiring, learned from auth before construction, dropped
  with the inner) whose covered/synced lower-bound
  shadows tie the log watermarks to auth bounds, so the
  flush ensures are provable without a runtime
  agree-bound check that would mask meeting-removal
  mutations; flush meetings meet caller and retained
  together, spill/direct completion learns retained and
  scratch together;
  (c) scratch splitting returns `Option<AgreeSession>`:
  the absent-source branch is `DbClosed` at callers and
  unreachable after wiring;
  (d) `flush_exact` error ensures state agree synced at
  least its old value, not unchanged, because the
  defensive short branch may already have advanced it
  through `flush_up_to`;
  (e) the written-pages set records meeting `write_page`
  calls since wiring, carried across open attempts;
  pre-wiring plain initialization writes are excluded;
  (f) shutdown performs the final learn meeting on its
  scratch agree fragment; there is no final DB-auth
  exchange at close (the written set may be empty, so no
  `AgreeDbWritten` can be fabricated);
  (g) the learn-meeting mutation as literally stated
  (skip only when `agree.synced ≥ target` already holds)
  is contract-sound for the bound alone, since the bound
  was already learned and auth is monotone; shipped code
  never skips learn on the basis of the agree value, and
  the mutation evidence removes the learn meeting from
  the already-flushed path unconditionally.
- **Phase 3 — `AuthMaster` begin/end + `TxState` bundle
  skeleton.** Master state with runtime mirror sets,
  begin under lifecycle with master as id source
  (section 5.2), `TxView` fragment in `TxState`, bundle
  state machine with named intermediates, finishing-path
  end exchanges per the section 5.2 table (pins do not
  exist yet; `TxView` pinned/write sets mirror the Tier A
  runtime maps), agree issuance moved into the begin
  exchange, `AtomicU64` counter removed. Gate: begin/end
  slot-exclusion ensures proved; shutdown force-abort of a
  live idle handle, writing-drop pending undo and retry
  covered by tests plus bundle-completion ensures; failed
  begin consumes no id, tested; mutation check:
  active-set removal omitted, end ensures refused. Interim
  invariant held: `known_pages = ∅`, no page assertions
  (Major 2). Landed with deviations: the `TxView` pinned
  list stays empty until phase-4 pin fragments (a nonempty
  pinned mirror cannot be maintained soundly without
  AuthKey/Pin joins: clearing or ending with pinned keys
  would break `auth_view_ok`/`pin_view_ok` against
  hypothetical own-uncommitted AuthKey/Pin assertions in
  others); the write-history invariant extends the Tier A
  write-set map by a suffix retained across undo pops,
  with exact append ensures at each write push and an
  empty suffix while Active; the reservoir carries the
  master next/active/auth_keys mirrors across open
  attempts (reset deferred to phase 5 with joined
  deposits) and its next id is raised to at least the
  recovery seed, closing the phase-1 `build_inner` gap;
  absent-master finishing is a named bundle state with
  conditional slot exclusion; the end exchange runs just
  before the finished phase is set on abort/drop paths.
- **Phase 4 — lock fragments.** Stripe fragments with
  `AuthKey` assertions (mode class included, K3)
  replacing entry halves, first-grant creation via
  master, grant/denial/re-lock/upgrade/release-one
  exchanges with pin mode/obs and class transitions
  (section 3.1 table), two shared holders, validate
  learn/compare and every mark (uncommitted, commit,
  undo, poisoned-commit, duplicate) joining
  bundle+stripe+**master** in this phase (K2, under the
  Major-2 interim invariant `known_pages = ∅` with no
  page assertions, so the master tie excludes every
  hypothetical page assertion and there is no tied cell
  in `others` for the registry join to decide; the
  registry join is added to learn and marks in phase 5,
  and no phase-4 wording may claim the registry-inclusive
  join), mark-before-put sequencing with runtime fields
  moving in the same critical section, duplicate
  mark/undo idempotence. Gate: lock-table transition
  wording; relearn-after-removal scope-out retired for
  learned keys; mutation checks: pin budget bypass
  (second pin without counting) and denial performing an
  exchange, both refused; learn/mark helpers against
  bundle+stripe without master refused; duplicate
  `mark_committed_keep` requiring uncommitted provenance,
  refused by the duplicate-write test's proof obligations.
- **Phase 5 — page/tree fragments + tied residency.**
  Registry fragment in the pool with completeness and
  leaf tied-disjointness invariants, leaf/internal/orphan
  assertions — this phase ends the Major-2 interim
  invariant and is where create/rebuild-root assertions
  at wiring, recovery-lazy creation and orphan creation
  on allocation first exist — lazy creation on routed
  fetch, load
  transition from any variant to the loaded variant
  tied-empty (J2) with claim-time reset at the
  `evicting`+page-table-claim+pin reservation point,
  releasing pool
  state before registry+master, writer tie joining
  bundle+stripe+registry under the leaf write latch,
  normalizing the key out of every other leaf (Major 1,
  downgrade `Keys((deposit ∩ old_range) \ {k})`),
  target `Keys(S)` → `Keys(S ∪ {k})` explicit, and its
  own target's known range (Major B, downgrade
  `Keys((deposit ∩ old_range) ∪ {k})`), registry
  reverse indexes bounding normalization cost with the
  per-assertion/per-downgraded-key log factors of
  section 5.4 (reservoir index clear/rebuild stated
  there as the open-path exception),
  split activation with tied-set
  partition (K1; two-way and chain) joining
  bundle+stripe+registry+master for a transactional leaf
  split in `TxState` → leaf write latch → stripe →
  registry → master order, registry+master under
  `auth_keys = ∅` for a recovery leaf split, and
  registry+master for an internal split (Critical 1),
  with tie+range normalization of same-kind (internal:
  same-level) non-group assertions in
  the same exchange composing to
  `Keys((deposit ∩ old_range) \ group_tied_keys)`, the
  bundle+stripe activation context threaded through
  `Tree::put` into `split_leaf`/`split_leaf_chain`
  (section 5.3 signature shape), separator tie joining
  registry+master under the in-range precondition,
  tying only the separator (`Keys(S)` →
  `Keys(S ∪ {key})`) and neither copying/updating the
  header nor setting `header_tied` (latest Major 2),
  root installation holding the prepared
  root's write latch from construction through
  flush-under-guard (guard `dirty_requested` cleared on
  success), swap and registry+shape+master
  publication (Critical 2) with Major-A range
  normalization of non-group internal assertions at the
  new root level in the publication exchange
  (downgrade `Keys(deposit separators ∩ old_range)`,
  latest Major 1) and orphan
  exclusion, shape
  fragment exchanges, guard snapshot with write-guard
  refresh after each registry exchange, **registry join
  added to learn and every mark** (completing the K2
  bundle+stripe+registry+master join), locate/get/put/
  erase/scan ensures of section 6.2. Gate: abstract-map
  theorems proved in the section 6.2 form;
  split/evict/load/unposted-sibling under stress +
  compat; root split against concurrent descent, flush-all
  and a competing root installation under stress, with the
  section-3.4 prepared-latch edges re-audited against the
  implemented flush-under-guard variant;
  **reservoir tied-reset and `AuthKey`-deposit-reset
  retested** across a rebuild attempt now that page
  assertions and deposits exist in the reservoir, final
  attempt starting with `auth_keys = ∅` (Major 2,
  minor), reverse indexes rebuilt empty for the final
  attempt at the stated open-path cost (section 5.4);
  load/learn wording explicit in
  README/VERIFICATION; mutation checks per
  capacity/mode/class/tied rule and: tied state not reset
  on load (get ensures refused), activation tying a
  previously untied cell or yielding `FullRange` from a
  `Keys` parent (activation exchange refused, K1, witness
  key in `auth_keys`), leaf activation joined
  registry+master only (refused, Critical-1 witness),
  tie/activation normalization omitted (ensures refused,
  Major 1), activation composition resurrecting a group
  tied key (ensures refused), writer-tie own-target
  normalization omitted with `k` outside the target's
  known range or the copied header disagreeing (ensures
  refused, Major B), root-publication normalization
  omitted against a stale `range_known` internal
  assertion at the new root level (publication ensures
  refused, Major A), any `FullRange` downgrade
  omitting the `old_range` intersection — tie,
  activation, root-publication or own-target form —
  against an out-of-range deposit witness (ensures
  refused, latest Major 1), separator tie joined
  registry only (refused against a hypothetical page
  assertion), separator posting mutated to copy/update
  the header or set `header_tied` (header-unchanged
  ensures refused, latest Major 2),
  flush-under-guard leaving `dirty_requested` set
  (flushed prepared root re-marked dirty on guard drop,
  exhibited in scratch), prepared root latch dropped
  before publication in a scratch variant (publication ensures refused /
  stale-shape interleaving exhibited, Critical 2),
  sibling activated before parent shrink in a scratch
  variant (activation exchange refused), learn/mark
  without the registry join refused, shape chain
  reintroduced in scratch (unposted-sibling helper
  refused — the C1 regression check).
- **Phase 6 — recovery fold on real code.** Fold theorem
  on the phase-1 base exchange/reservoir (J3: base
  construction is not phase-6 scope; page assertions and
  reservoir tied/deposit reset landed in phase 5,
  Major 2), redo/undo tied
  application joining registry+master with tie
  normalization and own-target range normalization
  (J2, Major B; downgrades intersecting `old_range`,
  latest Major 1; target `Keys(S)` → `Keys(S ∪ {k})`
  explicit; separator posting tying only the
  separator, no header copy/update, no `header_tied`
  set, latest Major 2), recovery leaf split activation
  joining registry+master under `auth_keys = ∅` and
  internal activation registry+master (Critical 1), fold
  theorem
  (complete for rebuild, base-relative otherwise),
  publication ensures. Owner decision on open scan taken
  before this phase starts; if chosen, it lands as a
  gated sub-phase with failure-classification audit,
  otherwise the learn boundary wording is final. Optional
  segment-key deposits decided here with the costing note
  of section 5.7 (memory proportional to distinct segment
  keys for the life of the `Db`; created in the final
  attempt only, after the reservoir deposit reset). Gate: crash harness
  green; recovered-map ensures proved for both open
  paths; orphan/internal exclusion tested (prepared root
  losing the swap, split crash leaving unposted sibling
  and allocated-unwritten page); mutation check: undo
  exchange omitting before-image restoration refused.
  Landed (working tree, uncommitted): fold stated over
  the application sequence (`fold_images`/`redo_apps`/
  `undo_apps`/`recovery_apps`/`rebuild_apps` in
  `specs/Abstract.antt`; `recovery_fold` base-relative,
  `rebuild_fold` complete over empty, `fold_both_paths`,
  frame/last-applied/commute lemmas and undo-omission
  witnesses in `proofs/Abstract.antt`); redo/undo tie
  and recovery activation as landed in phase 5;
  `run_recovery` undo ensures over the returned
  `RecoveryOutcome` applied list (dropped at
  publication), `apply_image` bounds ensures, erase
  invalid-key never-NotFound ensures; `Db::open`
  publication ensures (master seed active/`auth_keys`
  empty, `master_next >= 1`) threaded through the open
  paths; orphan/internal exclusion theorems
  (`tied_lookup_orphan`/`tied_lookup_internal`/
  `map_lookup_orphan_internal`) and runtime tests
  (unreachable copied/zero pages; fold exact scan on
  both paths); owner decisions final by the design
  defaults: no open scan (lazy learn boundary final),
  no segment-key deposits (section 5.7 costing note),
  `auth_keys` publishes empty. Scratch mutation
  omitting the undo before-image (applying `None`)
  refused by the undo ensures. Not claimed:
  first-learn base equality, base-map enumeration,
  WAL-byte segment identity, full Tier B (phase 7
  wording/evidence remains).
- **Phase 7 — final wording and evidence (this pass).**
  Scope exclusions now closed removed (internal bypass,
  table transition in conditional exchange form, literal
  identity, relearn-after-removal for learned keys,
  tx-id wrap), learn/base and physical durability
  boundaries kept explicit, verification evidence
  re-captured on master `9f20e4d` plus wording/evidence
  files only, `08`/`09` boundary sections and this
  document's status updated to the landed tier, docs
  accuracy reviewed against code ensures.
- **Optional, separately gated:** open scan (section 5.7,
  if not taken in phase 6), runtime image comparison at
  load (section 3.3), WAL byte content in the session
  encoding (section 3.2), dyn brand erasure (section 7.1).
  None is a Tier B prerequisite.

## 10. Proof obligations per module

| Module | New obligations |
|---|---|
| `specs/` | Map algebra lemmas; prov/session predicates; counted-multiset `IsAlgebra` + `MaySplit` helpers against the phase-0 assertion set, including the three activation join forms, tie+range normalization definitions/relaxation lemmas with activation composition, own-target (Major B) and root-publication (Major A) forms, every downgrade intersecting deposit keys with `old_range` (latest Major 1), and the registry+master separator-tie helper tying only the separator with header/`header_tied`/`range_known` unchanged (latest Major 2); ownership-range/tied assembly lemmas; `initial_part` and base-exchange helper (`page_bound ≥ root + 1`) |
| `page.rt` | Validated image ⇒ abstract page invariant; cell insert/delete/split content transitions; meta round-trip |
| `log_record.rt` | Encode/decode round-trip for legal records; field truncation exactness |
| `disk.rt` | Wrapper invariant assertion↔shadows; every file method exchanges, per-path ensures; close final exchange; `wal_set_len` restriction; brand name invariants |
| `log_manager.rt` | Flush path table meetings tie auth assertion to watermarks; spill/direct scratch meetings; exact bound and clamp ensures; sticky-error paths preserve invariants |
| `buffer_pool.rt` | Registry fragment ownership (parked empty, `known_pages = ∅`, phases 1–4; page assertions phase 5), completeness and leaf tied-disjointness invariants maintained by normalization, reverse indexes reflecting tied sets/known ranges with the section-5.4 complexity bound (per-assertion/per-downgraded-key log factors; reservoir clear/rebuild as the stated open-path exception); fetch/fetch-new guard snapshot ensures with write-guard refresh and read-snapshot non-currency; lazy/create-root/orphan creation and load transition (any variant to loaded variant, tied empty) exchanges, claim-time reset at the `evicting`+table-claim+pin point with pool state released before registry+master; victim unpinned; write-back exact-flush bound + DB exchange, including write-back under a held write guard for the prepared root with `dirty_requested` cleared on success; orphan retention |
| `lock_manager.rt` | Pin issuance/return counting with mode/obs and `AuthKey` mode-class transitions; denial no-exchange; upgrade; release-one-of-many; validate learn and marks (bundle+stripe+registry+master joined; master in phase 4, registry in phase 5) and compare; deposit retention |
| `tree.rt` | Locate range from headers; get/put/erase ensures; split activation with tied-set partition and map preservation, chain forms, joined bundle+stripe+registry+master (transactional leaf), registry+master under `auth_keys = ∅` (recovery leaf) or registry+master (internal), with tie+range normalization composing to `Keys((deposit ∩ old_range) \ group_tied_keys)`, bundle+stripe activation context in the `split_leaf` signature shape, writer-tie own-target range normalization (Major B), target `Keys(S)` → `Keys(S ∪ {k})` explicit, downgrades intersecting `old_range` (latest Major 1); separator tie joining registry+master under in-range precondition, tying only the separator (`Keys(S)` → `Keys(S ∪ {key})`), no header copy/update and no `header_tied` set (latest Major 2); root installation holding the prepared root write latch construction-through-publication, publication exchange registry+shape+master against predecessor shape with Major-A range normalization at the new root level, orphan exclusion; scan ascending/in-range/per-entry |
| `tx.rt` | Bundle in `TxState`: pin/view transitions per method; shadow transition ensures + correspondence check; finishing-path completion per table; drop/pending-undo retention; error paths leave bundle/shadow as stated |
| `db.rt` | Begin under lifecycle with master id allocation; shutdown force-abort bundle completion for live and dropped handles; generation invalidation; stage-B base exchange (`page_bound = max(effective, root + 1)`), fragment reservoir with tied/deposit reset between attempts and fragment-absent owner invariants (phase 1; tied/deposit-reset retest phase 5), interim `known_pages = ∅` invariant phases 1–4; recovered-map ensures; brand wiring, failed-open brand burn |
| `recovery.rt` | Analysis bounds (existing) + fold construction; redo/undo tied application joining registry+master with tie and own-target range normalization (downgrades intersecting `old_range`; separator posting header-untouched), recovery leaf activation under `auth_keys = ∅` (final attempt after deposit reset); rebuild vs normal base distinction; orphan/internal exclusion; no page assertion created before phase 5 |
| CLI | Brand definition, element creation with `initial_part`, ghost instantiation in its `Invariants.antt`; sealed imports only |

## 11. Risks and alternatives

- **Abstract model only (status quo plus trace theorem).**
  Cheapest, already landed: per-step invariant + abstract
  induction + informal correspondence. The redesign's
  value over this is exactly the correspondence and the
  page tie becoming contracts. If the owner judges the
  informal bridge acceptable permanently, Tier A already
  landed the flush bound and exact provenance; Tier B
  phases 4–5 are where the remaining cost concentrates.
- **Brand API rejected.** Tier A wording stands; table
  transition, cell tie and literal identity scoped out.
  Several mechanisms simply do not exist without name
  equality. (The owner has accepted the brand; this is
  recorded as the alternative not taken.)
- **Runtime shadow map.** Maintain a real mirror of the
  database, check cell reads against it, `Corrupt` on
  divergence. Proves exact observation by construction at
  memory cost duplicating the data set and a semantics
  change. Rejected as default; the bounded variant —
  deposited page images compared on load — is evaluated
  in section 3.3 and likewise not recommended.
- **Open scan at recovery.** Costed in section 5.7;
  removes the learn boundary at O(database) open cost.
  Owner decision, not assumed either way.
- **Write-latch reads.** Meet the page ghost on every
  `get`/scan under the leaf write latch. Simpler algebra,
  but reader concurrency on a leaf serialises. Behaviour
  change, rejected under section 1.
- **Global auth mutex.** One authoritative ghost state
  every operation meets. Serialises the proof-relevant
  state and effectively serialises operations or forces a
  lock-order redesign. Rejected; the owner-fragment design
  with master-last ordering (section 3.4) is the bounded
  form of this idea.
- **Per-holder `Half` pairs.** Fixes shared-holder
  counting, fails naming (section 3.1). Rejected; recorded
  here so it is not re-proposed without a naming answer.
- **Proof size and tactic fragility.** Encode/decode
  lemmas, exchange helper instantiation per call site,
  named intermediate states, existential witnesses given
  explicitly to `grind` — all observed in the prototypes.
  Budget for `proofs/` growth comparable to the current
  size again across phases 0–7, with the algebra module
  the largest single piece. Incremental `.dev --only` per
  function is the working loop; whole-crate re-proof per
  edit is minutes, not seconds, at current size. Ghost
  values encode byte lists up to 4025 bytes; proof terms
  manipulate these symbolically, never by computing them.
- **Fragment loss paths.** Every finishing path in
  section 5.2 completes or retains bundle meetings, always
  reachable in `TxState`. A path that drops a pin fragment
  while holding the lock makes later exchanges unprovable
  (safe failure, build refuses) rather than unsound — the
  failure mode is proof blockage, not false theorems. That
  asymmetry holds only because capacity counting and mode
  rules make a lost pin visible to `MaySplit`.
- **Concurrency placement risk.** New mutex edges are
  enumerated in section 3.4 with the two audit-worthy
  edges named. Exchange mutexes are held only for ghost
  work, never across I/O or condvar waits, except where
  the existing protocol already holds `TxState` across
  commit flush and scan. Internal deadlock freedom is
  claimed in the conditional form of design/12 section 5
  (rank-token enforcement, sealing audit, named bridge
  and progress assumptions); key-lock deadlock freedom
  is proved in design/08 section 2.3.

## 12. Fallback if `Owns` is unavoidable

Trigger: a section 9 phase gate fails in a way redesign
cannot close (e.g. `MaySplit` frame arguments do not
close for split activation in phase 5), or the owner
requires the learn/load boundary closed without open scan
or runtime comparison. The algebra gate itself has passed
(632f83f), so this is a contingency, not the plan. The
fallback is deliberately minimal and isolated:

- Trusted definitions only where the mechanism gap is:
  frame/page content, and if load must close, the load
  step's content assertion. Lock table, session,
  provenance and `TxState` bundle stay on fragments or
  Tier A; do not migrate proved plumbing to `Owns` for
  uniformity.
- Definitions live in one module, each with a written
  audit note: what the definition asserts, why it is true
  of the runtime object, what false ensures a wrong
  version would admit, and the mutation check that
  demonstrates the current version's teeth where a check
  is possible.
- `docs/VERIFICATION.md` trust-base section lists every
  user `Owns` definition by name; README claim wording
  says "modulo the audited definitions in …" wherever the
  affected theorem is stated. No silent absorption into
  "formally verified".
- By-hand proofs unfolding the definitions are confined
  to the trusted module's interface; callers use contracts
  only, so a later algebra success can replace the module
  without touching call sites.

## 13. Prototype evidence (historical)

Scratch crates on the owner's machine, rattle tree
`~/work/rattle`. Each spot: proved build exit 0, run exit
42, no axioms, no `#[unconfined]`, no user
`unsafe impl Owns` (only `Send`/`Sync` for brand
phantoms), plus a negative variant the build refuses.
These results are evidence for the mechanisms above; the
shapes that were superseded are labelled as such and are
not implementation guidance (M10).

- **Brand token over a mutex table** (`/tmp/brand-proto`):
  branded `Half` token over a `Mutex` table, transition
  and reread equality as ensures, temporal composition
  across calls and a spawned thread; negative variant
  refused. Showed brand naming from a caller pair,
  pending-state encoding in the count itself (a boolean
  stale flag fails: the invariant alone allows a stored
  stale table the next operation cannot distinguish), and
  `&mut` helper-method shape for wrapped state. One token
  only — the shared-holder defect that withdrew pin tokens.
- **Session token, caller-held bundle** (`/tmp/session-proto`):
  three brand-named `Half` pairs, exact flush, clamp flush,
  commit-shaped append+flush, write-back on a spawned
  thread through the moved bundle; negative variant
  (flush removed from write-back) refused with the
  WAL-rule ensures as the unproved goal. Single-owner
  bundle is the placement limit that forced agree
  fragments for concurrent callers; the meeting discipline
  (meet first with identity change, pending bit in the
  count) carries over.
- **Counted pin-fragment algebra** (landed 632f83f, not
  scratch): full assertion set over arbitrary
  keys/txs/pages, `specs/Algebra.antt` 700 lines,
  `proofs/Algebra.antt` 4048 lines, `IsAlgebra` plus a
  `MaySplit` helper per exchange kind, two shared readers
  with release-one and writer exclusion. Findings carried
  forward: an allocator assertion is required for begin
  `MaySplit` (generalized to `AuthMaster`); page/auth
  agreement was present-cells-only (now tied-only with the
  absence rule, section 3.3); `TxView`/pin agreement is
  one-way pairwise (section 3.1). Negative controls:
  duplicated `AuthKey` invalid by capacity; update with an
  outstanding reader pin not `MaySplit` in a scratch
  variant. The assertion set of that landing is the
  pre-review set; section 4 is the delta.
- **Force-abort bundle + session/brand placement (iii)
  under concurrency**: one caller element, no `Half`
  pairs; `AuthSession` in the WAL wrapper,
  `AgreeSession(covered, synced)` per handle with separate
  write/sync meetings, commit ensures over the handle
  fragment, write-back ordered ensures, force-abort bundle
  in `TxState` in full form against a live idle handle,
  two shared S holders with release of one, concurrent
  committers and write-back threads. Adjustments it forced,
  all incorporated: master/active-set assertion with
  dynamic sets not masks, `AgreeSession` as one fragment,
  written-pages as a set, one-element API. Friction, now
  design rules: intermediate invariant states must be
  named (checked at every field assignment), and the
  bundle-freed state must be admitted by the `TxState`
  invariant and treated as already-finished at every entry
  point (section 5.2). What it does not show: real file
  I/O and the IO claim, spill/condvar protocol in the real
  log manager, page/tree fragments, recovery, split
  activation, load reset — those are phase gates, not
  prototype claims, and the second review's findings were
  exactly in the unprototyped area.

## 14. Decisions: made, recommended, remaining

Made by the owner (Tier B commission, 2026-12-21):

1. **Brand API accepted**: `Db<B>`/`Tx<B>`/`open(elem)`,
   one caller element, per-instance brand types
   (section 7.1). The scoped-out Tier A alternative is
   the landed state until phase 1, not the target.
2. **Internal sealing accepted**: `pub(crate)` with
   test-helper relocation (section 7.3), landing in
   phase 1.
3. **Exact-flush semantics**: landed in Tier A stage (a)
   (`flush_exact` bound, short sync poisons);
   `flush_clamp` retained for clamp callers.
4. **Pinned-view correspondence check and validate
   comparison**: landed in Tier A stages (b)/(c); retained
   as load-bearing in Tier B (section 3.3).
5. **`WalFlusher` removal**: accepted as part of phase 2
   (test helper moves to a real log manager over scratch
   disk); a vacuous no-op instantiation is not kept.

Decided in this revision, owner to confirm at re-review
before the phase that depends on each:

6. **Load re-entry: per-key tied state + validate
   comparison** (section 3.3). Whole-page writer re-tie
   withdrawn as unprovable; runtime whole-image comparison
   rejected as default (unbounded deposit memory,
   corrupt-media semantics change, reopen still open) and
   retained only as an optional separately-gated phase.
7. **Recovery: two-stage lazy construction, no open scan**
   (section 5.7), decided final at phase 6 by the design
   default: the lazy learn boundary is the claim
   wording, and segment-key deposits are not taken
   (costing note of section 5.7: distinct segment keys
   retained for the life of the `Db`, buying only
   segment-touched keys evicted and loaded before first
   lock), so `auth_keys` publishes empty. The open scan
   remains an optional separately-gated phase
   (decision 14), not a Tier B prerequisite.
8. **Brand lifetime restriction** (section 7.1, J6): one
   brand type per `Db` instance for the program's life,
   reopen included; a failed `open` burns its brand type;
   there is no verified reopen/retry loop and instances
   (failed attempts included) are bounded by the brand
   types written in source; `open` requires part exactly
   `initial_part`. This is a consequence of the accepted
   brand API, stated here so it is confirmed rather than
   discovered.
9. **Sealing consequences** (section 7.3): exact export
   list; public inject methods removed; no `pub
   test_support`; phase-1 mechanism spike with stop gate
   if no in-crate test mechanism works.

Consequences stated for the record, no separate decision
needed unless the owner objects before the phase starts:

10. **Deposit/registry/master memory**: `AuthKey` deposits
    per stripe, `auth_keys` and `known_pages` sets in the
    master mirror, page registry assertions with tied sets
    and deposit cells/separators, `written_pages` set in
    the DB wrapper — memory proportional to distinct keys
    ever locked and distinct pages ever routed to or
    written. This is what exact provenance across entry
    removal and per-key re-entry after load cost.
11. **`mark_uncommitted` sequencing**: after WAL append,
    before tree put/erase, runtime provenance fields moving
    with the ghost exchange (section 3.1). Crash visibility
    unchanged; audited in phase 4.
12. **Failed `begin` consumes no tx id** (section 5.2),
    and tx-id exhaustion answers `Corrupt` without wrap.
13. **Lock-order edges** of section 3.4, master always
    last, audited per phase with stress tests; internal
    deadlock freedom is claimed in the conditional form
    of design/12 section 5.

Remaining open, not Tier B prerequisites:

14. Open scan (decision 7), runtime image comparison at
    load, WAL byte content in the session encoding, and
    existential/dyn brand erasure — each a separate
    prototype/phase with its own gate if wanted.
15. Further re-review verdicts were the phase-0 gate
    historically; phases 0-7 have since landed as
    recorded in `TODO.md`. Optional separately-gated
    items in decision 14 remain open and are not Tier B
    prerequisites.
