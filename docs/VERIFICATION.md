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
  are legal). `Db::open_with_options` never succeeds with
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
  conditional on `PageStructOk`; discharging it for
  latch-held pages through the guard/buffer-pool
  contract, and thereby the whole-tree invariant over
  real pages, is phase 4 work, not proved here.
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
- **Transaction lock bookkeeping.** A granted
  `acquire_lock` records the key in the transaction's
  `lock_keys` and never drops a recorded key; a denied
  one leaves the list unchanged; `release_locks` empties
  it. `TxState`'s ghost invariant keeps `lock_keys`
  duplicate-free and every Active/Aborting write-set key
  in `lock_keys`; a successful abort leaves the phase
  `Aborted` with `lock_keys` empty (`design/08` section
  2).
- **No dirty reads (exact provenance, Tier A).** Each
  lock entry carries a per-key provenance ghost
  (committed / uncommitted-by-T) plus the exact
  provenance value (and before-image) in the entry
  itself. Every pinning access states `ObservedExact`:
  the observed value is classified committed-or-own,
  holding only Shared forces committed, and the
  returned provenance equals the observed bytes.
  `validate` runtime-compares the cell bytes against
  the stored exact value while the entry is alive and
  refuses (caller aborts) on mismatch; a fresh or
  re-created entry learns its first pinning observation
  as committed provenance. This covers `get`,
  `put`/`delete_` before-images and read-your-writes,
  and each key `scan_range` returns (phantom /
  unreturned keys excluded). Boundary: after entry
  removal or reopen, the first validate relearns from
  the cell, so a stale checksum-valid image at that
  point is scoped out (defined as current committed
  content), and the `ObservedExact` witness itself is
  existential — the teeth are the entry invariant, the
  runtime compare/learn, and the returned provenance
  equality (`design/10` stage (b)).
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
- **Begin/end (Tier B phase 3).** `begin` runs under the
  lifecycle mutex with the AuthMaster fragment as the
  transaction-id source: a begun id was not in the master
  active set, is added to it, the next id advances past
  it, and the handle agree fragment is issued by the same
  exchange; failed begins (closing/closed, sticky WAL
  error, absent master, exhausted id space) consume no
  id. The `TxView` bundle fragment lives in `TxState`
  with an empty pinned list (pin fragments are phase 4;
  the Tier A pinned map is not mirrored in the
  assertion) and a write-history list that appends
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

The boundary is precise: since Tier B phase 2 the
commit and write-back statements above are literal
agree-fragment statements tied to the brand element
name, and since phase 3 the begin/end slot statements
above are literal AuthMaster statements; no other
literal same-session identity above the
disk layer is claimed, and cover otherwise remains a
per-byte union over any WAL-opened session with the
synced component "some session, some base". Occupancy compares
offsets/counts/results, never bytes, so no statement about
the commit record's contents or WAL byte contents in the
synced prefix is proved, and physical crash durability is
not proved. The protocol itself — WAL rule, flush before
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
checked by `disk::is_db_path` before `Db::open` so its
`IsDbPath` precondition is discharged. No CLI function is
`#[unconfined]`. One behaviour change was forced:
`is_terminal` has no claimed form, so the prompt is printed
by default and suppressed with `--no-prompt`, where the
original printed it only on a terminal; exact output wording
parity with the C++ REPL is otherwise tested, not proved.

## Not proved

- **I/O content and durability.** Tier 1 proves call shapes
  and Tier 2 proves occupancy plus the `flush_exact`
  watermark bound (section 4), but neither proves what
  bytes reach the file, literal same-session sync identity
  above the disk layer, WAL byte contents in the synced
  prefix, or what a crash leaves behind.
  "Commit succeeded ⇒ data survives a crash" is tested
  (crash harness), not proved; the exact boundary and the
  redesign that could recover the literal statement are in
  `design/07-io-claims.md` section 6. No library or CLI
  function is `#[unconfined]`.
