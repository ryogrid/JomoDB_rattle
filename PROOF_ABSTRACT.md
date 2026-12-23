# JomoDB_rattle: an abstract of the formal proofs

Plain-language account of what is proved about current
`master`, what is conditional, assumed, or merely tested.
JomoDB_rattle is an embedded key-value store: B-link tree
of 4 KiB pages, Clock buffer pool, strong strict 2PL
No-Wait transactions, WAL recovery, two files (database
plus append-only WAL). This is a summary, not a spec: the
contracts in the source and
[`docs/VERIFICATION.md`](docs/VERIFICATION.md) are
authoritative and win on any disagreement. See also
[`TODO.md`](TODO.md),
[`docs/verification-build-output.txt`](docs/verification-build-output.txt)
(evidence snapshot), [`design/07-io-claims.md`](design/07-io-claims.md)
(design docs cited by number), and
[`PROOF_ABSTRACT_JA.md`](PROOF_ABSTRACT_JA.md).

## 1. Summary

- **Safety.** Every arithmetic/indexing obligation in the
  library and CLI is discharged: for all inputs, including
  corrupt pages and torn WAL tails, proved code never
  overflows, indexes out of bounds, divides by zero, or
  shifts invalidly, except where it checks and returns an
  error. `#[total]` functions also cannot panic and must
  terminate, assuming no thread is starved.
- **API.** Validation, error well-formedness, and stated
  transaction phase transitions are proved at the entry
  points; no caller discipline is assumed for validation
  (4.1; claim/brand/path preconditions are in section 3).
- **Foundations.** Page structure/surgery, codecs, CRC-32C,
  key comparison, and WAL analysis carry exact contracts,
  several conditional on a page invariant (4.2).
- **I/O.** Every system call has a listed shape (Tier 1),
  and occupancy facts state which ranges writes/syncs
  covered (Tier 2). Occupancy never compares bytes: WAL
  byte contents and physical durability are not proved.
- **Isolation** (REPEATABLE READ level). The No-Wait grant
  rule is exact; no dirty reads hold in exact-provenance
  form for pinning accesses, subject to the first-learn and
  poisoned-`Db` boundaries; pinned keys are stable.
  Phantoms are possible and carry no claim (4.4).
- **Brand algebra.** `Db<B>`/`Tx<B>` and ghost fragments
  exchanged under locks are plumbed through begin/end,
  locking, provenance, residency, commit, write-back, and
  recovery, with an exact conditional fallback (4.5).
- **Deadlock.** Key locks resolve grant-or-deny with no
  waiting outcome (decision level; hypotheses in 4.6). Internal
  locks/condvars/`BufferFull` park are conditional on rank
  order, frame sub-potential, predicate and scheduler
  progress. Livelock/starvation are not claimed (4.6).
- **Abstract model.** Scan, tree invariant, Theorem B
  recovery, redo, and rollback are proved over a model;
  the bridge to real interleavings is informal (4.7).

Headline non-claims: bytes reaching the files, crash
durability, serializability/snapshot isolation, phantom-
freedom, fairness beyond the stated forms, and a second
process on the same files (section 7).

## 2. How to read this document

- **Proved**: discharged by the verified build, no axioms.
- **Conditional**: proved under named hypotheses (an
  invariant, a successful exchange, progress). Dropping
  the hypotheses is not licensed.
- **Assumed**: trust base or named bridge (section 7).
- **Tested**: covered by tests, which sample behaviour
  rather than quantifying over inputs/interleavings.

### Rattle and AnTT in brief

Plain rattle has no runtime checks: overflow and
out-of-bounds indexing are proof obligations, not panics.
Contracts (`requires`/`ensures`) insert no runtime checks;
the code performs the checks they name and the proofs show
they suffice. AnTT is the proof language (`specs/` =
definitions, `proofs/` = theorems). A **ghost fragment**
is a proof-only token recording a fact; an **exchange** is
a contract-level transaction on fragments under a lock,
tying a runtime transition to that fact; a **brand** `B`
distinguishes one instance's fragments from another's.

### Tier 1/2 versus Tier A/B

