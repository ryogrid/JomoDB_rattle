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

**Status note.** This file describes the state of `master`
including Tier B phases 1-3 (2026-12-21).
Proof work is ongoing: the "Tier B" brand redesign
(section 7) has a proved standalone algebra with the
phase-0 delta and its transition helpers, and its
plumbing into the running system has landed through
phase 3 (brand plumbing, session fragments, and
AuthMaster begin/end with the TxView bundle skeleton);
phases 4-7 have not landed. This file is updated as that work lands,
so some statements below will strengthen over time. Two
terms used early: a *pinning access* is an operation that
locks a key and observes or sets its value (section 4.4),
and *Tier A / Tier B* distinguish the forms of the claims
proved on the running system today (Tier A) from the
literal brand-based forms still being built (Tier B).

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
permits; the literal interleaving-level statement is
section 7 territory); the on-disk codecs, CRC, key
ordering, log analysis, page invariants, and split
arithmetic are proved correct; and rollback, scan
completeness, whole-tree invariants, and crash recovery to
the committed state are proved over an abstract model whose
connection to the real code is, for now, informal. That last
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
whole maps each key to its value" — cannot yet be stated
as contracts on the real code. Where that happens, this
project proves the strongest statement that *can* be
stated, proves the corresponding statement over an abstract
model in AnTT, and documents the gap. Closing that gap is
the Tier B work in section 7.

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
pre-existing prefix is excluded. And because plain mutexes
hide session identity above the disk layer, coverage there
is a per-byte *union* over WAL-opened sessions — each byte
was landed by some session, not necessarily one identified
session — which is weaker than a literal "this session
synced these bytes" statement.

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
name since Tier B phase 2, the begin/end slot statements
are literal AuthMaster statements since phase 3, and no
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
   Within the stated scope — one `Db` in one process,
   through the public API, transaction ids not wrapped —
   this excludes observing another's uncommitted change,
   including from a dropped or still-undoing writer, whose
   locks are retained until undo completes. The one scoped
   exception is relearn after lock-entry removal or
   reopen (section 7).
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

Together these are the load-bearing parts of REPEATABLE
READ for point keys, in per-step and handle-shadow form.
They are not yet a literal interleaving-level theorem over
real thread execution (section 7). **Phantoms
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
invariant. Validation runs at load time, but the
guard/buffer-pool contract does not yet carry the invariant
through to surgery call sites on latch-held pages;
discharging it there — the whole-tree invariant over real
pages — is Tier B work (section 7).

### 4.6 Abstract-model theorems: scan, tree, recovery, rollback

