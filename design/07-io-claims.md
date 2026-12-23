# 07 — IO claim threading design

Status: Phases 1–4 implemented. The library and the CLI are
proved under the Tier 1 claim with zero `#[unconfined]` in
either (`bazelisk build //crates/jomodb
//crates/jomodb-cli:jomodb_cli` exit 0, no axioms; run-all
green): every system call either makes is checked to have one
of the shapes in section 3, extended with the CLI's terminal
shapes (Phase 3, section 10). Tier 2 occupancy ensures
(Phase 4, section 6) are proved in the strongest form the
contract surface supports; the section 6 boundary states
exactly which parts of the literal durability statements
remain unproved and why. Drop took option (b) of section
4 (the experiment confirmed a `Drop` impl cannot discharge
`requires claim` over the generic File ghost), and sleep is
`thread::park_timeout` (section 7). This
document designs the move to a rattle IO claim, so the proved
build also states — and checks — the shape of every system call
JomoDB makes, and, in a second tier, occupancy facts about the
WAL and data files.

The riskiest piece was prototyped before writing this (see §9):
a permissive claim over `Mutex<Option<File>>` shared by spawned
threads, with `write_at`/`sync_all`/`read_at`, rename and directory
sync, builds proved with no axioms and no `#[unconfined]`.

## 1. How rattle claims work (summary)

There is no runtime claim token. A claim is a predicate on the whole
system-call log, written in `specs/` (AnTT): `Claim : Log → Type 0`,
where the log is sessions of exchanges (request + result). It is
carried as a ghost parameter of the `File` type (`Owns` impl):
each open file owns its slice of the log (its *session*), so threads
use theirs independently. `ghost_for Claim` turns the predicate into
the ghost; `IsClaim ghost = Means ghost Claim` states a function's
ghost is that claim.

- `main` (or an entry function) states `always io { Kept Claim io.log }`:
  the claim holds initially and every system call preserves it.
  `Kept` includes `AreFiles`: no session is misused (use after
  close, wrong descriptor, unlisted call kinds).
- Only a function with `io` clauses may open a `File` under a claim.
  `File::open/create`, `OpenOptions::open` are `#[unconfined]` in
  std but carry `io` contracts (`MayOpen` requires, `Opens`
  ensures), so confined claimed code can call them. Path calls that
  keep a claim are associated functions: `File::rename`,
  `File::remove`, `File::metadata_of`, `File::create_dir`. Each is
  its own one-call session and appears in the caller's `io.old/new`.
- Descriptor IO on an open file goes through
  `std::fs::logged::Logged` (`read_at`, `write_at`, `sync_all`,
  `set_len`, `metadata`, …), all `&mut self`, offsets `usize`.
  Each has a `MayDo` precondition: appending this call to any log
  consistent with the session history preserves the claim. Helpers
  handed an open file need no `io` clauses; they thread
  `requires claim { IsClaim File-ghosts.allows }` and may state
  facts over `file.old.session` / `file.new.session`.
- Closing is unconditioned: drop closes, so the claim must allow
  closing any open file at any time. It can observe closes, never
  forbid or order them.
- The ghost is instantiated per entry function in
  `proofs/Invariants.antt`:
  `run = record { File-ghosts = record { allows = ghost_for Claim } }`.
  Default (no entry, unconfined) is `no_claim`: allows everything,
  proves nothing.

What has no claim-compatible form and must stay out of claimed code:
`println!`/`eprintln!`, `process::exit`/`id`, `thread::sleep`,
`Read`/`Write`/`Seek` impls for `File`, `FileExt::read_exact_at` /
`write_all_at`, inherent `File::sync_all/set_len/metadata` (`&self`
forms), free `fs::*` functions, `File::create_new`, flock,
`Instant::try_now`. Claim-compatible replacements exist for most:
`StdoutSession`/`StdinSession` or raw `io::write` for output,
returning the exit status from `main`, `Logged::*` for descriptor
IO, `File::*` path calls, `Instant::now` (panicking form, has an
`io` contract), `env::args` (confined, no syscall). Sleep is the
exception: no claimed sleep exists (§7).

## 2. Current state (inventory)