**Tier 1** = I/O call shapes, **Tier 2** = occupancy
ensures (design/07). **Tier A** = the contract surface
without the literal brand algebra (shadows, watermarks,
union cover); **Tier B** = literal brand fragments, named
by the brand element name, exchanged in the running system
(design/10). Tier B is stronger in identity, not scope:
it still says nothing about bytes.

## 3. The system and its API

| Piece | Role |
|---|---|
| `Db<B>` | Cheap-to-clone, thread-safe handle |
| `Tx<B>` | Move-only transaction, `Send`, not `Sync` |
| B-link tree | 4 KiB pages, Clock buffer pool |
| Lock manager | 64 stripes, No-Wait key locks |
| Log manager | Append-only WAL, flush watermarks |
| Recovery | WAL analysis, redo/undo, rebuild |
| CLI | REPL over the same library |

`Db::<B>::open(path, options, elem)` is the one opening
entry point (`options.frame_count`, default 1024).
Transactions offer `get`/`put`/`delete_`/`scan_range`
(half-open `[start, end)`, empty bound unbounded), then
`commit` or `rollback`. `Db::shutdown` alone terminates:
it aborts active transactions, writes back dirty pages,
appends a Checkpoint, and closes the files; idempotent on
success, retryable on failure.

Brand rules: one brand type per `Db` instance — a second
instance, reopen, or retry after a failed open needs a
fresh brand, and a failed open consumes its brand, so
verified instances are bounded by brand types in source
and there is no verified reopen/retry loop. In proved code
`open` also carries caller-discharged preconditions: the
Tier 1 claim ghost and `always io`, an `IsDbPath`
precondition on the path (checked by `is_db_path`), the
element part exactly the initial part, and the element
name `B`'s `element_name`, instantiated by the caller
(section 7); `Tx` operations and `shutdown` likewise
carry `requires claim` (and `always io` where the abort
backoff clock can run). The surface is
sealed: only `Db<B>`, `Tx<B>`, `DbBrand`, `DbAlgebra`,
`Options`, `Entry`, `Error`, `ErrorState`, `OsError`,
`Result`, `is_db_path`, and version/limit constants are
exported; internal modules are `pub(crate)`.

`Drop` performs no I/O (the claim leaves it no
precondition): dropping a read-only `Tx` releases locks;
a writing `Tx` leaves undo pending, locks retained, for
`shutdown` force-abort or recovery; dropping the last
`Db` without `shutdown` is crash-equivalent. Explicit
`rollback`/`shutdown` are the claimed paths. The CLI
prompt is on by default, suppressed with `--no-prompt`
(`is_terminal` has no claimed form).

## 4. Proved claims

### 4.1 Safety and the API contract

Checks exist where the proof demanded them: LSN/tx-id/
page-count increments are checked additions failing with
`Corrupt`, and frame indices are re-validated after
relocking. `#[total]` covers the pure core (page
accessors, CRC-32C, codec helpers, comparison, split
choice, error constructors); lock/I/O paths are not
total — notably `Tree::root_page_id`, which can block.

API contracts are `ensures` clauses — what the caller may rely on —
not preconditions forbidding bad input:

- **Validation is total.** `Tx::put` never succeeds with an empty key,
  a key longer than 1024 bytes, or a value longer than 4025 bytes.
  `get` and `delete_` likewise never succeed with an empty or
  over-long key; `scan_range` bounds reject over-long only, since
  empty bounds are legal. `Db::open` never succeeds with `frame_count
  = 0`.
- **Internal validation agrees.** The tree layer's key validator
  succeeds only for keys of length 1..=1024 (empty only where
  explicitly permitted), and `Tree::lookup` succeeds only when the
  leaf's high-key length is at most 1024, the bound the transaction
  layer's size arithmetic relies on.
- **Phase transitions.** A fresh transaction state is `Active`; a
  successful abort leaves the phase `Aborted`, including the
  pending-undo retry path; aborting an already-committed transaction
  is an error, not a silent success.
- **Errors are well-formed.** Constructors produce the kind they
  claim, with no OS error attached where none belongs, and error names
  are non-empty.