Some statements cannot yet be phrased as contracts on the
real code, because the state they mention sits behind
locks whose contract model is trivial (section 2). For
those, the project proves the statement over an abstract
model in AnTT ([`crates/jomodb/specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt),
[`design/11-abstract-model.md`](design/11-abstract-model.md)).
The model is deliberately small: a leaf chain with a root
separator level (internal levels below the root, page ids,
latches, buffer pool, and capacity are abstracted away),
single-state scans, and content-level WAL events. Its
theorems carry stated hypotheses where the corresponding
code-side facts are not yet contracts:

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
correspondence argument, not a proof. They should be read
as "the algorithm, as modelled, is correct; the code is
argued and tested to implement the model", which is weaker
than the contract results above and stronger than testing
alone. Connecting the model to the code is precisely what
Tier B is for.

## 5. Proof and implementation, side by side

| Area | Where the proof lives | Plain meaning |
|---|---|---|
| Safety, totality | contracts throughout [`crates/jomodb/src/`](crates/jomodb/src/) and [`crates/jomodb-cli/src/`](crates/jomodb-cli/src/), invariants in [`proofs/Invariants.antt`](crates/jomodb/proofs/Invariants.antt) | No overflow, no out-of-bounds, no divide-by-zero, on inputs reachable through proved entry points |
| API validation, phases | `ensures` in [`tx.rt`](crates/jomodb/src/tx.rt), [`db.rt`](crates/jomodb/src/db.rt) | Bad arguments never succeed; internal abort really aborts |
| IO claim, occupancy | [`design/07-io-claims.md`](design/07-io-claims.md), [`proofs/Tier2.antt`](crates/jomodb/proofs/Tier2.antt) | Only listed system calls; WAL coverage (base-relative, union over sessions) and `flush_exact` bound proved |
| Lock grant rule, exclusion | [`proofs/RepeatableRead.antt`](crates/jomodb/proofs/RepeatableRead.antt), [`proofs/Pinned.antt`](crates/jomodb/proofs/Pinned.antt) | Conflicting locks never coexist; No-Wait denial names the holder |
| No dirty reads | [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md), [`proofs/Prov.antt`](crates/jomodb/proofs/Prov.antt) | Observed values classified committed-or-own, byte-exact against provenance while the entry is alive (relearn scoped out) |
| Pinned stability, traces | [`design/08-repeatable-read.md`](design/08-repeatable-read.md), [`proofs/Trace.antt`](crates/jomodb/proofs/Trace.antt) | Per-step exclusion of other actors' transitions on pinned keys; induction over abstract traces |
| Codecs, CRC, ordering | [`specs/Bytes.antt`](crates/jomodb/specs/Bytes.antt), [`specs/Codec.antt`](crates/jomodb/specs/Codec.antt), [`proofs/ErrCrc.antt`](crates/jomodb/proofs/ErrCrc.antt) | Round-trips hold; CRC matches spec and test vector; comparison is dictionary order |
| Pages, split, search | [`specs/Page.antt`](crates/jomodb/specs/Page.antt), [`proofs/Page.antt`](crates/jomodb/proofs/Page.antt) | Page invariant, exact surgery effects, split partitions, search is lower bound |
| Log analysis | [`specs/Recovery.antt`](crates/jomodb/specs/Recovery.antt), [`proofs/Recovery.antt`](crates/jomodb/proofs/Recovery.antt) | Longest valid prefix, committed/loser classification, true max tx id |
| Scan/tree/recovery/rollback model | [`specs/Abstract.antt`](crates/jomodb/specs/Abstract.antt), [`proofs/Abstract.antt`](crates/jomodb/proofs/Abstract.antt), [`design/11-abstract-model.md`](design/11-abstract-model.md) | Model-level correctness; bridge to code informal |
| Tier B algebra | [`specs/Algebra.antt`](crates/jomodb/specs/Algebra.antt), [`proofs/Algebra.antt`](crates/jomodb/proofs/Algebra.antt), [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md) | Counted assertion algebra with phase-0 specs delta proved standalone; plumbing landed through phase 3 (brand plumbing, session fragments, AuthMaster begin/end + TxView bundle), phases 4-7 not yet landed |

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

- **Tier B phases 4-7 are not landed.** On this master,
  Tier B consists of the standalone counted assertion
  algebra with the phase-0 specs delta proved, plus
  plumbing phases 1-3 in the running system: a public
  branded API (`Db<B>`/`Tx<B>`), base/reservoir,
  sealing, parked fragments (interim `known_pages`
  empty), session fragments, and AuthMaster begin/end
  with the `TxView` bundle skeleton (empty pinned list;
  write-history append mirror extending the Tier A
  write-set map by a suffix retained across undo pops).
  The literal-identity
  statements proved for the running system are exactly
  the commit and write-back agree-fragment statements
  in section 4.3 and the phase-3 begin/end slot
  statements. The remaining plumbing — pin fragments
  and a pinned mirror in `TxView`, the lock-table
  transition in
  exchange form and whole-tree abstract map connected
  to real code — has not landed at that point (phases
  4-6 below land pin/registry plumbing, tied residency
  and the recovery fold), and no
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
  further Tier B claim is made for the running system.
  Design:
  [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md).
  Note that the status passages in
  [`design/08-repeatable-read.md`](design/08-repeatable-read.md)
  and [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)
  predate some Tier A work; where they appear to conflict
  with this file, [`docs/VERIFICATION.md`](docs/VERIFICATION.md)
  and `design/10` section 6.1 supersede them.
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
- **Stale-image relearning.** After a lock entry is
  removed or the database reopened, the first observation
  of a key is learned as committed provenance; a stale but
  checksum-valid image at exactly that point is defined as
  current content and scoped out of the exact-provenance
  claim.
- **Deadlock freedom and fairness** are not stated, let
  alone proved. No-Wait means conflicting transactions
  abort and may starve under contention; latch ordering is
  a design property, tested under stress.
- **Termination and panic-freedom** hold only where
  `#[total]` is claimed.
- **The test helper** (`jomodb-test-helper`) is
  `proved = False`, outside the verified surface, as is
  everything in `tests/`. Byte-compatibility with the C++
  implementation is tested in both directions, not proved.
- **Trust base.** The result trusts the Rattle compiler,
  its standard-library contracts, and AnTT, at the commit
  in section 8. No axioms are used and no user-defined
  `Owns` instances have been added; if that changes, the
  build prints axioms and this document must be updated.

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
[`docs/verification-build-output.txt`](docs/verification-build-output.txt);
it was captured at commit `7f5b07b`, before the Tier B
algebra gate, so it evidences the Tier A verified build —
including a negative control that removes the
`flush_exact` short-sync check and is rejected — rather
than a captured build of the current master.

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
| WAL rule | Before a dirty page is written back, the WAL is synced up to that page's LSN (proved here in Tier A watermark form, section 4.3) |
| Session / base / shadow | A file session is one open file's history; `base` is the WAL end at open; a shadow is a contract-visible copy of a watermark kept on a handle |
| Brand (Tier B) | A type-level identity tying ghost state to one database instance, so contracts can name shared state |
| Abstract model | A mathematical model of the algorithm, proved in AnTT, with an informal bridge to the code |
