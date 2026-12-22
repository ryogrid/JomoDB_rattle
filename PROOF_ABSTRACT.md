# JomoDB_rattle: an abstract of the formal proofs

This document explains, for readers without a background in
formal methods, what has been **formally proved** about
JomoDB_rattle — a port of the embedded key-value store
[JomoDB](https://github.com/ryogrid/JomoDB) to the
[Rattle](https://github.com/anthropics/rattle) language — what
has *not* been proved, and roughly how each proof goes.

It is a plain-language summary. The authoritative statements
are the contracts in the source code
([`crates/jomodb/src/`](crates/jomodb/src/),
[`crates/jomodb-cli/src/`](crates/jomodb-cli/src/)) and the
detailed inventory in
[`docs/VERIFICATION.md`](docs/VERIFICATION.md). Where this
document and those disagree, they win.

**Status note.** This file describes `master` after Tier B
phase 7, the key-lock deadlock-freedom proof, and Phases
A/B1-B3 of the internal deadlock-freedom program
(2026-12-23; B2+B3 in one combined commit): the brand redesign phases 0-7 have landed —
public brand API, sealed internal surface,
session/master/stripe/registry fragments, tied page
assertions, the recovery fold, and final wording/evidence —
every key-lock request is proved to resolve grant-or-deny
with no waiting outcome (section 4.4), the abstract
internal wait-for model is proved acyclic, and the
every internal lock class enforces the rank order by
contract through linear rank tokens (design/12).
Internal deadlock freedom of the running system is
claimed in the conditional form of design/12
section 5, with named bridge assumptions and
livelock/starvation excluded (section 7). Two terms used early: a *pinning access* is an
operation that locks a key and observes or sets its value
(section 4.4), and *Tier A / Tier B* distinguish the
earlier shadow/existential forms from the literal
brand-based exchange forms now landed (conditional on the
exchange succeeding; exact conditional fallback, section
7).

- Proof work plan and progress: [`TODO.md`](TODO.md)
- Detailed inventory of proved / not proved:
  [`docs/VERIFICATION.md`](docs/VERIFICATION.md)
- Captured verified-build output:
  [`docs/verification-build-output.txt`](docs/verification-build-output.txt)
- Design documents: [`design/`](design/)

---

## 1. In one paragraph

JomoDB_rattle is an embedded key-value store: 4 KiB pages, a
concurrent B-link tree, a write-ahead log (WAL), strong
strict two-phase locking (SS2PL) with No-Wait conflict
handling, and crash
recovery — byte-compatible on disk with the original C++
JomoDB. Its library and command-line REPL are written in
plain Rattle with contracts, and **every contract is
discharged by a machine-checked proof**: the verified build
(section 8) succeeds with no open goals, no axioms, and no
function exempted from confinement (`#[unconfined]` count is
zero). In plain terms, what is proved includes: the code
cannot overflow an integer or index out of bounds on any
input reachable through the proved entry points, including
corrupt files; every system call it makes has one of a
listed set of shapes, with proved bounds on what its WAL
writes and syncs cover (section 4.3 gives the exact
qualifiers); for pinning accesses through the public API,
the observed value is classified by exact provenance as
committed or the transaction's own, and while a key is
pinned the per-step invariant excludes conflicting grants
and other actors' provenance transitions on it (phantoms
in range scans are allowed, as ANSI REPEATABLE READ
permits; a literal interleaving-level theorem over other threads' steps is section 7 territory); the on-disk codecs, CRC, key
ordering, log analysis, page invariants, and split
arithmetic are proved correct; and rollback, scan
completeness, whole-tree invariants, and crash recovery to
the committed state are proved over an abstract model whose
connection to the real code is informal, alongside the
real-code Tier B statements: conditional exchange-form
lock-table transition with learned provenance retained
after entry removal, tied-residency abstract map observed
at pinning validation, literal agree-fragment commit and
write-back identity, transaction ids allocated by the
master fragment with exhaustion answering `Corrupt`
instead of wrapping, and a recovery fold that is
base-relative for normal recovery and complete for
rebuild. That last
qualification — and a few others — are spelled out in
section 7, because an honest boundary is part of the result.

## 2. A short guide to Rattle and AnTT

Two languages are involved, and it helps to know which does
what.

**Rattle** is the programming language. It looks like Rust —
structs, enums, traits, `Mutex`, threads — with one big
difference: it does not check arithmetic or indexing at run
time. Instead, every operation that could overflow, go out
of bounds, or divide by zero becomes a **proof obligation**:
someone (usually the compiler's default tactic, sometimes a
handwritten lemma) must prove it cannot happen, or the
verified build fails. Functions can carry **contracts**:
`requires` clauses (what the caller must establish) and
`ensures` clauses (what the function guarantees on return).
Attributes refine the promise: `#[total]` means "cannot
panic and must terminate (assuming no thread is starved)",
and `#[unconfined]` would mean
"may do arbitrary I/O and promise nothing" — this codebase
uses it nowhere in the library or CLI. Types can carry
**ghost** fields and invariants: facts that exist only in
proofs, cost nothing at run time, and let contracts talk
about state (for example, "this lock entry's holders never
contain a transaction twice").

**AnTT** is the proof assistant, in the family of Agda and
Lean. It is where the vocabulary of contracts is defined
(the `specs/` folders beside each crate), where loop
invariants and lemmas live (the `proofs/` folders), and
where a few theorems about abstract models are proved by
induction. A useful mental picture: Rattle code says what
the program *does*, contracts say what it *promises*, and
AnTT checks that the promises follow. If a contract is
false, the build does not merely warn — it refuses, and
prints the unproved goal with the facts available at that
point. Several bugs below were found exactly that way.

One consequence is worth stating early. A plain `Mutex` in
Rattle has a trivial contract-visible model: a caller
cannot name what is inside it in a contract that composes
across lock acquisitions. (Types stored inside can still
carry ghost invariants of their own, which is how the lock
entries and log state below get their per-step facts.) Much of the interesting
state of a database (lock table, buffer pool frames, tree
pages) sits behind mutexes and read-write locks, so some
statements that are easy to say in English — "the tree as a
whole maps each key to its value" — cannot be stated
directly over mutex contents. Tier B closes much of that
gap with branded assertion fragments exchanged under the
locks (conditional exchange form, section 7); where a
statement still cannot be phrased that way, the project
proves it over an abstract model in AnTT and documents
the informal bridge.

## 3. The database in brief

| Part | Role |
|---|---|
| Pages / buffer pool | 4 KiB pages, Clock eviction, per-frame latches |
| B-link tree | Key search, insert, delete, range scan; right links let searches move sideways during splits |
| WAL | Changes are logged before pages are written back; recovery redoes committed work and undoes losers |
| Transactions / locks | Per-key shared/exclusive locks, held to transaction end (SS2PL); a conflicting request aborts the requester immediately (No-Wait) |
| Recovery | On open: analyse the log, redo from the last checkpoint, undo uncommitted transactions; rebuild from the WAL if pages are torn |

The file format is byte-compatible with the C++ original,
verified by tests in both directions (each implementation
opens, writes, crashes, and recovers the other's files).
That compatibility is *tested*, not proved — see section 7.
Two behaviour changes were forced by the IO claim and are
worth knowing: `Drop` performs no I/O (explicit
rollback/shutdown are the claimed paths; dropping the last
handle is crash-equivalent), and the REPL prints its prompt
by default, suppressed with `--no-prompt`, because
`is_terminal` has no claimed form.

## 4. What is proved, grouped

### 4.1 Safety: the code cannot do the undefined things

This is the largest and most uniform part. For all inputs
reachable through the proved entry points and their stated
preconditions — corrupt on-disk pages, torn WAL tails,
absurd argument lengths — the library and CLI never
overflow or underflow an integer, never index a slice,
vector, page
image, or slot array out of bounds, and never divide by
zero or shift invalidly. Where such a situation could
arise, the code checks explicitly and returns an error
(`Corrupt`, `ValueTooLarge`, …) instead. Several checks
exist only because the proof demanded them: LSN,
transaction-id, and page-count increments are checked
additions that fail rather than wrap, and buffer-pool frame
indices are re-validated after relocking rather than
trusted across lock acquisitions.

Functions marked `#[total]` additionally cannot panic and
must terminate (assuming no thread is starved). That covers
the pure computation core: page accessors, CRC-32C,
log-record encode/decode helpers, key comparison, split
choice, error constructors. Anything that waits on a lock
or does I/O is not total, and the contracts say so.

*How it goes:* mostly automatically. The default tactic
discharges the arithmetic and indexing goals once loop
invariants are supplied; the human work was writing those
invariants and adding the defensive checks above. Details:
[`docs/VERIFICATION.md`](docs/VERIFICATION.md) section 1.

### 4.2 The public API keeps its promises

Contracts on the public API are stated as `ensures` — what
the caller may rely on — not as preconditions that forbid
bad input, so no caller discipline is assumed:

- `put` never succeeds with an empty key, a key over 1024
  bytes, or a value over 4025 bytes; `get` and `delete_`
  likewise reject empty or over-long keys, and
  `scan_range` rejects over-long bounds (empty bounds are
  legal); opening with
  `frame_count = 0` never succeeds.
- A fresh transaction is `Active`; the internal abort
  transition, on success, leaves it `Aborted`, including
  the pending-undo retry path, and aborting a committed
  transaction is an error, not a silent success. (The
  public `Tx::rollback`/`commit` phase ensures are still
  to be written; the internal transitions are proved.) (This clause was false as first
  written; the code was fixed to match it, not the other
  way round — a good example of the proof process catching
  a real discrepancy.)
- Error constructors produce the kind they claim, with no
  stray OS error attached where none belongs, and error
  names are non-empty.

The finer error-liveness table (which errors leave a
transaction usable, which abort it, `DbClosed` precedence)
is implemented and tested, but its `ensures` clauses are
not yet written.

### 4.3 I/O: every system call has a listed shape, and WAL coverage is bounded

Early in the project all I/O was `#[unconfined]` — safe,
but silent about what the program actually does to files.
That has been replaced by an **IO claim**: a ghost
predicate over the whole system-call log, stated once at
the entry points and threaded through the I/O-performing
call paths. The proved statement (Tier 1) is that every
system call the library or CLI makes has one of the listed
shapes: opens of the database, WAL, or rebuild path with
the stated flags; renaming the rebuild file over the
database; removing the rebuild file; positioned reads and
writes on descriptors obtained from those opens; fsync;
ftruncate; fstat; close; clock reads; and the CLI's
terminal shapes.
Anything else — a sequential write, an unlisted open, a
socket, an exec — would make the proof fail.

On top of the shapes, **occupancy** ensures (Tier 2) bound
what the writes cover, in terms of the history of file
sessions. Two qualifiers matter throughout. Coverage is
relative to `base`, the WAL end at open, so on reopen the
pre-existing prefix is excluded. Coverage above the disk layer is
otherwise a per-byte *union* over WAL-opened sessions;
the literal identity statements are exactly the
agree-fragment commit/write-back and AuthMaster
begin/end statements below, tied to the brand element
name, and they compare watermarks, never bytes.

- At the disk layer, a successful positioned WAL write
  covers its range and the contiguous prefix
  `[base, covered)`, with `covered` reaching the write's
  end unless the write started past the covered prefix; a
  successful flush ends a WAL-opened session with a sync
  postdating writes covering that prefix.
- The log manager's watermarks always satisfy
  `base ≤ flushed ≤ written ≤ next`, and every byte of
  `[base, written)` was landed by a write in some
  WAL-opened session (the session may differ per byte).
- `flush_exact(target, agree)` succeeding implies the
  caller's agree fragment has `synced >= target`, with
  the agree fragment's name equal to the brand element
  name — a short sync errors and poisons the database
  instead of silently clamping. Page write-back first
  leaves its per-call scratch agree fragment with
  `synced >= page_lsn` (scratch fragment name equal to
  the brand element name) before the page joins the
  historical written-pages set and an
  `AgreeDbWritten(page)` fragment is issued. The
  written-pages set records meeting `write_page` calls
  since wiring, carried across open attempts;
  pre-wiring plain initialization writes are not in it.
- A writing commit that succeeds leaves the transaction
  handle's agree fragment with `synced >= durable_end`
  (the Commit record's end) and the agree fragment's
  name equal to the brand element name, in addition to
  the Tier A shadow/union-cover statement. A read-only
  commit resets `durable_end` to 0. Byte contents and
  physical durability are still not proved (section 7).

*How it goes:* the claim is a predicate, not a runtime
token, so it composes with mutexes, group commit, and
concurrent transactions without restructuring the code.
The design, including the exact boundary (offsets and
coverage are proved; the *bytes* are not compared; the
commit and write-back statements above are literal
agree-fragment statements tied to the brand element
name, the begin/end slot statements
are literal AuthMaster statements, and no
other literal same-session identity above the disk
layer is claimed), is in
[`design/07-io-claims.md`](design/07-io-claims.md).

### 4.4 Isolation: no dirty reads, pinned keys are stable

This is the transaction-isolation core. A *pinning access*
is an operation that locks a key and observes or sets its
value: `get`, `put`/`delete_` (including their
before-images and read-your-writes), and each key a
`scan_range` returns. Two statements are proved:

1. **No dirty reads.** Every pinning access observes a
   value that is classified, by a per-key provenance ghost
   kept in the lock entry, as *committed* or *the
   transaction's own write* — and if the transaction holds
   only a Shared lock, committed is forced. The provenance
   is exact: it stores the value itself, the cell bytes
   are compared against it at run time while the entry is
   alive, and a mismatch aborts rather than answering.
   The internal surface is sealed (`pub(crate)`), so
   there is no public internal bypass; transaction ids
   are allocated by the master fragment and exhaustion
   answers `Corrupt` rather than wrapping. This excludes
   observing another's uncommitted change, including from
   a dropped or still-undoing writer, whose locks are
   retained until undo completes. Learned provenance is
   retained in the stripe deposit after holder-entry
   removal, so relearn-after-removal is retired for
   learned keys; first learn after reopen of an
   untouched, untied key is the remaining boundary
   (section 7).
2. **Pinned-key stability.** While a transaction holds
   Shared or Exclusive on a key, no other transaction
   holds or can be granted Exclusive on it (nor Shared, if
   it holds Exclusive); a denied request names a
   conflicting holder; no provenance transition by another
   actor can fire on the key, so no other transaction's
   update, delete, or insert-over can take effect through
   the provenance discipline; and the holder entry and its
   provenance class survive other transactions' grants
   and releases. The transaction handle also carries a
   pinned-view shadow (cleared on commit, rollback, and
   force-abort), so successive *successful* operations on
   one handle compose temporally: a previously pinned view
   equals the before-image a later operation sees, with a
   runtime correspondence mismatch aborting rather than
   answering, and `scan_range` returns entries that are
   ascending, in range, duplicate-free, and matching the
   shadow.

3. **Key-lock deadlock freedom (No-Wait).** Every key
   lock request resolves grant-or-deny exactly once:
   grantable, or denied with a named conflicting holder,
   never left waiting (`grant_xor_deny` in
   `crates/jomodb/proofs/NoWait.antt`, tied to
   `grantable`'s true/false ensures; denial is the trace
   model's state-unchanging kind-1 step). So no wait-for
   edge between transactions over key locks can form and
   a key-lock deadlock cycle is impossible. Internal
   mutex/latch/condvar waits are covered separately by
   the conditional claim of design/12 section 5
   (section 7). Liveness is not claimed -- a denied
   requester aborts (call-site inspection) and
   abort-and-retry can livelock or starve.

Together these are the load-bearing parts of REPEATABLE
READ for point keys, in per-step and handle-shadow form.
They are not a literal interleaving-level theorem over
real thread execution (section 7); the lock-table
transition itself is stated in conditional exchange form
(section 7). **Phantoms
are allowed**, explicitly: a scan locks only the keys it
returns, so a key another transaction inserts into a
scanned range can appear on rescan. That is ANSI
REPEATABLE READ, not serializability and not snapshot
isolation.

*How it goes:* the No-Wait grant rule and holder-list
transitions are proved exactly over holder lists (a grant
records the requester once, at the stronger mode, and
preserves everyone else; release removes exactly the
requester; an Exclusive holder is always sole). Exclusion
lemmas and the provenance invariant
("uncommitted-by-U implies U is the sole Exclusive holder")
do the rest, per step. The composition of the per-step
invariant over time is also written as a machine-checked
induction over an abstract single-key trace model
(`pinned_trace_stable`, `other_trace_stable` in
[`crates/jomodb/proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt)):
any finite trace that never releases the pinning
transaction ends with it still pinned and the provenance
committed-or-own, and marks in the trace are necessarily
its own. The correspondence between abstract traces and
real thread interleavings is informal — the contract
vocabulary cannot quantify over other threads' steps — and
is labelled as such. Full statements:
[`design/08-repeatable-read.md`](design/08-repeatable-read.md),
[`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md).

### 4.5 Foundations: codecs, CRC, ordering, log analysis

The pure-function layer is proved against specifications
written in AnTT:

- **Bytes and codecs.** 2/4/8-byte load/store round-trips;
  meta-page, tree-page, and cell encode/decode round-trips
  with checksum seal matching verification; the log-record
  codec round-trips (encode then decode is the identity,
  and anything that decodes is an encoding).
- **CRC-32C.** The implementation equals its specification
  for every input, and the specification gives the
  standard test vector `"123456789" → 0xE3069283`.
- **Key comparison** is a total order whose sign is
  dictionary order — reflexivity, antisymmetry, and
  transitivity included, not just "returns −1, 0, or 1".
- **Log analysis.** Recovery's analysis returns the
  longest valid prefix of the WAL, classifies transactions
  as committed or losers by the stated rule, reports the
  true maximum transaction id, and the next-id seed exceeds
  it (or is absent exactly at the u64 maximum, where
  opening fails rather than reusing ids).
- **Pages.** A page-unit ghost decodes the abstract key
  sequence from the image bytes. The page invariant —
  4096-byte image, legal disjoint cells, keys strictly
  ascending and below the high key — is established by
  initialisation, implied by successful structural
  validation (which runs on every buffer-pool load; a page
  that fails is `Corrupt`, never trusted), and preserved
  by page surgery with exact key-sequence effects, under
  each operation's stated hypotheses (valid position, key
  below the high key, encoding bounds; for `split_at`,
  left keys below the new high key): insert inserts
  exactly that key, erase removes exactly that cell,
  compaction and header stores change nothing, and
  `split_at` partitions the sequence exactly. Leaf binary
  search, on a leaf page satisfying the invariant, is
  proved to return the lower bound of the abstract key
  sequence.

*How it goes:* specifications in
[`crates/jomodb/specs/`](crates/jomodb/specs/), invariants
and lemmas in
[`crates/jomodb/proofs/`](crates/jomodb/proofs/), and
contracts strengthened until the default tactic plus a
modest number of handwritten lemmas close every goal. The
page-surgery contracts are conditional on the page
invariant. Tier B registry assertions tie selected
cells/separators of real pages; untied cells, locate
image-range as a guard ensures, and a tree-layer map
alone are not claimed (section 7).

### 4.6 Abstract-model theorems: scan, tree, recovery, rollback

Some statements are still not phrased as contracts on
the real code (scan completeness and whole-tree
invariant in full, for example). For those, the project
proves the statement over an abstract
model in AnTT ([`crates/jomodb/specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt),
[`design/11-abstract-model.md`](design/11-abstract-model.md)).
The model is deliberately small: a leaf chain with a root
separator level (internal levels below the root, page ids,
latches, buffer pool, and capacity are abstracted away),
single-state scans, and content-level WAL events. Its
theorems carry stated hypotheses where the corresponding
code-side facts are not contracts:

- **Scan completeness and order**: filtering one abstract
  tree state returns exactly the in-range keys, ascending,
  without omission or duplication. This is not a theorem
  about concurrent scans. (On real code, ascending /
  in-range / duplicate-free and shadow correspondence are
  proved; completeness is the model part.)
- **Whole-tree invariant**: in the leaf-chain/root-separator
  model, no duplicate keys anywhere, leaves in ascending
  order, preserved by insert, delete, split, and root
  split (the height-1-to-2 installation).
- **Crash recovery**: the recovery target is the committed
  state of the intact log prefix, key by key, with no
  hypothesis on the durable starting content; the
  agreement of the checkpoint and rebuild paths with that
  target is proved under stated hypotheses (no commit
  record spanning the checkpoint, accurate first
  before-images, and, for the checkpoint path, durable
  content equal to the committed pre-checkpoint state).
- **Redo idempotence**: applying the same change twice
  yields the same content as once (cell placement may
  differ; content may not).
- **Rollback correctness**: assuming before-images chain
  accurately from a base content, rolling back restores
  every before-image — inserted keys are removed, deleted
  keys return, other keys are untouched — and undoing a
  suffix then resuming with the retained write-set prefix
  equals undoing the whole write set. The model proves
  the content equality *if* pending undo is resumed; that
  shutdown actually resumes and completes it in the real
  code is tested, not proved. On real code, the internal
  abort transitions and provenance transitions are proved;
  the content-level statement is the model part.

These theorems are machine-checked, but the bridge from
the abstract model to the running code is an informal
correspondence argument, not a proof. Tier B adds
real-code statements beside them — tied-residency map
theorems over composed assertions and the recovery fold
(base-relative normal, complete rebuild) — in the
conditional forms section 7 states; it does not turn the
model bridge itself into a proof.

## 5. Proof and implementation, side by side

| Area | Where the proof lives | Plain meaning |
|---|---|---|
| Safety, totality | contracts throughout [`crates/jomodb/src/`](crates/jomodb/src/) and [`crates/jomodb-cli/src/`](crates/jomodb-cli/src/), invariants in [`proofs/Invariants.antt`](crates/jomodb/proofs/Invariants.antt) | No overflow, no out-of-bounds, no divide-by-zero, on inputs reachable through proved entry points |
| API validation, phases | `ensures` in [`tx.rt`](crates/jomodb/src/tx.rt), [`db.rt`](crates/jomodb/src/db.rt) | Bad arguments never succeed; internal abort really aborts |
| IO claim, occupancy | [`design/07-io-claims.md`](design/07-io-claims.md), [`proofs/Tier2.antt`](crates/jomodb/proofs/Tier2.antt) | Only listed system calls; WAL coverage (base-relative, union over sessions) and `flush_exact` bound proved |
| Lock grant rule, exclusion | [`proofs/RepeatableRead.antt`](crates/jomodb/proofs/RepeatableRead.antt), [`proofs/Pinned.antt`](crates/jomodb/proofs/Pinned.antt) | Conflicting locks never coexist; No-Wait denial names the holder |
| No dirty reads | [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md), [`proofs/Prov.antt`](crates/jomodb/proofs/Prov.antt) | Observed values classified committed-or-own, byte-exact against provenance; learned provenance retained after entry removal, first-learn boundary in section 7 |
| Pinned stability, traces | [`design/08-repeatable-read.md`](design/08-repeatable-read.md), [`proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt) | Per-step exclusion of other actors' transitions on pinned keys; induction over abstract traces |
| Codecs, CRC, ordering | [`specs/Bytes.antt`](crates/jomodb/specs/Bytes.antt), [`specs/Codec.antt`](crates/jomodb/specs/Codec.antt), [`proofs/ErrCrc.antt`](crates/jomodb/proofs/ErrCrc.antt) | Round-trips hold; CRC matches spec and test vector; comparison is dictionary order |
| Pages, split, search | [`specs/Page.antt`](crates/jomodb/specs/Page.antt), [`proofs/Page.antt`](crates/jomodb/proofs/Page.antt) | Page invariant, exact surgery effects, split partitions, search is lower bound |
| Log analysis | [`specs/Recovery.antt`](crates/jomodb/specs/Recovery.antt), [`proofs/Recovery.antt`](crates/jomodb/proofs/Recovery.antt) | Longest valid prefix, committed/loser classification, true max tx id |
| Scan/tree/recovery/rollback model | [`specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt), [`proofs/Abstract.antt`](crates/jomodb/proofs/Abstract.antt), [`design/11-abstract-model.md`](design/11-abstract-model.md) | Model-level correctness; bridge to code informal |
| Tier B algebra | [`specs/Algebra.antt`](crates/jomodb/specs/Algebra.antt), [`proofs/Algebra.antt`](crates/jomodb/proofs/Algebra.antt), [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md) | Counted assertion algebra plumbed through phase 6 (brand API, session/master/stripe/registry fragments, tied pages, recovery fold); exchange claims conditional on exchange success, exact fallback otherwise |

## 6. Things found while formalising

Formalising a statement is a good way to discover it was
wrong. The notable finds — from refused proof goals,
design review, audit, and counterexample tests — each
fixed in code or in the statement and recorded in the
design documents:

- **Split-then-crash could brick the database**: metadata
  pointing at a new root could
  reach disk before the root page itself, and reopening
  then failed permanently. Short reads are now classified
  as corruption that triggers WAL rebuild, and the new
  root is written back and synced before metadata persists.
- **A checkpoint could be written after a failed undo**,
  cementing a loser's writes. Checkpointing is now gated
  on force-abort fully succeeding, with pending-undo state
  retained for retry.
- **The 1978-byte value guarantee is false** in mixed
  workloads: a large value followed by a maximum-length
  key can make a 1978-byte value unplaceable. The guarantee
  was weakened in the documents with a counterexample
  test, rather than proved as stated.
- **False contract clauses**: an abort that claimed
  success on a committed transaction, a page-guard clause
  stated about the wrong side of a borrow, a `#[total]`
  claim on a function that takes a lock. In each case the
  proof refused, and the code or clause was corrected.
- **Phantoms are real**, as in the Lean version: scans lock
  returned keys only. The isolation claim was stated in
  the ANSI form from the start rather than discovered
  false later.

## 7. What is not proved (the honest boundary)

- **Tier B exchange claims are conditional.** Phases 0-6
  have landed and phase 7 is this final wording/evidence
  pass. Where an exchange succeeds, the lock-table
  transition, tied-cell agreement, abstract map
  (`map_lookup`/`own_lookup` over composed assertions at
  Tx pinning validation), split/root transitions and
  recovery tied application are stated in exchange form.
  Exact conditional fallback: if an exchange cannot be
  made (absent fragment, mirror/agreement disagreement,
  unknown or non-target page, candidate/partition
  failure, bound/level/epoch overflow, publication
  disagreement after a successful runtime swap), the
  runtime operation proceeds with its exact stated
  result, mirrors/fragments are unchanged by the failed
  exchange, a writer/undo bundle is dropped where
  applicable, and no Tier B exchange claim attaches to
  that operation; public-API ensures still hold. Design:
  [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md)
  sections 6.2-6.3.
- **First learn / base map.** Normal recovery is
  base-relative and rebuild is complete over the empty
  map, but the normal-recovery base map is not
  enumerated, WAL-byte segment identity is not claimed,
  and first-learn equality to the base map for an
  untouched, untied key is not claimed (no open scan, no
  segment-key deposits; `auth_keys` publishes empty; a
  load/claim reset clears tied state). Untied deposit
  cells/separators, range disjointness for range-unknown
  pages, locate image-range/level as a guard ensures,
  and a tree-layer abstract map alone are not claimed.
  A poisoned commit carries no durability ensures, its
  values are not claimed observable, and pinning
  observations on a poisoned `Db` are excluded from the
  no-dirty-reads claim.
- **Abstract-model bridges are informal.** Scan
  completeness, whole-tree invariant, Theorem-B recovery,
  redo idempotence, and content-level rollback are proved
  over the model (section 4.6), not over the code. The
  abstract trace induction likewise does not machine-check
  its correspondence to real thread interleavings.
- **I/O bytes and physical durability.** Call shapes,
  coverage, and watermark bounds are proved; what bytes
  reach the file and what a crash leaves behind are not.
  "Commit succeeded, therefore data survives a crash" is
  covered by crash tests (kill -9, torn-page rebuild,
  mutual crash recovery with the C++ implementation), not
  by proof.
- **Second process / brand lifetime.** Files are not
  locked against another process. One brand type serves
  one `Db` instance for the program's life, failed open
  and reopen included; there is no verified reopen/retry
  loop and verified instances are bounded by brand types
  written in source. `DbAlgebra` is non-generic; the
  brand tie is the `open` requires plus owner invariants.
- **Internal deadlock freedom** is claimed only
  conditionally (design/12 section 5): if every real
  blocking acquisition follows the rank order
  (token-enforced for every internal lock class,
  sealing-audited, no boundary mints), every frame
  structural edge admits a decreasing sub-potential,
  condvar predicates progress, and the scheduler
  eventually runs runnable threads, then no set of
  threads is deadlocked on internal locks, condvars,
  or the BufferFull park. The bridge assumptions are
  named in design/12: B-link structural validity
  (runtime-guarded to Corrupt), the pin protocol,
  retained-fragment uniqueness with bounded restore
  retry, I/O completion. **Fairness is excluded**:
  arbitrary waits, abort-retry livelock/starvation,
  BufferFull retry success (the park is bounded-exit
  with no wait-for edge), and RwLock writer
  starvation are not claimed, and a second process on
  the same files remains excluded.
- **Termination and panic-freedom** hold only where
  `#[total]` is claimed.
- **The test helper** (`jomodb-test-helper`) is
  `proved = False`, outside the verified surface, as is
  everything in `tests/`. Byte-compatibility with the C++
  implementation is tested in both directions, not proved.
- **Trust base.** The result trusts the Rattle compiler,
  its standard-library contracts, and AnTT, at the commit
  in section 8, plus the caller's discharge of the
  `Db::open` requires (element part exactly
  `initial_part`, name instantiated as `B::element_name`).
  No axioms are used and no user-defined `Owns` instances
  have been added; if that changes, the build prints
  axioms and this document must be updated.

## 8. How to verify it yourself

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
```

Bazel 9.3.1 is pinned in `.bazelversion` (bazelisk fetches
it). A Rattle tree is required: `MODULE.bazel` points at it
with an absolute `local_path_override` — edit that path if
your tree is elsewhere. The build succeeds only when every
proof goal is discharged, and prints any axioms it relied
on (currently none). Development and verification used the
Rattle source tree at commit
`3237c1496bb7566637d2bacf51c67d8c984d4e56` ("Initial
release"; the compiler has no version number, so the commit
hash is the version identifier). A captured clean-build log
is in
[`docs/verification-build-output.txt`](docs/verification-build-output.txt),
re-captured for phase 7 on master `9f20e4d` plus the
phase-7 wording/evidence files only (clean verified
build, axiom/unconfined greps, run-all with C++
compatibility, and a negative control removing the
`flush_exact` short-sync check, rejected).

Behavioural tests, including crash suites and (unless
skipped or the C++ tree is unavailable) C++
cross-compatibility suites:

```sh
./tests/run-all.sh
```

The plain `./build.sh` build compiles the same sources with
`rattle build --unproved` — same program, no proof checking,
no guarantee.

Preserved branches mark the proof milestones:
`no-verification` (before any verification),
`pre-section5-proof` (before the section-5-scope proof
programme), and `pre-tier-b` (before the brand redesign).

## 9. Mini-glossary

| Term | Meaning |
|---|---|
| Contract | A `requires`/`ensures` pair: what a caller must establish, what a function guarantees |
| Proof obligation / goal | A fact the build requires to be proved, e.g. "this index is in bounds" |
| Ghost | Proof-only state or fields; no run-time existence or cost |
| Invariant | A fact maintained at every step, e.g. on a type or across a loop |
| Axiom | A fact assumed without proof; this project uses none |
| IO claim | A ghost predicate over the system-call log: only listed call shapes may occur |
| Occupancy | Which byte ranges proved writes/syncs cover, in session-history terms |
| Provenance | Per-key record of whether the current value is committed or some transaction's uncommitted write |
| Pinning access | An operation that locks a key and observes or sets its value |
| Phantom | A new key appearing in a repeated range scan; allowed by ANSI REPEATABLE READ |
| WAL rule | Before a dirty page is written back, the WAL is synced up to that page's LSN (proved in watermark and literal agree-fragment form, section 4.3) |
| Session / base / shadow | A file session is one open file's history; `base` is the WAL end at open; a shadow is a contract-visible copy of a watermark kept on a handle |
| Brand (Tier B) | A type-level identity tying ghost state to one database instance, so contracts can name shared state |
| Abstract model | A mathematical model of the algorithm, proved in AnTT, with an informal bridge to the code |