96 `#[unconfined]` annotations in `crates/jomodb/src/*.rt` + CLI
`main.rt`. Only 21 bodies touch the OS directly; 68 are pure
propagation, 7 are constructors/no-ops tainted by the graph
(`DiskManager::new`, `BufferPool::new`, `Tree::new`, `Db::begin`
— zero IO — `NoopWalFlusher`, the `WalFlusher` trait declaration).

| File | n | Direct IO |
|---|---|---|
| disk.rt | 23 | exists, dir open+sync, rename, open×2 forms, remove, read/write page, sync_db, metadata, wal write/read/flush/set_len, close×2 |
| tree.rt | 16 | none (fetch/evict/split/meta propagation) |
| main.rt (CLI) | 16 | stdout write, stdin read, env args, metadata, eprintln, exit |
| db.rt | 12 | none |
| buffer_pool.rt | 9 | none (write-back propagation) |
| tx.rt | 9 | `Instant::now` + `thread::sleep` in abort retry |
| recovery.rt | 6 | none |
| log_manager.rt | 5 | none (spill/flush propagation) |
| others | 0 | — |

Structure that matters:

- The only `File`s are `DiskManager.db_file` / `wal_file`:
  `Mutex<Option<File>>`, each positioned IO under that file's mutex.
- `Db` is `Clone + Send + Sync`, all `&self`; `Tx` is `Send`, not
  `Sync`, holds `Arc<DbInner>`. No thread is spawned in the
  library; concurrency is caller-driven. Shutdown force-aborts
  transactions owned by other threads; group commit lets one
  committer's flush sync others' records; an evicting reader
  writes back another transaction's dirty page; `Drop` for
  `DbInner`/`Tx` runs IO on whichever thread drops last.
- Therefore a claim cannot be exclusive per-transaction, per-thread
  or per-file, and cannot be a lock-like guard: it is held across
  blocking mutex/condvar waits, and re-entrancy is deep and cyclic
  (shutdown → force-abort → tree → split → meta write / WAL flush).
  Fortunately the claim is not a runtime object at all (§1): it is
  one global log predicate, and `MayDo` quantifies over all
  interleavings. This matches the structure exactly.
- Open/recovery/rebuild are the only single-threaded IO phases
  (before `Db` is published). Durability points: `Tx::commit` WAL
  flush, write-back WAL-rule flush, shutdown / install-root /
  create / rebuild `sync_db` + directory syncs.

## 3. The claim (Tier 1: call shape)

One claim for the library, in `crates/jomodb/specs/Lib.antt`,
session-uniform: no constructor mentions a session number, so the
unknown session of a `File` taken out of a mutex guard is
irrelevant and one helper lemma discharges every `MayDo`
(prototyped, §9). Paths are suffix-shaped with a per-call
existential base `X` (the database path is a runtime value; a
single global existential would break incremental `MayDo`):

```antt
pub data IsNext (call : Exchange) : (session : ℕ) → Type 0 where
  opens_data    : (session) (base) → IsOpenBy rw_create        (base ++ [0]) call → IsNext call session
  opens_existing: (session) (base) → IsOpenBy rw_existing      (base ++ [0]) call → IsNext call session
  opens_wal     : (session) (base) → IsOpenBy rw_create        ((base ++ ".wal") ++ [0]) call → IsNext call session
  opens_rebuild : (session) (base) → IsOpenBy rw_create_trunc  ((base ++ ".rebuild") ++ [0]) call → IsNext call session
  opens_dir     : (session) (path) → IsOpen (path ++ [0]) call → IsNext call session
  renames       : (session) (base) → IsRename ((base ++ ".rebuild") ++ [0]) (base ++ [0]) call → IsNext call session
  removes       : (session) (base) → IsRemoval ((base ++ ".rebuild") ++ [0]) call → IsNext call session
  status_of     : (session) (base) → IsStatusOf (base ++ [0]) call → IsNext call session  -- and .wal form
  writes_at     : (session descriptor bytes offset) → IsWriteAt descriptor bytes offset call → IsNext call session
  reads_at      : (session descriptor size offset) → IsReadAt descriptor size offset call → IsNext call session
  syncs         : (session descriptor) → IsSync descriptor call → IsNext call session
  resizes       : (session descriptor size) → IsResize descriptor size call → IsNext call session
  statuses      : (session descriptor) → IsStatus descriptor call → IsNext call session
  closes        : (session descriptor) → IsClose descriptor call → IsNext call session
  clocks        : (session) → clock call → IsNext call session  -- Instant::now in abort retry

AllExpected no_calls = Unit
AllExpected (then_call earlier session call) = AllExpected earlier × IsNext call session
```

