# JomoDB_rattle

A port of [JomoDB](https://github.com/ryogrid/JomoDB) — a simple
embedded on-disk key-value store — from C++23 to the
[rattle](https://github.com/ryogrid/rattle) programming language.

JomoDB stores key/value pairs in a single namespace on top of a
concurrent B-link tree whose nodes are 4 KiB pages, managed by a
Clock-eviction buffer pool. All access happens inside transactions
(SS2PL No-Wait: Strong Strict Two-Phase Locking with No-Wait
conflict resolution), and a write-ahead log provides crash
recovery. The database consists of exactly two files: the database
file and its append-only WAL file (`<dbfile>.wal`, never truncated).

## Status

The port is complete and the full test suite passes (see
Tests below). In [`TODO.md`](TODO.md) every item is done
except the literal Tier B / brand claims listed there
(dynamic counted pin-fragment algebra, lock-table
transition in exchange form, whole-tree abstract map,
literal same-session WAL identity; the recovery fold
on real code landed in phase 6, below); the Tier A
forms of those claims are proved, with the boundaries
below.

- **Plain rattle with contracts; verification complete for
  the library and the CLI, including the Tier 1 IO claim and
  Tier 2 occupancy ensures.**
  The code is written in plain (non-dialect) rattle with
  `requires`/`ensures` contracts on the public API and internal
  components, and every contract is discharged: the verified
  Bazel build below succeeds with no open goals and no axioms,
  and no function in the library or the CLI is
  `#[unconfined]` — every system call either makes is proved
  to have one of the shapes in the IO claim
  (`design/07-io-claims.md`), terminal I/O included, and the
  Tier 2 occupancy ensures of section 6 there are proved:
  WAL/page write cover, same-session sync-after-cover at the
  disk layer, the log manager's union-cover watermark
  invariant, commit `durable_end` cover with
  `synced_shadow >= durable_end` via the phase-4
  `flush_exact` bound, write-back flushing the exact page
  LSN before the page write, exact in-entry provenance
  with validate compare/learn, and Tx pinned-shadow
  temporal ensures with scan ascending/in-range order —
  with the precise boundaries `docs/VERIFICATION.md`
  states (no literal same-session identity above the disk
  layer, no WAL byte contents, no whole-tree abstract map
  alone, and the recovery fold only in the phase-6
  base-relative / rebuild-complete form below). The one
  deliberate REPL behaviour change: the prompt is printed by
  default and suppressed with `--no-prompt` (`is_terminal` has
  no claimed form), where the original printed it only on a
  terminal. The `no-verification` branch
  preserves the pre-verification state. `build.sh` remains an
  `--unproved` build (same sources, no proof checking).
  Contracts insert no runtime checks, so the implementation
  performs every check the contracts name (explicit bounds-checking
  discipline, `design/01-architecture.md` section 8); the proofs
  are what guarantee those checks suffice — in particular that
  plain rattle's unchecked arithmetic and indexing never wrap
  or go out of bounds on any path the contracts cover.
- **Behavioural parity** with the C++ implementation: same API
  semantics, error taxonomy, isolation level (SS2PL No-Wait,
  phantoms possible), durability, recovery, and REPL — with
  one deliberate exception forced by the IO claim: `Drop`
  performs no I/O (see Library API notes). Explicit
  `rollback`/`shutdown` are the claimed paths.
- **On-disk byte compatibility** with the C++ build (decision D1):
  page, meta, and WAL layouts are identical, and databases are
  interchangeable between implementations — demonstrated by the
  cross-implementation suite in `tests/compat.sh` (create / read /
  write / recover / rebuild in both directions).
- No FFI; rattle standard library only. The original's `bench/`
  is explicitly not ported.

## Building

Requires a rattle tree (compiler + standard library crates).
This port was developed and tested against the rattle source tree
at commit `3237c1496bb7566637d2bacf51c67d8c984d4e56`
("Initial release", https://github.com/anthropics/rattle);
the compiler has no version number or `--version` flag, so the
commit hash is the version identifier. `build.sh` resolves the
tree from the environment:

```sh
./build.sh
```

| Variable         | Meaning            | Default                          |
| ---------------- | ------------------ | -------------------------------- |
| `RATTLE_HOME`    | rattle tree root   | `/home/ryo/work/rattle/rattle`   |
| `RATTLE`         | compiler path      | `$RATTLE_HOME/build/rattle`      |
| `RATTLE_LIBRARY` | std crates dir     | `$RATTLE_HOME/library`           |

This builds the two binary crates, each linking the `jomodb`
library crate in, with `rattle build --unproved -O3`:

- `target/jomodb-cli` — the REPL
- `target/jomodb-test-helper` — test driver

### Verified build (Bazel)

The Bazel build discharges the contracts: `bazel build` succeeds
only when every goal is proved. It needs Bazel 9.3.1 (see
`.bazelversion`; use bazelisk) and a rattle tree. `MODULE.bazel`
points at the tree with an **absolute** `local_path_override`
(`/home/ryo/work/rattle/rattle`); edit that path if your tree is
elsewhere.

```sh
bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli
bazelisk run //crates/jomodb:jomodb.dev -- --only page-   # open goals
```

(`bazel` works too if Bazel 9.3.1 is installed directly;
bazelisk fetches the version pinned in `.bazelversion`.)

`crates/jomodb` (library) and `crates/jomodb-cli` (REPL) are
the verification targets, with `specs/` and `proofs/` (AnTT)
beside each crate; both build with every goal discharged and
no axioms. `crates/jomodb-test-helper` is deliberately
`proved = False`: it is a test driver, not part of the verified
surface.

What the IO claim proves, and what it does not: every system
call the library or the CLI makes is one of the listed shapes
— opens of `<dbfile>`, `<dbfile>.wal`, `<dbfile>.rebuild` with
the stated flags, rename only `.rebuild` over the database
file, removal only of `.rebuild`, positioned reads/writes,
fsync, ftruncate, fstat, close, clock reads in the abort
backoff, and the CLI's terminal shapes (session start,
sequential read on fd 0, write on fd 1, raw write on fd 2 for
stderr) — on descriptors obtained from those opens or the
standard streams. One claim covers the whole program, so the
terminal shapes are admitted in the claim the library threads
even though the library itself makes none of those calls.
Tier 2 occupancy ensures (`design/07-io-claims.md` section 6)
add session-history facts: disk-layer write cover and
same-session sync-after-cover, the log manager's union-cover
watermark invariant, commit `durable_end` cover, and
write-back page cover. Phase 4 stage (a) adds the
`flush_exact` watermark bound: a successful flush implies
`synced >= target` (a short sync errors and poisons), a
successful writing commit leaves `synced_shadow >=
durable_end`, and write-back flushes the exact page LSN
before the page write. They do not prove byte contents or
the literal durability statement (a sync postdating the
commit record's write in the same session above the disk
layer) — section 6 and `design/10` section 6.1 state that
boundary precisely. That a write
reached the disk, that `sync_all` made it durable, or that
another process is not touching the files still rests on the
design (`design/03-concurrency-and-recovery.md`) and the
crash tests.

**What is proved, in one paragraph.** Every contract in the
library and CLI is discharged with no axioms and no
`#[unconfined]`: safety of the unchecked arithmetic/indexing,
the Tier 1 IO call-shape claim and Tier 2 occupancy ensures
above, the pure-function layer (byte load/store and page/log
codec round-trips, CRC-32C equal to its specification with
the `"123456789"` test vector, `compare_bytes` a total
order, log analysis giving the longest valid prefix with
committed/loser classification and the true maximum tx id),
the No-Wait lock grant rule and holder transitions exactly
over holder lists, transaction lock bookkeeping, no dirty
reads in exact-provenance (Tier A) form — every pinning
access (`get`, `put`/`delete_` before-image and
read-your-writes, each key `scan_range` returns) observes a
value classified committed-or-own with the exact provenance
value stored in the lock entry and runtime-compared by
`validate` while the entry is alive (relearn after entry
removal/reopen is scoped out) — pinned-key stability while
a transaction holds Shared or Exclusive on a key, and the
Tx pinned-shadow temporal ensures: successive operations on
one handle compose through its pinned view, with scan
returning ascending, in-range, duplicate-free entries
matching the shadow; phantoms remain possible for keys a
scan does not return. Composition over interleavings is
also proved as an induction over an abstract single-key
trace model, and scan completeness/order, the whole-tree
invariant, Theorem B recovery, redo idempotence and
rollback correctness are proved over an abstract model
(`design/11-abstract-model.md`); in both cases the
model-to-program correspondence is informal, not
machine-checked. The Tier B phase-0 specs delta
(`design/10` section 4: pin mode/obs, AuthKey mode class,
tied leaf/internal/orphan assertions, AuthMaster, agree
fragments, absence rule, `initial_part`) is proved
standalone in `specs/Algebra.antt` + `proofs/Algebra.antt`
with its transition helpers and scratch mutation checks.
Tier B phases 1-3 (`design/10` section 9) have landed:
phase 1 is the public brand API (`Db<B>`/`Tx<B>`, one
caller element per instance), the sealed `pub(crate)`
internal surface, and the stage-B base exchange with the
fragment reservoir (owner fragments parked, reclaimed by
join on a failed open attempt, combined adjustment
between attempts); phase 2 is the session fragments
(AuthSession/AuthDbSession exchanges in the disk
wrappers, per-call scratch agree fragments, the handle
agree fragment split at `begin`); phase 3 is the
AuthMaster begin/end exchange under the lifecycle mutex
(master as the transaction-id source, agree issuance in
the begin exchange, `AtomicU64` counter removed), the
`TxView` bundle fragment in `TxState` with its bundle
state machine, write-history append mirror and empty
pinned list, and finishing-path end exchanges removing
the transaction from the master active set when the
master fragment is present. The `TxView` pinned list
stays empty until phase-4 pin fragments exist, so the
Tier A pinned map is not mirrored in the assertion; the
write-history invariant extends the Tier A write-set map
by a suffix retained across undo pops, with exact append
ensures at each write push. The literal-identity
statements now proved are exactly these: a
successful writing commit leaves the transaction
handle's agree fragment with `synced >= durable_end`
(the Commit record's end) and the agree fragment's name
equal to the brand element name; and a successful page
write-back first leaves its per-call scratch agree
fragment with `synced >= page_lsn` (scratch fragment
name equal to the brand element name) before the page
joins the historical written-pages set and an
`AgreeDbWritten(page)` fragment is issued; and the
phase-3 begin/end slot statements (a begun id was not in
the master active set and is added with the next id
advanced; a finishing end exchange removes the id from
the active set when the master is present). The
written-pages set records meeting `write_page` calls
since wiring, carried across open attempts; pre-wiring
plain initialization writes are not in it. The interim
invariant holds: `known_pages` is empty, there are no
page assertions and no AuthKey deposits yet. Not proved
for the running system (Tier B / literal brand,
`design/10` phases 4-7): pin fragments and a pinned
mirror in `TxView`, the
dynamic counted pin-fragment algebra plumbed into the
code beyond phase 3, the lock-table transition in
exchange form, and the whole-tree abstract map and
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
cycle does not survive it. Byte contents and
physical durability are also not proved. The full
inventory and boundaries are in
[`docs/VERIFICATION.md`](docs/VERIFICATION.md).
Remaining stronger functional claims are marked
`TODO(proof)` in the sources.

## REPL

```sh
./target/jomodb-cli [--no-prompt] <dbfile>
```

Opens (creating if needed) the database and starts an interactive
session. The `jomodb> ` prompt is printed before each read;
`--no-prompt` suppresses it for scripted use (the original
printed it only when stdin was a terminal, which has no
claimed form — `design/07-io-claims.md` Phase 3). A database
path that cannot satisfy the open precondition (NUL byte, or
too long with the `.rebuild` suffix) is refused up front with
`[InvalidArgument] invalid argument` and exit status 1. Commands: `begin`, `put <key> <value...>`, `get <key>`,
`del <key>`, `scan [start [end]]`, `commit`, `rollback`, `help`,
`quit`/`exit`. There is no implicit transaction; data commands
require an explicit `begin`.

```
$ ./target/jomodb-cli demo.db
JomoDB REPL — opened demo.db (created)
jomodb> begin
ok
jomodb> put apple red
ok
jomodb> put banana yellow
ok
jomodb> get apple
red
jomodb> scan
apple = red
banana = yellow
(2 entries)
jomodb> commit
ok
jomodb> quit
bye
```

## Library API

Crate `jomodb` mirrors the C++ header one-for-one
(`design/04-api-and-repl.md`):

```rust
#![targets("x86_64-linux")]

use std::algebra::Element;
use std::marker::Brand;
use jomodb::{is_db_path, Db, DbAlgebra, DbBrand, Error,
             Options};

// Confined, claimed entry point (design/07-io-claims.md): the
// claim ghost is named through this crate's specs, which
// re-export the library's AllExpected/Kept as the CLI's do.
fn main() -> u8
    always io { specs.Kept specs.AllExpected io.log }
{
    if !is_db_path("demo.db") {
        return 1;
    }
    // One brand per Db instance: the caller element is
    // created here, its ghost part instantiated to
    // initial_part in this crate's proofs/Invariants, and
    // Brand is instantiated from this element in the
    // with_elem-style wrapper (see the CLI). A second
    // instance, a reopen, or a retry after a failed open
    // each need a fresh brand in verified code.
    let elem = Element::<DbAlgebra>::new();
    let db = run::<Brand>(elem);

    let mut tx = db.begin().unwrap();
    tx.put("apple", b"red").unwrap();
    tx.put("banana", b"yellow").unwrap();
    tx.commit().unwrap();

    let mut tx = db.begin().unwrap();
    match tx.get("apple") {
        Ok(value) => assert_eq!(value, b"red"),
        Err(e) if e.error == Error::NotFound => { /* missing */ }
        Err(e) => panic!("get failed: {}", e.error.name()),
    }
    // Entries are ascending by key.
    assert_eq!(tx.scan_range("", "").unwrap().len(), 2);
    tx.rollback().unwrap();

    db.shutdown().unwrap();
    0
}
```

Notes:

- Keys are `&str` (non-empty, ≤ 1024 bytes); values are byte
  strings (≤ 1978 bytes always pass the per-operation limit —
  but see the mixed-workload caveat in design/02 section 6: once
  a larger value has been admitted, a ≤ 1978-byte put can still
  fail split placement; more is allowed when the target leaf
  permits). `scan_range(start, end)` is half-open `[start, end)`;
  an empty bound is unbounded on that side.
- All fallible calls return `Result<T, ErrorState>`; `Error`
  enumerates `NotFound`, `TxAborted`, `TxNotActive`, `DbClosed`,
  `InvalidArgument`, `KeyTooLarge`, `ValueTooLarge`, `BufferFull`,
  `Io`, `Corrupt`. Only success, `NotFound`, and validation errors
  leave the transaction alive.
- `Db` is a cheap-to-clone, thread-safe handle; `Tx` is move-only,
  `Send` but not `Sync`. Distinct transactions are the unit of
  parallelism; a lock conflict aborts the requester immediately
  (No-Wait).
- **Drop performs no I/O** (the IO claim leaves it no
  precondition to discharge; `design/07-io-claims.md` section
  4). Dropping a read-only `Tx` releases its locks; dropping a
  writing `Tx` leaves its undo pending — write set and key
  locks retained, so its uncommitted writes stay unobservable
  (a reader aborts on the lock conflict) — for `shutdown()`'s
  force-abort, or for recovery if the `Db` is dropped first.
  Call `rollback()` for immediate undo. Dropping the last `Db`
  handle without `shutdown()` is crash-equivalent: files
  close, dirty pages and unflushed WAL buffer bytes are lost,
  no Checkpoint is written, and the next open recovers from
  the WAL. Committed transactions are unaffected (commit
  flushed the WAL).
- `shutdown()` is the only termination operation: it aborts active
  transactions, writes back dirty pages, appends a Checkpoint
  record, and closes the files. It is idempotent on success and
  retryable on failure.
- In proved code the I/O-performing entry points carry claim
  preconditions: `Db::<B>::open(path, options, elem)`
  requires the Tier 1 claim ghost, `always io`, an
  `IsDbPath` precondition on the path (no NUL byte, room
  for the `.rebuild` suffix under the path-length limit;
  `jomodb::is_db_path` checks a runtime path and its
  contract discharges the precondition), and the brand
  requires: `elem.part` is exactly
  `specs.encode_part specs.initial_part` and `elem.name`
  is `B`'s ghost `element_name`. `Tx` operations and
  `Db::shutdown` likewise carry `requires claim` (and
  `always io` where the abort backoff clock can run).
  Unproved callers (`build.sh`, the test helper) are
  unaffected at runtime.
- `Db::open` takes `Options { frame_count }` for the
  buffer-pool size (default 1024 frames = 4 MiB); the old
  `open`/`open_with_options` pair is replaced by the one
  branded `open(path, options, elem)`.
- The public surface is sealed (`design/10` section
  7.3): only `Db<B>`, `Tx<B>`, `DbBrand`, `DbAlgebra`,
  `Options`, `Entry`, `Error`, `ErrorState`, `OsError`,
  `Result`, `is_db_path`, and the version/limit constants
  are exported; internal modules are `pub(crate)` and
  there is no public inject method. `DbAlgebra` is
  non-generic (the element type is
  `Element<DbAlgebra>`): a generic `DbAlgebra<B>` cannot
  yet be proved with the current toolchain, so the brand
  tie is the `open` requires above plus the owner
  invariants.

## Tests

```sh
./tests/run-all.sh
```

Runs, in order: the sealing audit
(`tests/sealing-audit.sh`), the unit suite (298 checks:
page surgery, CRC
vectors, buffer pool, tree model tests, lock/log/tx/db,
recovery), the REPL transcript suite, the crash harness
(`kill -9` loop plus torn-page rebuild and gate cases), a
concurrency stress run, and the cross-implementation compatibility
suite against the C++ build (skipped with `SKIP_COMPAT=1` or when
the C++ tree is unavailable). `CRASH_ITERATIONS`, `STRESS_THREADS`,
and `STRESS_OPS` tune the harness. A full run takes roughly half
a minute.

## Design documents

- [`design/00-overview.md`](design/00-overview.md) — goals, scope,
  porting strategy
- [`design/01-architecture.md`](design/01-architecture.md) — crate
  layout, threading/latching, ownership mapping, contract policy
- [`design/02-storage-format.md`](design/02-storage-format.md) —
  page/meta/WAL byte layouts
- [`design/03-concurrency-and-recovery.md`](design/03-concurrency-and-recovery.md)
  — SS2PL, buffer pool, WAL, recovery, rebuild, shutdown
- [`design/04-api-and-repl.md`](design/04-api-and-repl.md) — public
  API and REPL specification
- [`design/05-build-and-test.md`](design/05-build-and-test.md) —
  build script and test strategy
- [`design/06-open-decisions.md`](design/06-open-decisions.md) —
  decisions D1–D9 and their outcomes
- [`design/07-io-claims.md`](design/07-io-claims.md) — the IO
  claim: Tier 1 call shapes and Tier 2 occupancy ensures
  (both proved for the library and the CLI; section 6 states
  the durability boundary)
- [`design/08-repeatable-read.md`](design/08-repeatable-read.md)
  — the repeatable-read claim stated precisely (pinned
  keys, phantoms explicit), the proved compositional core
  including pinned-key stability (section 2.1) and the
  abstract trace induction (section 2.2); the Tier A
  pinned-shadow temporal ensures are in `design/10`
  stage (c), the literal interleaving-level statement
  remains Tier B
- [`design/09-no-dirty-reads.md`](design/09-no-dirty-reads.md)
  — no dirty reads via a per-key provenance ghost: the
  provenance-class claim proved for every pinning access
  (scan-returned keys included); the exact in-entry
  provenance with validate compare/learn is `design/10`
  stage (b), relearn after entry removal/reopen scoped out
- [`design/10-brand-token-redesign.md`](design/10-brand-token-redesign.md)
  — brand/token redesign connecting the abstract map to
  the code: Tier A stages (a)–(c) landed (exact flush
  bound, exact provenance, pinned-shadow temporal
  ensures); Tier B phase-0 specs delta proved standalone,
  public brand API, plumbing and literal same-session
  identity not landed (section 6.1 vs 6.2)
- [`design/11-abstract-model.md`](design/11-abstract-model.md)
  — abstract-model theorems (scan, whole-tree invariant,
  Theorem B recovery, redo idempotence, rollback
  correctness); model-to-code bridge informal
- [`docs/VERIFICATION.md`](docs/VERIFICATION.md) — what the
  formal verification proves, and what it does not
- [`docs/verification-build-output.txt`](docs/verification-build-output.txt)
  — captured verified-build output (clean build, proof artifacts,
  negative control), machine names redacted

The original design documents (`jomodb-design/` in the JomoDB
repository) remain normative for behaviour.

## Known limitations

Inherited from the original design, plus port-specific notes:

- Single namespace; no SQL, secondary indexes, replication,
  networking, or periodic checkpoints. The WAL is append-only and
  never truncated, so it grows without bound.
- No page merge on delete and no freed-page reuse; the database
  file grows monotonically.
- Isolation is REPEATABLE READ level: scans lock only returned
  keys, so phantoms are possible; there is no snapshot
  (`design/08-repeatable-read.md` states the claim exactly;
  pinned-key stability, exact-provenance no-dirty-reads and
  the pinned-shadow temporal ensures are proved in Tier A
  form, the literal interleaving-level statement is not —
  see "Verified build").
- One `Db` per process; files are not locked against other
  processes.
- Contracts are proved (verified build above) but insert no
  runtime checks; plain rattle arithmetic/indexing is unchecked,
  so safety rests on the proofs plus the explicit bounds-checking
  discipline. The library's and CLI's I/O is confined under
  the Tier 1 call-shape claim with Tier 2 occupancy ensures
  (see "Verified build"); ordering, byte contents and the
  literal durability statement are not proved
  (`design/07-io-claims.md` section 6 boundary), and the
  stronger functional properties marked `TODO(proof)`
  (whole-tree abstract map alone, locate image range)
  are not proved; the recovery fold is proved in the
  phase-6 form stated above.
- Paths are `&str`; a non-UTF-8 filesystem path cannot be named
  through the API.
- x86_64 Linux only (`#![targets("x86_64-linux")]`).

## License

MIT, same as the original JomoDB. See [`LICENSE`](LICENSE).