(The 4025-byte bound is the per-operation limit's outer
edge: values up to 1978 bytes always pass that limit, and
larger ones may be admitted when the target leaf permits;
placement of a ≤1978-byte value is still not guaranteed
in mixed workloads — sections 6–7.) The finer
error-liveness table — which errors leave the transaction
usable, which abort it, `DbClosed` precedence — is implemented and
tested, but its `ensures` clauses remain `TODO(proof)`.

### 4.2 Foundations: pages, codecs, comparison, WAL

**Pages.** Images are 4096 bytes; header fields lie in
their widths, cell sizes in 4..=5053, live content at
most 4096 bytes, field stores preserve length. Structural
validation (key order, non-overlap, keys below high key,
level/type) runs on every load; failure is `Corrupt`.
Ghost `page_keys` decodes the abstract key sequence;
`PageStructOk` states: valid type byte, high-key length
≤ 1024, slot array clear of content, cells legal and
disjoint, keys strictly ascending and below the high key
when present. `init` establishes it; `validate` Ok
implies it. Surgery preserves it with exact effects, as
conditional ensures: insert at a valid position below
the high key / erase add/remove exactly the named
key/cell; compact and header stores (seal, page
LSN, right link) leave the sequence unchanged;
`set_leftmost_child` likewise (or `[[]]` on an empty
internal page); `split_at` partitions exactly (take/drop,
both `PageStructOk`) given left keys below the new high
key. Leaf search equals `lower_bound_of` the sequence,
conditional on `PageStructOk` and the leaf type byte, as
stated at get/lookup/put/erase call sites. Untied cells
and a tree-layer map alone are not claimed (4.5).

**Shapes.** Split point lies strictly inside the list;
minimum cell/separator sizes (≥6/≥12 B) make accounting
terminate; root id ≥ 1; comparison returns −1/0/1. Frame
table non-empty, Clock hand inside it, fetch guards
latched in exactly the requested mode, `fetch_new` never
succeeds in read mode, pin counts saturation-checked. Watermarks:
`flushed ≤ written ≤ next`. Lock manager: 64 stripes,
index in 0..=63.

**Codecs/CRC.** Byte load/store, page (meta/tree/cell;
seal = verify), and log-record round-trips are proved;
`compare_bytes` is a total order with dictionary-order
sign. CRC-32C equals its specification for all inputs
(`"123456789"` → `0xE3069283`; empty → 0). Log encoding
has the claimed length with explicit field truncation;
decoding rejects spans not fitting the buffer.

**WAL analysis.** `analyze_wal` returns the longest valid
prefix, committed/loser classification per the stated
rule, and the true maximum `max_tx_id`; the next seed
exceeds it, or is `None` exactly at the u64 maximum.

### 4.3 I/O: call shapes and occupancy

Tier 1 confines every system call to a listed shape:
opens of database/WAL/rebuild paths with stated flags,
rename `.rebuild` over the database, removal of
`.rebuild`, positioned reads/writes, fsync, ftruncate,
fstat, close, clock reads, and CLI terminal shapes
(session start, read fd 0, write fd 1, raw write fd 2),
  on descriptors from those opens or the standard streams.
No library/CLI function is `#[unconfined]`; one claim
covers the program, so terminal shapes are admitted in
the library's claim though it makes none of those calls.

Tier 2 occupancy, in session-history terms:

- **Disk.** A successful WAL write covers its range and
  the contiguous prefix `[base, covered)` (`base` = WAL
  end at open; reopen excludes the pre-existing prefix;
  `covered` reaches the write's end unless the write
  started past the covered prefix). A successful flush
  ends a made WAL session with a sync postdating writes
  covering that prefix. Page writes and DB syncs
  likewise cover the page range / end, with a successful
  sync, in a made DB session.
- **Log manager.** Invariant `base ≤ flushed ≤ written
  ≤ next`; each byte of `[base, written)` was landed by
  some made WAL session (possibly a different one per
  byte); once `flushed > base`, some such session synced
  after covering writes. `flush_up_to(target)` implies
  union cover to some `goal ≤ target`, synced if
  `goal > base`.