`rw_create` / `rw_existing` / `rw_create_trunc` are the three
`OpenOptions` records actually used (read+write, with
create / plain / create+truncate; default mode, no custom flags —
`are_valid` forbids more under a claim). "Descriptor calls are on
the descriptor that session's open returned" is not in `IsNext`;
it comes from `AreFiles` inside `Kept`.

What Tier 1 proves: every system call the program makes is one of
the listed shapes — opens only of `X`, `X.wal`, `X.rebuild` with
the stated flags, rename only `X.rebuild → X`, removal only of
`X.rebuild`, positioned reads/writes, fsync, ftruncate, fstat,
close, clock reads — on descriptors obtained from those opens.
Sequential `read`/`write` on other descriptors, unlisted opens,
sockets, exec, etc. are refused by the proof (negative variant
verified, §9). Phase 3 added the terminal shapes to `IsNext`
(session start, sequential read on fd 0, write on fd 1, raw
write on fd 2 in session 0), so those three are admitted; the
library itself makes none of them.

What Tier 1 does not prove: any ordering (data sync before WAL
sync is admitted), offsets, contents, durability, the WAL rule.
The directory open admits any read-only open (parent-dir path
shape is not pinned; pinning it needs a path-decomposition lemma
and is optional tightening).

## 4. Threading through the code

No signature changes to data flow; the claim threads as ghost
preconditions:

- Every function on a descriptor-IO path gains
  `requires claim { specs.IsClaim File-ghosts.allows }` and loses
  `#[unconfined]`. Call sites discharge from `known.requires.claim`;
  entry points use `means_it`. This is the bulk of the 68
  propagation sites: tree, buffer_pool, tx, db, recovery,
  log_manager, disk methods. Constructors and `Db::begin` simply
  lose the annotation (they do no IO; storing `Arc<DiskManager>`
  needs no claim).