- **Abstract-map equivalence.** Scan ascending /
  in-range / duplicate-free order and the pinned-shadow
  correspondence are now proved (section 3), but that
  `get` returns the value `put` stored as a whole-tree
  abstract map, locate returns the page whose range
  contains the key, split preserves the map on real
  pages, and recovery restores exactly the fold of
  committed records on real code remain unproved
  (abstract-model theorems only, bridge informal).
  These properties are tested — unit tests, concurrency
  stress, and byte-level cross-compatibility with the
  C++ implementation in both directions.
- **Concurrency correctness.** The lock-grant rule, the
  holder-list transitions, the lock-entry invariant, the
  exclusion lemmas, the transaction lock bookkeeping,
  the no-dirty-reads exact-provenance (Tier A) claim and the
  pinned-key stability per-step invariant are proved
  (section 3; `design/08-repeatable-read.md` sections
  2-2.1, `design/09-no-dirty-reads.md` section 2.2), as
  is the induction composing the per-step invariant over
  finite abstract traces of one key's grant/deny/mark/
  release steps (`design/08` section 2.2). What is not
  proved is the lock-table transition in exchange /
  algebra form plumbed into the code (Tier B phases
  4-7; the phase-0 specs delta and its transition helpers
  are proved standalone in the algebra specs/proofs),