- **`flush_exact(target, agree)`** success implies the
  agree fragment has `synced >= target`, named as the
  brand element. Short sync or target past next LSN
  errors and poisons (no silent clamp/meeting); on error
  `synced` is at least its old value.
- **Commit.** Writing-commit success leaves the handle
  agree fragment `synced >= durable_end` (Commit record
  end), brand-named, plus the shadow form
  (`synced_shadow >= durable_end`, union cover to
  `goal <= durable_end`, a synced session). Read-only
  commit: `durable_end = 0`, no further synced claim.
- **Write-back** success first leaves its scratch agree
  fragment `synced >= page_lsn`, brand-named, before the
  page joins the written-pages set (meeting `write_page`
  calls since wiring; pre-wiring initialization excluded)
  and `AgreeDbWritten(page)` is issued; a made DB session
  covered the page range. The set is historical (written
  at least once since wiring): it does not state that the
  page's current disk image equals its deposit, that it
  is still dirty/clean, or that a later load returns the
  written image.
- **Bounds.** Appended records occupy `[lsn, lsn+size)`,
  `lsn+size < 2^64`, `size ≥ 25`. Recovery:
  `last_checkpoint_lsn ≤ valid_log_end ≤ wal_size`;
  records read lie within the WAL, ≥ 25 B. Shutdown
  checkpoint LSN uses checked addition.

Boundary: commit/write-back/begin-end are literal
brand-named fragment statements; other cover is a
per-byte union over any WAL session, synced component
"some session, some base". Commit-record contents, WAL
bytes in the synced prefix, storage-stack sync semantics,
and crash outcomes are not proved. The protocol (WAL
rule, flush before write-back, checkpoint after
force-abort, torn-page rebuild) is crash-tested.

### 4.4 Isolation: grant rule, provenance, pinning

**Grant rule.** `grantable` is `true` iff no other holder
conflicts (conflict-free = both Shared), `false` only
with a named conflicting holder. A grant records the
requester once at the stronger mode, preserving others;
release removes exactly the requester. Stored entries
satisfy: no transaction twice, Exclusive sole, non-empty.
Hence a holder excludes other Exclusive grants, etc.
Bookkeeping: granted `acquire_lock` records the key and
never drops one, denied leaves `lock_keys` unchanged,
`release_locks` empties it; the list is duplicate-free
and contains every Active/Aborting write-set key.

**No dirty reads (exact provenance).** Each stripe's
`AuthKey` assertion/mirror records committed or
uncommitted-by-T, with exact value and before-image.
Every pinning access (`get`, `put`/`delete_` before-image
and read-your-writes, returned scan keys) states
`ObservedExact`: observed value committed-or-own, Shared-
only forces committed, returned provenance equals the
observed bytes. `validate` runtime-compares cell bytes
to the stored value, refusing (caller aborts) on
mismatch. Learned provenance stays in the stripe deposit
after holder-entry removal: no relearn-after-removal for
learned keys in the `Db`'s life. Boundaries: first learn
of an untouched, untied key (incl. after reopen,
`auth_keys` empty) defines the cell as committed —
equality to the recovered base map is not claimed (no
open scan/deposits; learn only under tied-lookup check).
Poisoned commits carry no durability ensures, their
values are not claimed observable, and observations on a
poisoned `Db` are excluded. Phantoms carry no claim.

**Pinned stability.** While `T` holds Shared/Exclusive,
no other holds or can be granted Exclusive (nor Shared
if `T` is Exclusive), denial names a holder, no other
actor's `mark_*` can fire, provenance is committed
(Shared) or committed-or-own (Exclusive), and `T`'s entry
and class survive others' grants/releases. `mark_*`
states version ≥ 1 with the actual count as witness.
Abstract single-key trace induction composes this: a
trace never releasing `T` ends pinned, marks `T`'s own;
others-only traces leave provenance exactly unchanged.
Trace-to-interleaving correspondence is informal.

The `Tx` pinned-view shadow (cleared by force-abort/
commit/rollback) gives temporal ensures: successful
`get`/`put`/`delete_` state the new entry and that a
prior pinned view equals the before-image/observed
value, runtime-checked; `scan_range` returns ascending,
in-range, duplicate-free entries matching the shadow.
Completeness/phantom-freedom are not claimed.