- Functions doing path calls (open/rename/remove/status_of:
  `open_or_create_files`, `open_existing_disk`,
  `create_rebuild_disk`, `rebuild_from_log`, `file_exists`,
  `sync_parent_dir`'s dir open) additionally carry `io` clauses —
  `requires io` for `MayOpen`/`IsPath`, `always io { Kept … }` —
  threaded up to the entry point: `Db::open` /
  `open_with_options`. So the public API gains `io` clauses and an
  `IsPath` precondition on the database path (no NUL byte, length
  < 4096), discharged by callers from argv facts or an explicit
  check. This is an API-visible change and should be stated in the
  README/design 04.
- `WalFlusher` trait: `flush_up_to` gains the `requires claim`
  clause (trait clauses live on the trait). As implemented, the
  signature also takes `&DiskManager`: a trait signature
  otherwise cannot name `File-ghosts` (no `File` in scope), and
  a ghost member on a `dyn` has no generated proof ("no proof
  can be generated yet for a `dyn` whose ghost members nothing
  gives" at the coercion, the store, and the call). The
  caller's disk manager brings the ghost into scope; the
  production implementation flushes through that same disk
  manager's WAL file and ignores the parameter otherwise.
  `NoopWalFlusher` discharges trivially; no token is stored.
- `Mutex<Option<File>>` stays exactly as-is. No wrapper invariant,
  brand, keyed mutex or IO thread is needed for Tier 1: the
  session-uniform claim makes the unknown session irrelevant.
  Mutexes stay unleveled (a leveled guard may do no IO while held,
  since any syscall may block); internal deadlock freedom
  was unproved at this Tier 1 stage and is since claimed in
  the conditional form of design/12 section 5, via rank
  tokens rather than leveled guards (key-lock deadlock
  freedom is proved separately, design/08 section 2.3).
- `Drop` impls (`DbInner`, `Tx`, `File` itself): drop has no
  precondition, so IO in drop must be claim-preserving for any
  state — it is, since every call shape is admitted and closes are
  always allowed. The `requires claim` needed inside drop-called
  functions (`internal_close`, `abort_transaction`) is the one
  delicate point: a `Drop` impl cannot state it. Options, in
  order of preference: (a) prove drop's callees from the ghost
  identity alone — the claim identity is a property of the ghost,
  not of runtime state, so if every `File` in the program is
  created under the one ghost instantiation, `IsClaim` holds
  wherever the ghost is in scope; whether the prover accepts this
  inside `Drop` is a Phase-2 experiment; (b) keep explicit
  `shutdown`/`rollback` as the claimed path and make drop a
  no-op best-effort (behaviour change: last-handle drop no longer
  flushes — the checkpoint-on-drop behaviour is currently relied
  on by tests); (c) leave drop unconfined, which forfeits the
  claim for the whole program (an unconfined function can do
  anything, so `always` on main becomes unprovable if drop is
  reachable). The Phase 2 experiment settled it: (a) does not
  work — drop cannot discharge `requires claim` over the
  generic File ghost — so (b) is implemented. `DbInner` drop
  is a no-op (field drop closes the files; dropping the last
  handle without shutdown is crash-equivalent, recovery on
  next open). `Tx` drop does no IO: a read-only tx releases
  its locks in memory, a writing tx is marked pending-undo
  (`TxPhase::Aborting`, Abort record owed, write set and key
  locks retained) for shutdown force-abort or recovery, so
  its uncommitted writes stay unobservable until then. The
  internal-close protocol was deleted; tests that relied on
  drop-rollback / checkpoint-on-drop now assert the new
  semantics or call `shutdown`.

## 5. Code changes forced by the claim

Mechanical, behaviour-preserving except where noted:

1. Descriptor IO via `Logged::*` (qualified; inherent unconfined
   names shadow): `read_exact_at`/`write_all_at` become
   hand-written loops over `Logged::read_at`/`write_at` (single
   calls returning counts) with loop invariants; short-read →
   `UnexpectedEof` classification in `read_page` re-derived from
   the count. `sync_all`/`set_len`/`metadata` become the
   `Logged` `&mut` forms (guards already give `&mut`; `set_len`
   takes `usize`, so WAL size < 2^64 is already implied).
2. Path calls via `File::rename/remove/metadata_of`;
   `Path::exists` becomes `metadata_of` + error-kind match
   (behaviour: same answer, one syscall either way).
   `sync_parent_dir`: `File::open(dir)` + `Logged::sync_all` —
   already the shape used.
3. `OpenOptions` restricted to the three records in §3; default
   mode only. `open_rw_truncate` must not use `File::create_new`
   (no io contract) — it does not.
4. CLI: `env::args` is confined already. Output via
   `StdoutSession::write` (or raw `io::write(1/2, …)`), stdin via
   `StdinSession`; `eprintln!` replaced by a fd-2 write;
   `process::exit` replaced by returning the status from `main`;
   `fs::metadata` in main becomes `File::metadata_of`. The CLI
   claim extends Tier 1 with session-0 constructors: read on fd 0,
   write on fds 1/2. `is_terminal` has no claimed form — drop the
   check or move prompt suppression to an argv flag (behaviour
   change, minor).
5. Path lemmas: `text(wal_path_for(p)) ≡ text(p) ++ ".wal"` and
   the `.rebuild` analogue for `String::push_str`; `IsPath`
   preservation under suffix append (length < 4096 must account
   for the suffix: precondition becomes `length < 4096 - 8` or
   the check is done per derived path).

## 6. Tier 2: occupancy and watermark facts

Tier 1 restricts call shapes. Tier 2 adds session-history
predicates in `specs/` (`CoveredBy`, `SyncedCover`,
`WalOpened`/`DbOpened`, `UnionCoverAny`, `SyncedExistsAnyBase`,
…) and occupancy `ensures` on the disk/log/tx/buffer-pool
helpers. What is proved:

- Exact helper level (`&mut File`): `write_all_at_logged` Ok
  ⇒ the session extended by exchanges whose successful writes
  cover `[offset, offset+length)`; `sync_all_logged` Ok ⇒ the
  session extended by exactly one successful sync exchange;
  `read_exact_at_logged` likewise for extension. (Not exactly
  one write exchange: short writes and `Interrupted` loop.)
- Disk layer (`&self`, files behind mutexes): the wrapper
  structs inside the mutexes (`DiskDbFile`/`DiskWalFile`)
  carry ghost invariants — the file was opened on the wrapper
  path, and for the WAL, writes in its session cover the
  contiguous prefix `[base, covered)`, with a sync postdating
  covering writes for `[base, synced)` once `synced > base`.
  `base` is the WAL end at open (reset by `wal_set_len`): the
  pre-existing prefix on reopen was not written this session,
  so every statement is relative to a base, never `[0, lsn)`.
  Runtime shadow watermarks (`base`/`covered`/`synced`, read
  nowhere else) maintain the invariant. The `&self` ensures
  are existential over path/file/base: `wal_write_at` Ok
  returns the covered watermark and states cover of the
  written range and of `[base, covered)`, with
  `covered ≥ offset+length` unless the write started past the
  covered prefix (a gap); `wal_flush` Ok ⇒ a made WAL-opened
  session ends with a successful sync postdating writes
  covering `[base, covered)`; `write_page`/`sync_db` Ok ⇒ a
  made DB-opened session covering the page range / ending
  with a successful sync.
- Log manager: `LogState` carries a ghost `tier2` invariant:
  `base ≤ flushed ≤ written ≤ next`, every byte of
  `[base, written)` was landed by a write exchange in some
  made WAL-opened session (`UnionCoverAny` — the session may
  differ per byte), and once `flushed > base` some such
  session synced after covering writes
  (`SyncedExistsAnyBase`), plus the buffer-geometry clauses
  the maintenance needs. `append` Ok ⇒ union cover up to some
  `written ≤ lsn`; `flush_up_to(target)` Ok ⇒ union cover up
  to some `goal ≤ target`, with a synced session once
  `goal > base`.
- `Tx::commit`: a writing commit that returns Ok leaves the
  `durable_end` shadow at the Commit record end, with union
  cover up to some `goal ≤ durable_end` and a synced WAL
  session. A read-only commit leaves `durable_end ≡ 0`.
- Write-back: `write_back_frame` Ok ⇒ a made DB-opened
  session recorded writes covering the page's byte range.

### The boundary (what Tier 2 does not prove)

The literal statements — "`flush_up_to(lsn)` Ok ⇒ writes
before the sync in the WAL session cover `[0, lsn)`",
"`commit` Ok ⇒ a sync postdates the write containing the
commit record", "page write preceded by a WAL sync covering
the page LSN" — are **not** proved, for contract-surface
reasons, not for lack of trying:

- **Session identity is lost across mutexes.** Plain
  `Mutex<T>` contracts expose only the lock level, not the
  contents, so a `&self` ensures cannot name the WAL session
  inside the disk mutex, tie the wrapper path to
  `self.wal_path`, or tie `LogState`'s watermarks to that
  session. Existential witnesses from successive calls may
  therefore differ in proof logic even though reachable
  states always use the one session. This is why cover is a
  per-byte union over any WAL-opened session, why the synced
  component is "some session, some base", and why no
  same-session write-then-sync statement composes at the
  log/tx level. (At the disk layer, inside one lock hold,
  the same-session statement *is* proved: `wal_flush`'s
  `SyncedCover`.)
- **The flush clamp is not contract-visible.**
  `goal = min(target, next_lsn at entry)` and
  `flushed ≥ goal` need watermark monotonicity across lock
  releases, which no contract states. Hence `goal ≤ target`
  existential, with no lower bound tying `goal` to the
  target or to a commit record end, and no
  `synced ≥ goal` bound. Defensive clamps in the code
  (written advances only when the written range joins the
  written prefix; append waits rather than claim past the
  written prefix or the buffer geometry) are unreachable in
  reachable states and exist so the invariant is maintainable
  across lock releases; behaviour is otherwise unchanged.
- **Occupancy is not contents.** Cover predicates compare
  offsets, counts and results, never bytes. "The write
  containing the commit record" as a byte statement would
  need a byte-stream invariant tied across append/flush;
  existential byte streams per call do not compose.
- **Cross-session order is inexpressible.** WAL sync (WAL
  session) before page write (DB session) cannot be stated
  from the two session histories; the caller's own
  `io.old/io.new` contain only its path calls.
- **The write-back WAL rule goes through `dyn WalFlusher`.**
  `NoopWalFlusher` returns Ok without flushing (test-helper
  use), so a trait ensures "Ok ⇒ synced covering lsn" is
  false, and a ghost member on `dyn` has no generated proof
  (§4). The page LSN ≤ `next_lsn` fact the clamp needs is
  likewise not contract-visible.

Mechanisms that could recover identity exist —
`KeyedMutex<T: HasKey>` (contracts see the key), `Seen<T>`
snapshots, ghost `Half`/`Element` state — but using them
means restructuring the disk methods into closures and the
log-manager append/flush protocol into a phase machine with
listener waits (condvar wait takes a `MutexGuard`;
`KeyedMutex` has no guard). That is a redesign with real
behaviour/proof risk, recorded here as the future route if
the literal durability statement is ever required. Tier 2
does not need a stronger claim predicate, and a fully
ordered claim predicate would need session identity in the
claim, which brings back wrapper invariants/brands; not
recommended.

## 7. Sleep, clocks, and other leftovers

- `thread::sleep` in abort backoff has no claimed form. Options:
  (a) bounded spin on `Instant::now` (claim admits clock calls;
  burns CPU for up to the 10 s budget in the worst case — the
  backoff exists precisely to avoid hammering, so this is a real
  regression under contention); (b) condvar wait with timeout —
  check whether std's `Condvar::wait_timeout` is claim-compatible
  (it is a futex, likely unconfined without contract; unverified);
  (c) restructure abort retry to return `BufferFull` to the caller
  after N attempts without sleeping (API/behaviour change);
  (d) keep abort unconfined — forfeits the whole claim, rejected.
  Recommendation: check (b) first; fall back to (a) with a short
  spin + `thread::yield_now` if that is claim-compatible, else
  (c) with the retry budget preserved as attempt count. This is a
  behaviour decision for the owner, flagged in §10. Resolved in
  Phase 2: `Condvar::wait_timeout` does not exist and
  `yield_now` is confined, but `thread::park_timeout` is
  claim-compatible, so the abort backoff is a deadline loop
  (`Instant::now`, admitted by the claim's `clocks` constructor;
  the `always io` conversion is std's `may_ask` lemma) with
  `park_timeout` waits. A spurious wakeup or unpark token only
  shortens a backoff step; the 10 s deadline still bounds it.
- `Instant::now` (panicking) is claim-compatible; `try_now` is
  not. Abort deadline already uses `now`.
- What legitimately remains unconfined: nothing in the library or
  CLI if the above lands. `main` itself becomes confined with
  `always io` + status return. The test-helper stays
  `proved = False` (it spawns threads, kills processes, uses
  `dd`-style fault injection — out of claim scope by design).

## 8. Risks and blockers

- Drop + `requires claim` (§4): expected fine, must prototype.
- `Condvar::wait_timeout` / `yield_now` claim status: unverified.
- Session numbering: path calls consume session numbers; the
  session-uniform claim makes this irrelevant. Good.
- `IsPath` precondition leaks into the public API (`Db::open`):
  callers must prove path well-formedness. The CLI discharges
  from argv; library users get a new proof obligation (runtime
  behaviour unchanged — previously a NUL path failed at open).
- Proof size: each `MayDo` site is one lemma application, but
  there are ~90 sites and every signature change re-proves its
  callers. Incremental `.dev --only` keeps this tractable; expect
  the crate to re-prove in tens of seconds per edit.
- Claim strength honesty: Tier 1 alone is a syscall-shape claim,
  not a durability proof, and Tier 2 as proved is occupancy
  with the §6 boundary, still not the literal durability
  statement. README must say so. Do not oversell.

## 9. Prototype result (already done)

Scratch crate on the owner's machine (`/tmp/io-proto`), proved
build exit 0, no axioms, no `#[unconfined]` anywhere:

- `main`/`run` with `always io Kept AllExpected`, opener
  `requires io { length io.old ≡ 0 }`, opens data/WAL/rebuild via
  `OpenOptions` + dir via `File::open`, `write_at`+`sync_all`
  each, `close`, `File::rename`, dir `sync_all`.
- Crux: both files as `Arc<Mutex<Wrapper{file: Option<File>}>>`
  (mirrors `Mutex<Option<File>>`, no ghost invariant), two spawned
  threads locking the WAL mutex doing `write_at`+`sync_all`+
  `read_at`, main concurrently on the data mutex (group-commit
  shape). Plain unleveled mutex suffices.
- Suffix-path variant (per-call existential base) also exit 0.
- Negative variant (`Logged::write`, opening `evil.db`) refused
  with unproved `MayDo`/`MayOpen` goals: the claim has teeth.
- Size: code 107 lines, spec 63–73, proofs ~211. The one helper
  lemma (`expected`, via std `may_do`) discharges every descriptor
  call; `may_start` handles closing; `within_claim` each `always`.

## 10. Phased plan

Phase 1 — claim + disk layer (est. 150–250 new goals, mostly
lemma applications): specs claim (§3), `Logged::*` conversion and
exact/all loops in disk.rt, path-call conversion, `requires
claim` on disk methods, opener `io` clauses. Gate: `.dev --only
disk` exit 0 with claim; run-all green.

Phase 2 — propagation + drop experiment (est. 200–400 goals):
`requires claim` through log_manager, buffer_pool (+ trait),
tree, tx, db, recovery; remove `#[unconfined]` everywhere in the
library; prototype drop (§4) first — if (a) fails, stop and
re-decide before proceeding. Sleep replacement (§7) lands here.
Gate: library builds proved with zero `#[unconfined]`; run-all
green. **Done**: gate met as stated. Notes: `always io` also
threads through every caller of `abort_transaction` (the
backoff clock), not only the open path; `rebuild_from_log`
states its claim over the instantiated ghost
(`ghost_for AllExpected`, given in `proofs/Invariants.antt`)
since its signature mentions no `File`; `disk::is_db_path`
was added so runtime-path callers can discharge `IsDbPath`.
The CLI caller is affected exactly as feared: `Db::open`'s IO
clauses make the unconfined CLI fail its proved build, and
threading the Repl methods then forbids their unconfined
printing — minimal CLI threading is inseparable from Phase 3,
so the CLI is left unconfined (runtime unchanged via
`build.sh`) until then.

Phase 3 — CLI (est. 50–100 goals): stdin/stdout sessions, status
return, `is_terminal` removal, claim extension for fds 0/1/2,
`main` confined with `always io`. Gate: `bazelisk build
//crates/jomodb //crates/jomodb-cli:jomodb_cli` exit 0, no axioms;
run-all green; README claim statement updated. **Done**: gate
met as stated. Notes: the claim extension lives in the
library's `IsNext` (session start, `IsRead 0`, `IsWrite 1`,
and `IsWrite 2` in session 0 for the raw stderr write), since
one ghost — hence one claim — covers the whole program; the
library itself makes none of those calls. Stdin/stdout go
through `logged::Scanner`/`Printer` over the sessions, so
`read_until`/`write_all` and the REPL wording are unchanged;
stderr is a raw `io::write(2, …)` loop (std has no stderr
session, and std's `may_print` covers fd 1 only, so the
`by_own_call` argument is specialised to fd 2 in the CLI
proofs). `is_terminal` is gone: the prompt is printed by
default and suppressed with `--no-prompt` (usage
`jomodb-cli [--no-prompt] <dbfile>`; the transcript/crash/
compat suites pass the flag). `main` checks `disk::is_db_path`
first and refuses a path that cannot satisfy `IsDbPath` with
`[InvalidArgument] invalid argument`, exit 1, where opening
previously failed in the OS; `fs::metadata` became
`File::metadata_of`, `process::exit` became returning the
status. The Repl methods thread `requires claim` (File,
AnyPrint and AnyScan ghosts) and `always io`; apart from
`main` and the stderr loop, the default tactic discharges
them.

Phase 4 — Tier 2 occupancy: session-history predicates,
`LogState` ghost invariant, flush watermark, commit
durability ensures, WAL-rule ensures. **Done** in the
strongest form the contract surface supports: exact helper
ensures, disk wrapper invariants with existential `&self`
ensures, the `LogState` union-cover invariant, commit
`durable_end` ensures, and write-back page-cover ensures.
The literal same-session durability statements are not
proved; §6 states the boundary precisely (session identity
across mutexes, flush clamp, contents, cross-session order,
`dyn WalFlusher`) and the redesign that could recover them.

Open decisions for the owner: none outstanding for the IO
claim. (Sleep replacement was
resolved in Phase 2, §7; `is_terminal` prompt behaviour in
Phase 3, §10; the `IsPath` precondition in the public API,
§8, stands as stated.)