Phase 4 has landed in this working tree: stripe
fragments and AuthKey mirrors are owned inside each stripe
mutex, entry halves are removed, learned provenance is
retained in a runtime deposit after entry removal (so
relearn-after-removal is retired for learned keys in the
runtime lock path), and the lock-manager / transaction
plumbing performs the operated bundle+stripe and
bundle+stripe+master exchanges for grant, denial, re-lock,
upgrade, release-one, two shared holders, validate
learn/compare, and every mark (first/duplicate write,
commit, duplicate/poisoned commit, undo and
duplicate-chain undo) on the running paths, populating
the `TxView` pinned mirror, with mark-before-put
sequencing in the exchange. The exact conditional
fallback is: when bundle agreement fails (the bundle is
absent, or its fragment does not agree with the stripe
AuthKey mirror, pin mirror, holders, deposit, or write
set), the operation drops the bundle fragment, moves the
bundle state to `AbsentFinishing` where applicable, and
continues on the exact runtime path; no exchange claim is
made for that operation, and the runtime result is the
exact conditional result stated in the contract (for
example denial or validate-None leaves pin mirrors
unchanged and bundle state unchanged or
`AbsentFinishing`). Phase 5 is partially landed in this working tree: the
registry fragment is parked in a registry mutex shared by
the buffer pool, tree, and lock manager, with page-mirror,
known-pages/bound, and tied/range/position reverse-index
mirrors satisfying the registry completeness,
leaf tied-disjointness, range-disjointness, and index
invariants; the reservoir carries those mirrors and the
AuthKey deposits across open attempts and its prepare
adjustment resets tied state and deposits/auth_keys
(final attempt auth_keys empty) with the shape epoch
incremented (wiring fails before any exchange at the
epoch cap u64::MAX - 1); and learn and every mark now
join bundle+stripe+registry+master in that lock order,
checking master/registry known-pages/bound agreement and
that every leaf tying the key holds the expected lookup
value (learn: the learned value; marks: the before/prev/
new value stated for that mark), with the same exact
conditional fallback (drop the bundle, no exchange claim
for that operation) when the registry is absent, the
agreement fails, or the tied lookup disagrees. Chunk 2 of phase 5 is also landed in this working
tree: orphan creation after successful allocation,
lazy page-assertion creation on routed fetch load of
an unknown page, the load transition of a known page
(any old variant) to the loaded leaf/internal variant,
claim-time tied reset at victim reservation with pool
state released (before victim write-back; the reset
stands if the claim unwinds), and the separator tie
on posting into an internal page under its write
latch each join registry+master in that lock order,
with candidate mirrors checked by the affected-pair
condition (changed mirror canonical and self-ok,
pair condition against every candidate assertion;
unchanged pairs retain the old pairwise fact) and
tied/range/position indexes maintained incrementally
(remove the changed mirror's old entries, insert its
new entries; creation also inserts its position
entry). Loaded and claim-reset assertions are
tied-empty `Keys(empty)` with header_tied and
range_known false and deposits claiming nothing; the
separator tie is separator-only (deposit entry becomes
the posted child, `Keys(S)` becomes `Keys(S + {key})`,
`FullRange` stays, header fields, header_tied, and
range_known unchanged). Creation raises the bound to
`max(bound, pg + 1)`; at `pg == u64::MAX` no
representable bound exists, so the exchange is
refused. Create/rebuild root assertion (fresh root
leaf page 1, tied `FullRange`, empty cells) is wired
after create/rebuild `build_inner` and lands only on
the empty registry of a fresh wiring (empty mirrors,
known_pages, and master auth_keys); carried known
pages take the exact fallback. Guard snapshots are
taken after latch acquisition (latch -> registry):
historical for read guards, refreshed by write guards
after their own registry exchanges. Every exchange
above has the same exact conditional fallback: absent
registry/master, master/registry known-pages/bound
disagreement, already-known creation id (including an
allocated id reused after rebuild, which retains its
reset assertion), unknown load/claim/separator target
where applicable, bound overflow, separator key
outside the assertion range when range_known or
outside the image high key, loaded-mirror
construction failure, or a failed candidate check
leaves mirrors, indexes, and fragments unchanged, the
runtime operation proceeds exactly, and no exchange
claim attaches to that operation. Chunk 3 of phase 5
is also landed in this working tree: writer tie under
the leaf write latch joins bundle+stripe+registry
(no master), recovery redo/undo tie joins
registry+master with master auth_keys empty and no
AuthKey deposit created, ordinary abort undo ties the
before image under bundle+stripe+registry before the
mark exchange, and duplicate-key undo uses one
combined tie + re-mark exchange joining
bundle+stripe+registry+master (registry ties the
before image while provenance moves
Committed(prev) -> Committed(before), the pin
observation moves Known(prev) -> Known(before), and
the TxView write-set entry is popped atomically in
ghost state; an absent-key erase whose tie re-marked
returns Ok rather than NotFound). Each tie sets the
target leaf deposit entry for the applied key to the
applied presence/value (erase removes the cell and
ties absence), adds the key to a Keys tied set, keeps
FullRange only when the known range is retained
(range_known was set, the key lies in [low, high),
and the copied header high/right agree), otherwise
downgrades FullRange to Keys((deposit intersect
old_range) union {key}), copies header high/right/
lsn/dirty from the latched page with header_tied
true and low unchanged, and normalizes every other
leaf tying the key (Keys(S) -> Keys(S - {key});
FullRange containing the key downgrades to
Keys((deposit intersect old_range) - {key}) retaining
range_known, dropping absence ties and tying no
out-of-range deposit cell); no whole-page re-tie is
claimed. Successful writer/undo tie may reorder pin
mirrors to set-pin form; the mirrors list is not
claimed unchanged. Chunk 4 of phase 5 is also landed
in this working tree (uncommitted): split activation
for transactional, recovery and internal splits, in
two-way and chain forms, plus root publication.
Activation runs in the parent-rewrite latch hold:
the parent assertion transitions to its shrunken
group and each sibling transitions from OrphanPage
to leaf/internal content in one joined exchange
(transactional leaf bundle+stripe+registry+master;
duplicate-key undo activation combined with the
re-mark; recovery leaf registry+master under
auth_keys empty; internal registry+master, the
caller bundle not joined). Tied state is partitioned
from the parent, never constructed from copied
images: previously tied keys/separators move to the
group whose range contains them, only the triggering
key (leaf put key with its applied presence/value;
internal separator whose posting caused the split,
only if it lands in a group -- a cut separator is
tied when posted above or by root publication) is
newly tied, FullRange groups arise only from a
FullRange parent, sibling ranges are exact, and the
parent group retains its low bound only if it was
known before (an unknown parent low is never
asserted as -infinity). The same exchange normalizes
non-group assertions: group tied keys are removed
from other leaves, a FullRange leaf overlapping a
group range, holding a group-tied deposit key, or
containing a group-tied key in its range downgrades
to Keys((deposit intersect old_range) minus
group_tied_keys), and same-kind assertions (internal
same-level only) with overlapping known ranges clear
range_known/header_tied, internal FullRange
downgrading to Keys(deposit separators intersect
old_range). Separator posting after activation ties
only the separator (deposit entry becomes the posted
child, Keys(S) -> Keys(S union {key}), FullRange
stays; no header copy, header_tied/range_known
unchanged), including when posting itself splits the
internal node. Root publication holds the prepared
root frame write latch continuously from construction
through exact image build, flush-under-guard (image
copied from the held guard, never re-latching;
dirty_requested cleared only on flush success),
sync, expected-root swap under the root latch, and
the joined registry+shape+master publication
exchange (orphan activates to whole-range FullRange
internal content at level+1 with header_tied and
range_known, every non-root same-level internal
assertion with a known range is range-normalized,
and TreeShape(new_root, level+1, epoch+1) is
published against the predecessor shape); the latch
is released only after publication, or after a
flush/sync/swap failure decides the page remains an
orphan forever, and a competing prepared root that
loses the swap publishes nothing. Raw test-helper
application (kind 0) performs no activation and
makes no claim. Candidate construction still
scans/clones the mirror list; no stronger
normalization cost bound is claimed. The exact
conditional fallback applies throughout (absent
registry/master/shape, known-pages/bound or
shape disagreement, unknown/non-leaf/non-internal
or non-orphan target, template/parent/candidate/
partition/group-ties-trigger/trigger-lookup failure,
bundle/stripe agreement failure, level or epoch
overflow, publication disagreement after a
successful runtime swap): runtime proceeds exactly,
writer/undo bundle fallback drops the bundle
(AbsentFinishing where applicable), mirrors,
indexes and fragments are unchanged by the failed
exchange, and no exchange claim attaches to that
operation; if separator posting fails after a
duplicate-undo remark activation, the caller
mirrors/write-set view is restored and the bundle
dropped so the undo step retries exactly. Tied
residency claim is now stated in the section 6.2
tied-residency form (chunk 5, working tree,
uncommitted): the abstract map is `map_lookup` /
`own_lookup` over the composed assertions, with
theorems for the committed value, the uncommitted
before-image (committed map) versus new image (writer
own view, put `Some v` / erase `None`), the unknown-key
tied cell or tied absence, validity agreement of tied
cells and known pin observations with provenance, the
tie target and tied registry holding exactly the
applied image when the target page is in the registry,
provenance-level framing of other keys across
registry-only transitions, load/reservoir reset tying
nothing, root-publication / separator-tie / internal
transitions preserving the tied leaf lookup, locate
range tying a FullRange leaf in range and claiming
nothing for an untied Keys deposit cell, and per-entry
`ScanMapOk`. The code ensures naming this form are the
Tx observed/temporal and scan ordered/exact ensures,
the tree writer-tie ctx/bundle/mirror ensures, and
now guard snapshot identity through fetch/locate,
tree get/lookup value bounds, and tree scan bound
ensures. The reservoir tied/deposit reset is retested
across a rebuild attempt (final attempt `auth_keys`
empty; overwrite/delete/scan/reopen under a four-frame
pool), and stress phase E covers split/evict/load/
unposted-sibling descent under a four-frame pool with
reopen. Scratch mutations refused: committed map
reading the uncommitted new image, tied lookup
ignoring tied state, tie normalization omitted, and
reset keeping tied state. Exact conditional fallback
throughout: a failed exchange attaches no claim to
that operation and the runtime result is exact. Phase 6 (recovery fold on real code) has landed:
the fold is stated over the application sequence the
code applies -- redo committed after-images in log
order, then per-key undo first before-images
(`specs/Abstract.antt` `fold_images` / `redo_apps` /
`undo_apps` / `recovery_apps` / `rebuild_apps`).
Normal recovery is base-relative:
`recovered = fold_images base_map (recovery_apps
segment)`, hence `recover_abs base_map segment` and
`target_image` at every key
(`proofs/Abstract.antt` `recovery_fold`), where
`base_map` is the map assembled from the DB file
pages as loaded during recovery and is not
enumerated; a key the segment never touched keeps
its base value in the fold (`fold_images_frame`).
Torn-page rebuild is complete:
`rebuilt = fold_images empty_map (rebuild_apps
whole_prefix)`, hence exactly `committed_content`
(`rebuild_fold`); both paths agree under the
no-span / accurate-before-image hypotheses
(`fold_both_paths`). Redo/undo tied application
joins registry+master with tie and own-target range
normalization (downgrades intersecting `old_range`,
target `Keys(S)` to `Keys(S ∪ {k})`, separator
posting tying only the separator with no header
copy/update and no `header_tied` set), and recovery
split activation joins registry+master under
`auth_keys` empty (leaf) or registry+master
(internal), as landed in phase 5. The code-side undo
half is `run_recovery`'s ensures: every
non-committed loser entry's before-image is in the
applied undo list the outcome returns (dropped at
publication; transient state proportional to
distinct loser keys), and `apply_image` ensures the
applied key/image bounds. Publication ensures on
`Db::open` (threaded through `open_existing_once` /
`open_existing`): master seed active set and
`auth_keys` empty and `master_next >= 1`. Owner
decisions, final: no open scan (the lazy learn
boundary is the claim wording) and no segment-key
deposits (costing note, `design/10` section 5.7:
memory proportional to distinct segment keys for
the life of the `Db`, buying only segment-touched
keys evicted and loaded before first lock), so
`auth_keys` publishes empty and first-learn equality
to the base map for an untouched, untied key is
not claimed. Orphan and internal assertions
contribute no tied cell to the abstract map
(`proofs/Algebra.antt` `tied_lookup_orphan` /
`tied_lookup_internal` /
`map_lookup_orphan_internal`), tested at runtime
with unreachable copied/zero pages appended to the
DB file (exact scan, ghost absent, reopen), and the
fold is tested with exact scans on both the normal
and rebuild paths. Scratch mutation refused:
omitting the undo before-image restoration
(applying `None` instead) breaks `run_recovery`'s
undo ensures, as `undo_omitted_not_fold` /
`undo_after_not_before` witness on the abstract
side. Exact conditional fallback throughout, as
above. Not
claimed: locate image-range/level as a guard ensures
(the guard model does not export latched image
identity), a tree-layer abstract map alone (the map
statement is over composed assertions observed at Tx
pinning validation), first-learn equality to the
recovered base map for an unknown untied key (the
`None` base case above; the lazy learn boundary is
final, no open scan, no segment-key deposits),
enumeration of the normal-recovery base map or a
WAL-byte identity for the segment records, and a
full Tier B claim for the
running system. Load/learn boundary:
learn is claimed only under the tied-lookup check
above; the load transition now resets tied state to
empty, so a tied claim learned before a claim/load
cycle does not survive it.
  latch ordering, and deadlock freedom. The temporal statement now proved is the
  handle-shadow form (section 3): successive operations
  on one `Tx` handle compose through its pinned shadow,
  with correspondence mismatches aborting; it is not a
  literal interleaving-level theorem over other threads'
  steps, and the abstract trace theorem's correspondence
  to real interleavings remains informal. Unlevelled
  `Mutex`/`RwLock` contracts do not even state deadlock
  freedom.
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
  above. No axioms are used; if that ever changes, the
  build prints them and this document must be updated.