### 4.5 The brand algebra in the running system

The counted assertion algebra is plumbed into the running system, not
only stated over a model:

- **Begin/end.** Under the lifecycle mutex, AuthMaster is
  the tx-id source: a begun id was not active, is added,
  next advances past it, handle agree fragment issued by
  the same exchange. Failed begins (closing/closed, sticky
  WAL error, absent master, exhausted ids) consume no id;
  exhaustion is `Corrupt`, never a wrap. The `TxView`
  bundle in `TxState` holds the pinned mirror and a
  write-history appending exactly `(key, before)` per
  write push (suffix retained across undo pops). Finishing
  runs the end exchange, removing the id if the master is
  present; writing-drop/pending undo retain bundle and
  slot until a finishing retry. The reservoir carries
  master mirrors across open attempts, next id ≥ seed.
- **Lock exchange and provenance.** Stripe `AuthKey` fragments and pin
  fragments cover grant, denial, re-lock, upgrade, release, validate
  learn/compare, and every mark. Where an exchange succeeds, the
  lock-table transition is stated in exchange form, and learned
  provenance is retained in the stripe deposit after the runtime
  holder entry is removed.
- **Tied registry.** The registry fragment carries tied
  leaf/internal/orphan page assertions: writer and recovery ties,
  load/claim tied reset, separator-only posting ties, split
  activation, and root publication. Tied cells agree with known
  provenance, and the abstract map is `map_lookup`/`own_lookup` over
  the composed assertions as observed at Tx pinning validation. A
  load/claim reset clears tied state.
- **Recovery fold.** Normal recovery is base-relative: `recovered =
  fold_images base_map (recovery_apps segment)`, with `base_map` not
  enumerated. Torn-page rebuild is complete over the empty map:
  `rebuilt = fold_images empty_map (rebuild_apps whole_prefix)`.

**Exact conditional fallback.** If an exchange cannot be made — absent
fragment, mirror or agreement disagreement, unknown or non-target
page, candidate or partition failure, bound/level/epoch overflow, or
publication disagreement after a successful runtime swap — the runtime
operation proceeds with its exact stated result, mirrors/fragments are
unchanged by the failed exchange, a writer/undo bundle is dropped
where applicable, and no Tier B exchange claim attaches to that
operation. The non-exchange public-API ensures of 4.1
and 4.4 still hold. Not
claimed: first-learn equality to the recovered base map for an
untouched, untied key; untied deposit cells/separators or range
disjointness for range-unknown pages; locate image-range/level as a
guard ensures; a tree-layer abstract map alone; enumeration of the
normal-recovery base map; WAL-byte segment identity.

### 4.6 Deadlock freedom, in two forms

**Key locks (No-Wait, decision level).** Every request
resolves grant-or-deny exactly once, no waiting outcome
(`grant_or_deny` by holder-list induction,
`grant_or_deny_exclusive`, `grant_xor_deny`), assuming
modes are the two real ones (`LockMode` = Shared/
Exclusive by enum inspection) and `grantable`'s ensures.
Denial is the trace model's kind-1 self-loop, grant its
kind-0 step; with no waiting kind, no key-lock wait-for
edge or cycle can form. That is the whole claim. Denial
aborts the requester (call-site inspection);
abort-and-retry can livelock/starve.

**Internal waits (conditional).** Internal
`Mutex`/`RwLock`/`KeyedMutex`, two condvars, and the
`BufferFull` park follow a rank order (highest first):

```
close > lifecycle > TxState > frame > stripe >
registry > shape > master > root > meta >
pool_state > agree > test > flush > log_state >
wal_file > auth_wal > db_file > auth_db
```

A linear **rank token** at the minimum held rank is
threaded through lock sites: acquiring at/above it is
refused by the verified build (frame-to-frame acquisition
is the exception, via `enter_frame` below), release
restores the prior minimum via a linear save, I/O under a guard stays legal.
All classes are token-enforced, no boundary mints;
`entry` alone mints, at public-entry/Drop/pre-publication
points holding no internal lock (and in the unproved
test driver). The **sealing audit** (a test script, no
production exceptions; section 7) checks no lock site
escapes the discipline. `enter_frame` refuses
stripe-or-lower → frame; frame-to-frame order is the
sub-potential bridge below.

Abstract wait-for nodes are `(rank, sub-potential)`,
lexicographic; only frames use nonzero sub-potential.
Steps: blocking acquisition holding a higher node,
condvar reacquisition retaining higher locks, structural
frame edges with decreasing sub-potential. Path induction
gives last node < first, hence no cycle/closing step.
The `BufferFull` park adds no edge and is deadline-
bounded (100 µs backoff doubling to 2 ms, 10 s/entry,
token at TxState/frame rank across `park_timeout`; key
requests against it are denied, not queued). Bounded
exit per entry is claimed, modulo the duration of the
last undo attempt after the final wake; retry success
is not.

Claim, exactly: if (i) blocking acquisitions follow the
rank order (token-enforced, sealing-audited), (ii) frame
structural edges admit a decreasing sub-potential
(descent level drops; move-right/scan high keys strictly
rise; runtime-guarded to `Corrupt`), (iii) condvar
predicates progress (waiters wake true or sticky-error),
and (iv) the scheduler runs runnable threads, then no
threads are deadlocked on internal locks, condvars, or
the park. Further bridges: B-link structural validity;
pin protocol (eviction victim latch-free, load latch
before any guard); retained-fragment uniqueness with
bounded learn retry/poison exit; I/O completion;
thread-to-step reading. Sub-potential existence and that
reading are documented bridge, not contracted. Fairness
is not claimed: arbitrary waits, livelock/starvation,
`BufferFull` success, RwLock writer starvation.
Unlevelled std contracts do not state this at all.

### 4.7 The abstract model

Over the abstract model, the following are proved: scan completeness
and order, the whole-tree invariant, Theorem B recovery on both paths,
redo idempotence, and rollback correctness, including before-image
restoration and pending-undo resume. These theorems quantify over the
model's maps, pages, and log segments under the model's stated
abstractions and hypotheses — an idealised tree and log, with
concurrency, byte layout, and the storage stack abstracted away. They
are the cleanest statements of what the algorithms are meant to
achieve, and the real-code counterparts are the conditional statements
of 4.4 and 4.5.

The bridge from model to program is informal, not machine-checked —
for these theorems, for the abstract trace induction of 4.4, and for
the wait-for model of 4.6. Nothing in the verified build checks that a
real execution is an instance of the model; that correspondence rests
on the design notes and on testing.

## 5. Where each claim lives

| Claim | Artefacts |
|---|---|
| Safety, API, phases | [`crates/jomodb/src/`](crates/jomodb/src/lib.rt), [`crates/jomodb-cli/src/main.rt`](crates/jomodb-cli/src/main.rt) |
| Pages, surgery, search | [`specs/Page.antt`](crates/jomodb/specs/Page.antt), [`proofs/Page.antt`](crates/jomodb/proofs/Page.antt), [`src/page.rt`](crates/jomodb/src/page.rt) |
| Codecs, CRC, compare | [`proofs/Codec.antt`](crates/jomodb/proofs/Codec.antt), [`proofs/Bytes.antt`](crates/jomodb/proofs/Bytes.antt), [`proofs/ErrCrc.antt`](crates/jomodb/proofs/ErrCrc.antt) |
| WAL analysis, recovery | [`specs/Recovery.antt`](crates/jomodb/specs/Recovery.antt), [`proofs/Recovery.antt`](crates/jomodb/proofs/Recovery.antt), [`src/recovery.rt`](crates/jomodb/src/recovery.rt) |
| I/O shapes (Tier 1) | [`design/07-io-claims.md`](design/07-io-claims.md), [`proofs/Disk.antt`](crates/jomodb/proofs/Disk.antt) |
| Occupancy (Tier 2) | [`design/07-io-claims.md`](design/07-io-claims.md), [`proofs/Tier2.antt`](crates/jomodb/proofs/Tier2.antt), [`proofs/LogManager.antt`](crates/jomodb/proofs/LogManager.antt) |
| Grant rule, exclusion | [`design/08-repeatable-read.md`](design/08-repeatable-read.md), [`proofs/LockManager.antt`](crates/jomodb/proofs/LockManager.antt) |
| Key-lock deadlock | [`proofs/NoWait.antt`](crates/jomodb/proofs/NoWait.antt), [`design/08-repeatable-read.md`](design/08-repeatable-read.md) |
| Exact provenance | [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md), [`proofs/Prov.antt`](crates/jomodb/proofs/Prov.antt) |
| Pinned stability, trace | [`proofs/Pinned.antt`](crates/jomodb/proofs/Pinned.antt), [`proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt), [`proofs/PinnedShadow.antt`](crates/jomodb/proofs/PinnedShadow.antt) |
| Brand algebra, registry, fold | [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md), [`specs/Algebra.antt`](crates/jomodb/specs/Algebra.antt), [`proofs/Algebra.antt`](crates/jomodb/proofs/Algebra.antt), [`proofs/Brand.antt`](crates/jomodb/proofs/Brand.antt), [`src/brand.rt`](crates/jomodb/src/brand.rt) |
| Abstract model | [`design/11-abstract-model.md`](design/11-abstract-model.md), [`specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt), [`proofs/Abstract.antt`](crates/jomodb/proofs/Abstract.antt) |
| Internal deadlock | [`design/12-internal-deadlock-freedom.md`](design/12-internal-deadlock-freedom.md), [`specs/Deadlock.antt`](crates/jomodb/specs/Deadlock.antt), [`proofs/Deadlock.antt`](crates/jomodb/proofs/Deadlock.antt), [`src/rank.rt`](crates/jomodb/src/rank.rt) |
| Repeatable-read boundary | [`design/08-repeatable-read.md`](design/08-repeatable-read.md), [`proofs/RepeatableRead.antt`](crates/jomodb/proofs/RepeatableRead.antt) |
| Inventory of claims | [`docs/VERIFICATION.md`](docs/VERIFICATION.md) |

## 6. What the proof found

- **False abort contract**: "successful abort leaves
  `Aborted`" failed on the pending-undo retry path; the
  code was fixed to match.
- **`root_page_id` not total**: it takes a blocking lock;
  totality covers only the pure core.
- **Wrapping counters**: LSN/tx-id/page-count increments
  are now checked additions failing with `Corrupt`;
  tx-id exhaustion consumes no id.
- **1978-byte counterexample**: ≤1978 B passes the
  per-operation limit, but a large value then a max-length
  key can make it unplaceable; `ValueTooLarge` + abort is
  documented/tested, not proved away.
- **Hang paths**: notifier-less log-geometry waits,
  oversized-write buffer misalignment, missing flush/
  retained-take notifications, an unbounded restore learn
  spin, and corrupt cyclic page links. Now: sticky
  `Corrupt` poison, notifications, bounded retry, or
  `Corrupt` before re-fetch — the hang is removed or
  becomes an error.
- **Drop/prompt**: `Drop` does no I/O and the CLI prompt
  needs `--no-prompt` (section 3).

## 7. Assumed, tested, and not claimed

**Assumed.** The rattle compiler, std contracts, and AnTT
at rattle commit
`3237c1496bb7566637d2bacf51c67d8c984d4e56` ("Initial
release"; no version number), plus caller discharge of
the `open` brand, claim, and `IsDbPath` requires (and
the `Tx`/`shutdown` claim requires, section 3). No
axioms, no user `Owns`
(the one `unsafe impl Algebra` names the proved
composition); if that changes, the build prints axioms
and the inventory must be updated. Bridges: model-to-
program correspondence, B-link structural validity,
frame sub-potential/thread-to-step, pin protocol,
retained-fragment uniqueness, predicate progress, I/O
completion, scheduler progress.

**Tested, not proved.** `./tests/run-all.sh`: sealing
audit, unit suite (304 checks), REPL transcripts, crash
harness (`kill -9`, torn-page rebuild), concurrency
stress, and C++ cross-compatibility both directions incl.
mutual crash recovery (skipped with `SKIP_COMPAT=1` or
when the C++ tree is unavailable). Behaviour/byte parity, durability
protocol, error-liveness table, and REPL wording rest on
these tests.

**Not claimed.**

- I/O byte contents, WAL bytes in the synced prefix, storage-stack
  sync semantics, torn writes below the page/WAL granularity the
  format handles by CRC/rebuild, and physical crash/power-loss
  durability. "Commit succeeded ⇒ data survives a crash" is tested.
  The historical written-pages set likewise claims no current
  disk-image content (4.3).
- First-learn equality to the recovered base map, enumeration of that
  base map, WAL-byte segment identity, untied cells/separators, range
  disjointness for range-unknown pages, locate image-range/level as a
  guard ensures, and a tree-layer abstract map alone.
- Serializability, snapshot isolation, scan snapshot equality,
  phantom-freedom, and a literal interleaving-level theorem over other
  threads' steps for the running system.
- Liveness and fairness: arbitrary waits, abort-and-retry
  livelock/starvation, `BufferFull` retry success, RwLock writer
  starvation.
- Termination and panic-freedom outside `#[total]`; elsewhere the code
  may block or abort on panic.
- A second process on the same files (files are not locked), and the
  unconditional 1978-byte placement guarantee in mixed workloads.
- Stronger functional properties still marked `TODO(proof)` in the
  sources.

The test helper (`jomodb-test-helper`) is `proved = False`, in its own
Bazel package, with the tree's one pre-existing `#[unconfined]`; it
and everything in `tests/` are outside the verified surface. `bazelisk
build //crates/jomodb:all` therefore builds only proved targets. The
plain `./build.sh` build (`rattle build --unproved`) compiles the same
sources without proof checking and carries no guarantee.

## 8. Verifying it yourself

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
```

Bazel 9.3.1 is pinned in `.bazelversion`; bazelisk fetches it. A
rattle tree is required: `MODULE.bazel` points at it with an absolute
`local_path_override` (`/home/ryo/work/rattle/rattle`) — edit that
path if your tree is elsewhere. The build succeeds only when every
proof goal is discharged, and it uses no axioms. The verification
targets are the `jomodb` library and the `jomodb-cli` REPL, with AnTT
`specs/` and `proofs/` beside each.
[`docs/verification-build-output.txt`](docs/verification-build-output.txt)
is a snapshot of verified-build evidence, kept as a record; rerunning
the command above is the check, not the snapshot.

## 9. Glossary

- **Pinning access**: access holding the key lock while
  observing (`get`, before-image/read-your-writes,
  returned scan keys); isolation claims use these.
- **Provenance**: ghost record committed vs
  uncommitted-by-T, with exact value/before-image.
- **Fragment/exchange**: proof-only fact token / locked
  contract transaction tying a transition to it.
- **Brand**: `B` in `Db<B>`/`Tx<B>`; one per instance,
  consumed even by a failed open.
- **Tied/untied**: registry assertion links a cell/
  separator to known provenance, or not (no claim).
- **Conditional fallback**: failed exchange ⇒ exact
  stated result, fragments unchanged, no exchange claim.
- **Rank token**: linear token at the minimum held rank;
  acquiring at/above it is refused by the build.
- **Wait-for edge**: X waits for Y's lock. Key locks form
  none; internal edges are proved acyclic in the model.
- **Tier 1/2**: I/O shapes / occupancy. **Tier A/B**:
  non-literal surface / literal brand fragments.
- **Occupancy / made session**: which byte ranges writes
  and syncs in a session (one opening of a file) covered,
  in session-history terms — never which bytes.
- **Agree fragment / shadow**: the fragment recording a
  synced watermark (`synced >= …`), brand-named in Tier B;
  a shadow is its non-literal Tier A counterpart.
- **AuthMaster / reservoir**: the fragment that is the
  transaction-id source and active-set record; the
  reservoir carries its mirrors across open attempts.
- **Sub-potential**: the extra decreasing measure that
  orders frame-to-frame structural edges within the one
  frame rank (4.6); its existence is a bridge, not proved.
