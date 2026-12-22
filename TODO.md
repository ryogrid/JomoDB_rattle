# TODO — JomoDB_rattle port

Port of [ryogrid/JomoDB](https://github.com/ryogrid/JomoDB) (C++23)
to the rattle language. Design: `design/00-overview.md` …
`design/11-abstract-model.md`. The original `jomodb-design/`
documents remain normative for behaviour.

Working rules:

- Commit (and push) at each phase boundary, after agent review of
  the diff. Design docs are reviewed before Phase 0 starts.
- Plain rattle with `requires`/`ensures` contracts (D8),
  discharged by the verified Bazel build (see Verification
  below); `build.sh` is the `--unproved` path. No FFI. Explicit
  bounds-checking discipline for unchecked arithmetic/indexing
  (`design/01-architecture.md` section 8.3).
- The original's `bench/` is explicitly not ported.
- Check items off here as they land; keep this file in the same
  commit as the work it describes.

## Phase 0 — Skeleton and build script

- [x] Repository layout: `crates/jomodb`, `crates/jomodb-cli`,
      `crates/jomodb-test-helper`, `tests/`, `design/`
- [x] `build.sh`: resolve `$RATTLE_HOME` / `$RATTLE` /
      `$RATTLE_LIBRARY`, build the two binary crates (each linking
      `jomodb` in; no library-only build) into `target/` with
      `--unproved -O3` (~0.5 s per invocation measured Phase 0)
- [x] Minimal `lib.rt` (version constants, `Error`/`ErrorState`/
      `Result`, with contracts) and stub `main.rt` for both
      binaries; plain rattle throughout (no dialect), crate roots
      carry `#![targets("x86_64-linux")]`, `#[unconfined]` mains
- [x] Unit-test harness (D9): `jomodb-test-helper unit <area>`
      subcommand skeleton + `tests/run-all.sh` stub, so every
      later phase adds tests to a running mechanism
- [x] Verify: `./build.sh` succeeds from a clean checkout on Ryo's
      machine; binaries run and print a banner/version; a contract
      on a stub function compiles unproved
- [x] Agent review, commit, push

## Phase 1 — Page format, disk manager, CRC-32C

- [x] `crc32c.rt`: table-driven CRC-32C (const-generated table if
      plain rattle accepts it, else checked-in literal) +
      known-vector tests; functional contract
- [x] `page.rt`: header/cell encode-decode, slotted-page insert /
      delete / compact, split page surgery, checksum verify; page
      type invariant + surgery contracts; checked offset helpers
- [x] `disk.rt`: two-file management (`Mutex<Option<File>>` close),
      `read_at`/`write_at`, `sync_all`, `set_len`, `rename`,
      directory sync (bare filename ⇒ `.`); exactly-one-file
      detection
- [x] Meta page encode/decode, creation (meta + empty root leaf),
      page allocator under meta mutex
- [x] Unit tests: page surgery, CRC vectors, meta round-trip
- [x] Agent review, commit, push

## Phase 2 — Buffer pool

- [x] Frames (`RwLock` latch per frame, writer-preferring), page
      table, pin counts, Clock eviction with reference bits
- [x] Fetch/guard protocol: page-table claim at victim
      reservation, loading/evicting state + condvar wait, dirty
      clear order (F3), `fetch_new` for allocated pages,
      `BufferFull` when no victim; concurrent-miss test (F1)
- [x] Dirty write-back honouring the WAL rule via a flush callback
      (`WalFlusher` trait; `NoopWalFlusher` stub until Phase 4)
- [x] Unit tests: eviction order, pin protection, BufferFull
      (pool suite, 21 checks; 76 total)
- [x] Agent review, commit, push

## Phase 3 — B-link tree

- [x] Descent with move-right and latch coupling; root latch for
      root publication
- [x] Search, insert with splits and separator posting by
      re-descent, root installation
- [x] Delete without merge; range scan with bounds validation
      (`start >= end` empty success, over-long bound `KeyTooLarge`)
- [x] Size-limit enforcement (`KeyTooLarge`, per-operation
      `ValueTooLarge`, guaranteed 1978)
- [x] Model-based randomized tests vs sorted map (tree suite, 37 checks; 113 total)
- [x] Agent review, commit, push

## Phase 4 — WAL, locking, transaction API

- [x] `log_record.rt` + `log_manager.rt`: record encode/decode, log manager (append/flush
      mutexes, claim protocol, watermarks, `flush_up_to` target
      `min(lsn, next_lsn)`, oversized-record path, sticky I/O error
      as kind + raw_os_error); watermark/WAL-rule contracts
- [x] Fault-injection test hook (default-off, test-only surface)
      in disk/WAL layer for poisoned-Db tests
- [x] Page-LSN stamping (record end offset); WAL rule wired into
      buffer-pool write-back
- [x] `lock_manager.rt`: striped per-key S/X table, No-Wait grant,
      upgrade rule
- [x] `Db::open` (create path; `frame_count == 0` ⇒
      `InvalidArgument`), `begin`, `Tx::put/get/delete_/
      scan_range/commit/rollback` with contracts, shared
      `Arc<Mutex<TxState>>` + registry weak refs, `Tx` not-Sync,
      write set + runtime rollback (BufferFull retry in undo,
      abort-append-failure stamp fallback, no Abort record for
      read-only tx), put atomicity after WAL append, error
      liveness table, drop-rolls-back, `DbClosed` precedence
- [x] Poisoned-Db behaviour on WAL failure
- [x] Unit/integration tests: lock, log, tx, db suites
      (76 new checks; 189 total) incl. conflict abort, upgrade,
      scan phantom, shutdown abort of idle tx, poison via fault hook
- [x] Agent review, commit, push

## Phase 5 — Recovery, rebuild, shutdown

- [x] Recovery: streaming analysis (torn tail, bounded memory),
      redo from last checkpoint, per-key undo (undo pages stamped
      `valid_log_end`), `next_tx_id` seeding, appends resume at
      `valid_log_end`
- [x] Torn-page rebuild: triggers, WAL-valid-prefix gate,
      `.rebuild` file, full-log replay, atomic rename + dir sync,
      one attempt per open
- [x] `Db::shutdown` protocol (closing state, registry
      force-abort incl. idle Tx, drain, flush + sync, Checkpoint
      only after successful sync, close); idempotent/retryable,
      poisoned-Db behaviour (landed in Phase 4)
- [x] Internal close protocol on last-handle drop (write-back +
      sync + WAL flush, no Checkpoint; failed-open rebuild path)
- [x] Tests: torn WAL tail at every truncation offset, checkpoint
      vs full replay equivalence, per-key undo interleavings,
      rebuild triggers and gate (recovery suite, 22 checks; 211 total)
- [x] Agent review, commit, push

## Phase 6 — REPL

- [x] `jomodb-cli <dbfile>`: banner via pre-open existence check,
      command loop (`begin/put/get/del/scan/commit/rollback/help/
      quit`) with exact messages/help/prompt rules from
      `design/04-api-and-repl.md` section 2, liveness-based Tx
      drop, EOF rollback, clean shutdown on exit, exit codes
- [x] Acceptance session from `design/04-api-and-repl.md` runs
      verbatim
- [x] Agent review, commit, push

## Phase 7 — Test suites

- [x] `jomodb-test-helper` modes: unit suite, `write-loop`,
      `verify`, `stress`, torn-page helpers
- [x] `tests/run-all.sh` + suites: unit, REPL transcript, crash
      harness (kill -9 loop), torn-page rebuild, concurrency
      stress (disjoint keys + hot key), watchdog timeouts
- [x] Cross-implementation compatibility suite vs the C++ build
      (create/read/write/recover/rebuild in both directions), if D1
      byte compatibility stands
- [x] Full run green on Ryo's machine (2026-12-20: unit 211,
      repl, crash kill -9 x10 + torn meta/root/data + gate,
      stress 4 threads x 200 ops, compat vs C++ build;
      run-all ~28 s)
- [x] Agent review, commit, push

## Phase 8 — README and finish

- [x] README: what it is, build/run instructions, API example
      (compiles as written), design-doc links, parity/compatibility
      claims matched to demonstrated tests, license note
- [x] Final pass over `design/` for drift vs implementation;
      record D1–D9 outcomes in `06-open-decisions.md`; contract
      inventory checked against `01-architecture.md` section 8
- [x] Agent review, commit, push

## Verification (master; `no-verification` branch = pre-verification state)

Goal: `bazel build //crates/jomodb //crates/jomodb-cli` green with
all contracts discharged. `jomodb-test-helper` stays
`proved = False`. Never weaken an `ensures` or strengthen a
`requires` to dodge a goal; a false clause is fixed in code or
restated to the true statement and noted here.

### Phase A — Bazel setup + contract syntax/confinement (done 2026-12-20)

- [x] `MODULE.bazel` (absolute `local_path_override` to the rattle
      tree, documented in README), `.bazelversion` 9.3.1,
      `.bazelrc`, per-crate `BUILD.bazel`, `specs/` + `proofs/`
      (`default_tactic = auto`) for jomodb and jomodb-cli;
      test-helper `proved = False`. `build.sh` unproved path kept.
- [x] Contract syntax fixes: `Ok tt`, `(v : _) → result ≢ Ok v`,
      `∨` → `⊎`, `types.<module>-<Enum>.<Variant>`, `.now`/`.old`
      projections, ℤ literals as `pos n`.
- [x] IO confinement: `#[unconfined]` on IO-performing functions
      (disk open helpers, force-abort, WAL append, `Drop` impls,
      REPL methods).
- [x] Census after Phase A: library 76 functions with open goals
      (tree 23, page 14, buffer_pool 9, tx 6, db 5, log_record 5,
      disk 4, lock_manager 3, log_manager 3, recovery 3,
      crc32c 1, error 0); CLI 1 (`take_token`).

### Phase B — Base modules proved

- [x] `error` (0 goals from the start), `crc32c` (1 goal: loop
      invariant for empty input) — 0 open goals
- [x] `page` (14 functions, 29 goals: helper `ensures` bounds +
      loop invariants + corrupt-header guards) — 0 open goals
- [x] `log_record` (5 functions, 11 goals: explicit truncating
      casts, `encode_image` length ensures, span guards in body
      readers) — 0 open goals

### Phase C — Remaining modules

- [x] `disk`, `lock_manager`, `log_manager`, `recovery`, `db`,
      `tx`, CLI `take_token` — 0 open goals
- [x] `buffer_pool`: `fetch`/`fetch_new` ensures the returned
      guard's mode is the requested mode (via `get_frame` /
      `latch_guard` ensures); `PageGuard::page_mut` / `mark_dirty`
      ensure mode is preserved — 0 open goals
- [x] `tree` (46 goals were blocked on the buffer-pool mode
      ensures above): unblocked, plus `Tree::lookup` ensures
      `high_key_length ≤ 1024` (lookup itself returns `Corrupt`
      on a larger high key), which let the redundant
      `high_key_length > 1024` guard in `Tx::put` be removed —
      0 open goals. The `scan_range_visit` callback precondition
      needed no extra work at the `tx` caller.
- [x] `bazelisk build //crates/jomodb //crates/jomodb-cli:jomodb_cli` green
      (exit 0, no axioms); `tests/run-all.sh` still green;
      README status updated

Verification is complete for the library and CLI.
`jomodb-test-helper` remains `proved = False`. Remaining
`TODO(proof)` items in the sources are stronger functional
claims not yet stated (whole-tree abstract-map semantics
on real code, pin lifetime, …), not open goals. (The WAL
codec round-trip was stated and proved in section-5
phase 1 below.) See README
"Verified build" for exactly what the proofs do and do not
cover.

### Repeatable read (`design/08-repeatable-read.md`)

- [x] Claim formulated precisely: pinned-key reread
      stability, read-your-writes, commit invisibility
      scoped to pinned keys (no snapshot), phantoms
      explicit, termination conditions
- [x] Lock grant rule proved exactly over holder lists
      (`grantable` iff `NoConflict`, denial names a
      conflicting holder); holder transitions proved
      (`merged_holders` upgrade/preserve, `without_holder`
      remove/preserve); `LockEntry` ghost invariant;
      exclusion lemmas in `proofs/RepeatableRead.antt`
- [x] Transaction lock bookkeeping proved:
      `acquire_lock`/`release_locks` ensures, `TxState`
      ghost invariant (duplicate-free `lock_keys`, write-set
      keys locked while Active/Aborting), abort Ok leaves
      phase `Aborted` with `lock_keys` empty
- [ ] Temporal repeatable-read statement in literal
      interleaving form (successive reads same value across
      concurrent commits) and tree abstract-map ensures:
      inexpressible on the then-current API (state behind
      `Arc<Mutex<..>>` / `RwLock`, model `Unit`; no
      interleaving vocabulary). Superseded in part by
      section-5 phase 4 stage (c) below (Tx pinned-shadow
      temporal ensures, scan ascending/in-range order);
      the literal statement remains in the Tier B item
      below

### IO claim (`design/07-io-claims.md`, Tier 1 + Tier 2)

- [x] Phase 1 — claim + disk layer: `AllExpected` in
      `crates/jomodb/specs/Lib.antt`, `Logged::*` conversion,
      path calls, `requires claim` / `always io` on the open
      path, `disk::is_db_path`
- [x] Phase 2 — propagation through log_manager, buffer_pool,
      tree, tx, db, recovery; drop is no-IO (option (b));
      abort backoff is `thread::park_timeout`; library proved
      with zero `#[unconfined]`
- [x] Phase 3 — CLI: claim extended with terminal shapes
      (session start, read fd 0, write fd 1, raw write fd 2),
      `Scanner`/`Printer` sessions, stderr by fd-2 writes,
      status returned from confined `main`, `is_terminal`
      removed (prompt by default, `--no-prompt` suppresses;
      suites pass the flag), `is_db_path` check in `main`;
      `bazelisk build //crates/jomodb
      //crates/jomodb-cli:jomodb_cli` exit 0, no axioms, zero
      `#[unconfined]` in library or CLI; run-all green
- [x] Phase 4 — Tier 2 occupancy ensures: session-history
      predicates in `specs/`, exact helper ensures, disk
      wrapper invariants with existential `&self` ensures
      (same-session sync-after-cover at the disk layer),
      `LogState` union-cover ghost invariant, flush/commit
      occupancy ensures, write-back page-cover ensures.
      Literal same-session durability / WAL-rule statements
      not proved — boundary and future route in
      `design/07-io-claims.md` section 6

### No dirty reads, provenance-class claim (`design/09-no-dirty-reads.md`)

- [x] Phase 1 — specs `Prov` encoding (status/tx/present/
      version, value existential only), `LockEntry` Half
      pair + invariant (`Uncommitted(U)` →
      holders = [(U, Exclusive)]), `transition` helper with
      ghost `change`, stripe wrappers `validate` /
      `mark_uncommitted` / `mark_committed` /
      `mark_committed_keep`, `try_acquire` grant ensures
      `CommittedOrOwn`; lemmas in `proofs/Prov.antt`.
      Release-without-transition audit: poisoned commit is
      the only such path, handled by transition-to-committed
      under poison (design/09 section 6.2 option (a))
- [x] Phase 2 — `Tx` id/observed/before shadows,
      `get`/`put`/`delete_` pinning `ObservedOk` ensures
      (before-image and read-your-writes included),
      transitions on put/delete apply, commit, poisoned
      commit, abort undo (pending-undo and writing-drop
      retain `Uncommitted(id)` + holders; shutdown via
      force-abort undo). Verified build exit 0, no axioms,
      no user `Owns`, no `#[unconfined]` added; run-all
      green (239 unit checks). Exact value tie remains the
      design/09 section 2.3 step-3 boundary
- [x] Phase 3 — scan: visitor validates each returned
      key under the leaf read latch right after its S
      grant; `ScanAcc` accumulator ghost invariant
      (`ScanObservedOk` over collected entries) carries
      the per-key facts out of the closure, scan ensures
      states per-entry `ObservedOk` over the `scan_own`
      shadow; phantom/unreturned keys excluded.
      Verified build exit 0, run-all green
- [x] Phase 4 — claim wording in `design/08` section 2,
      `design/09` status, `docs/VERIFICATION.md`
      section 3, README, this file; evidence re-captured
      in `docs/verification-build-output.txt` on final
      master (redacted, with scan negative control).
      Remaining boundary: exact value tie (design/09
      section 2.3 step 3) and temporal reread equality
      (design/08 section 3), both unproved

### Pinned-key stability (`design/08` section 2.1)

- [x] Per-step invariant proved: 16 lemmas in
      `proofs/Pinned.antt` -- while `T` pins a key (S or X
      holder), no other `U` holds or can be granted X on
      it (nor S if `T` holds X), denial names a
      conflicting holder, the `mark_*` transition guard is
      unsatisfiable for `U != T`, provenance class while
      pinned is committed (S) / committed-or-own (X), and
      holder + class are preserved across other
      transactions' grants/releases. `try_acquire` denial
      ensures names the conflicting holder; `mark_*`
      ensures version >= 1 with actual-entry witness
      (mutation-checked)
- [x] Mutation-path audit: no in-scope counterexample;
      every path is own-transaction, grant-denied before
      tree access, value-preserving cell movement
      (split/evict/load; inspection + tests only), or a
      finishing path. Residuals recorded in `design/08`
      section 2.1: cell-byte tie, stripe-mutex table
      plumbing, temporal composition, ignored `mark_*`
      false (unreachable by inspection), poisoned-commit
      non-sticky LSN-overflow corner (practically
      unreachable), second `Db::open` / tx-id wrap /
      internal `pub` scope exclusions
- [x] Abstract trace induction (`design/08` section 2.2):
      `specs.KeyStep`/`KeyTrace` single-key model (grant /
      deny / mark / release, hypotheses copied from the
      code paths' ensures) and `proofs/Trace.antt`
      (`step_preserves`, `trace_preserves`,
      `pinned_trace_stable`, `other_trace_stable`) -- a
      trace never releasing `T` keeps the pin and
      committed-or-own provenance, marks necessarily
      `T`'s own; other-transaction steps alone leave
      provenance exactly unchanged. Model-to-program
      correspondence informal (documented); phantoms out
      of scope by construction
- [x] Docs: `design/08` section 2.1, `design/09` status
      cross-reference, `docs/VERIFICATION.md` section 3,
      README proof summary; verified build + run-all
      green, evidence re-captured in
      `docs/verification-build-output.txt`

## Section-5 proof program (Lean PROOF_ABSTRACT_JA section 5 scope)

Pre-program master preserved as branch `pre-section5-proof`
(e183eb0, local + origin). Behaviour, file format and API
semantics stay compatible; verified build green at each commit.

### Phase 1: pure functions (contracts/specs/proofs only)
- [x] Byte load/store round-trips (2/4/8-byte split/join)
- [x] CRC-32C spec definition, implementation = spec,
      test vector "123456789" -> E3069283
- [x] Page codec round-trips (meta/tree page/cell,
      checksum seal = verify)
- [x] Log record codec round-trip (encode->decode identity;
      decoded bytes are an encoding)
- [x] compare_bytes total order (reflexive/antisymmetric/
      transitive, sign = dictionary order)
- [x] Next tx id: analyze_wal max_tx_id is the true maximum;
      seed exceeds it
- [x] Log analysis: valid_log_end = longest valid prefix end;
      committed/loser classification per rule

### Phase 2: page-unit ghost
- [x] Page abstract key sequence ghost + page invariant
      (sorted, no duplicates, below high key) preserved by
      insert/erase/split (`specs/Page.antt` `page_keys` /
      `PageStructOk`, `proofs/Page.antt`; conditional
      ensures: surgery preserves the invariant and the
      exact key-sequence effect given `PageStructOk` and
      the stated position/below-high/encoding hypotheses;
      `init` establishes it and `validate` Ok implies it.
      Discharging `PageStructOk` for latch-held pages
      through the guard/buffer-pool contract remains
      phase 4)
- [x] Split partition: two pages exactly partition the
      original key range/sequence (`split_at` Ok gives
      left = take pos / right = drop pos of the original
      `page_keys`, both `PageStructOk`, high keys and
      counts exact, conditional on the left keys lying
      below the new high key; Err leaves the page image
      unchanged)
- [x] Leaf binary search = lower_bound, connected to the
      page invariant at call sites (`leaf_lower_bound`
      conditional on `PageStructOk` + leaf byte gives
      `LowerBound` and equality with `lower_bound_of`;
      get/lookup/put/erase state the same conditional
      fact for the guard page image, put additionally
      `InsertPosOk` when not found. The `PageStructOk`
      antecedent is not yet discharged at the latch call
      sites -- phase 4)

### Phase 3: abstract model theorems (bridge informal)
- [x] Scan completeness/order on abstract tree model
      (`specs/Abstract.antt`, `proofs/Abstract.antt`;
      design/11)
- [x] Whole-tree invariant on abstract model (no duplicate
      keys, leaves ascending, preserved by insert/erase/
      split/root split, locate landing)
- [x] Theorem B recovery on abstract model (recovered
      content = committed state, both paths)
- [x] Redo idempotence at content level on abstract model

- [x] Rollback correctness (abstract content level,
      phase 3): for every write-set key the before-image
      is restored (inserted key removed, deleted key
      revived with original value, updated key restored),
      other keys unchanged; pending-undo resume = whole
      rollback, covering the drop / shutdown force-abort
      paths at the abstract level; provenance-level
      (design/09) vs content-level (cell bytes) distinction
      stated in design/11 section 3. Connecting the
      abstract content to the code's cell bytes remains
      phase 4

### Phase 4: brand/token redesign (design doc + review first)
- [x] design/10 English design doc + agent review,
      review findings incorporated; prototypes spot2
      (counted pin-fragment algebra, reduced one-key form)
      and spot3 (force-abort bundle) passed, negatives
      refused as specified in design/10 section 13
- [x] Stage (a) no-brand session fallback: `flush_exact`
      bound (Ok implies synced >= target, short sync
      poisons), commit `synced_shadow >= durable_end`,
      write-back flushes exact page LSN before page write.
      Literal same-session identity remains existential
      Tier 2 only
- [x] Stage (b) Tier A exact provenance: exact value in
      lock entry, validate compare/learn (mismatch under
      a live entry aborts; relearn after entry removal /
      reopen scoped out), `ObservedExact` ensures
- [x] Stage (c) Tier A temporal shadow: Tx pinned shadow
      + generation invalidation, temporal ensures on
      get/put/delete, scan ascending/in-range/no-dup +
      per-returned pinned shadow, rollback restored-list
      runtime check. No public brand API (`Db<B>` not
      introduced; owner decision in design/10 section 14)
- [x] Tier B algebra gate (design/10 sections 3.3, 13):
      full counted assertion algebra over arbitrary
      keys/txs/pages in `specs/Algebra.antt` +
      `proofs/Algebra.antt` (AuthKey/Pin/PageContent/
      TreeShape/TxView/AuthSession/AuthDbSession/
      AgreeSynced/AgreeDbWritten, plus an AuthTxId
      allocator assertion begin-tx MaySplit needs),
      compose = append-or-invalid under capacity/budget/
      pairwise-agreement validity, `IsAlgebra` proved,
      MaySplit helpers for issue/return pin, update key,
      update page, split page, deposit/withdraw page,
      begin/end tx, advance session/db-session, issue
      agree fragments. Negative controls: duplicated
      AuthKey invalid by capacity (committed lemma);
      update with an outstanding reader pin proved not
      MaySplit in a scratch variant (not committed).
      Standalone specs/proofs only: no runtime code uses
      the algebra yet, no Tier B claim is made for the
      running system
- [x] Tier B / literal brand claims: dynamic counted
      pin-fragment algebra plumbed into the code (brand
      API, Element split/exchange call sites),
      lock-table transition in exchange form, tree
      abstract map, recovery content fold on real code,
      literal same-session WAL identity. First Tier B
      implementation design reviewed: verdict not ready
      for phase 0 (4 Critical, 10 Major); design revised
      in design/10 (disposition table section 0).
      Re-review of that revision: verdict again not ready
      for phase 0 (K1-K3, J1-J6 + minors); design amended
      again in design/10 (re-review disposition table
      section 0): split activation partitions the parent
      previously-tied set by group range (absence ties
      incl.) adding only the triggering key, FullRange
      groups only from a FullRange parent, 6.2
      split/absence wording weakened, phase-0 mutation
      tying an untied cell refused (K1); learn and
      commit/undo/poisoned/duplicate marks join
      bundle+stripe+registry+master, writer tie joins
      bundle+stripe+registry under the leaf write latch,
      3.3/3.4 rewritten, false learn parenthetical deleted,
      phase 4 learn/marks join master with registry join
      added phase 5 (K2); AuthKey mode class
      None|Shared|Exclusive with self-consistency,
      pin-by-class validity, class transitions, section 4
      delta + mutation check (K3); activation
      registry+master, root publication/reservoir shape
      registry+shape+master order (J1); load exchange any
      variant to loaded variant tied-empty, page_bound
      monotone ghost bound, recovery redo/undo tie joins
      master (J2); base exchange + reservoir moved
      phase 6 to phase 1 scope/gate with fragment-absent
      owner invariants, phase-2 handle agree split from
      log agree source (J3); end helper TxView(tx,[],ws)
      arbitrary ws (J4); 6.2 poisoned exclusion,
      written_pages historical, leaf/leaf tied agreement
      incl. FullRange absence vs presence (J5); failed
      open burns brand, no verified reopen loop, instances
      bounded by brand types in source (J6); minors:
      write-guard snapshot refresh, agree-source lock
      edges, separator in-range precondition, sealing
      audit gate in phase 1, segment-deposit costing note.
      Focused re-review of that revision: verdict again not
      ready for phase 0 (2 Critical, 2 Major, 4 minors);
      design amended again in design/10 (focused re-review
      disposition table section 0, superseding J1/J3 where
      they conflict): transactional leaf split activation
      joins bundle+stripe+registry+master in TxState ->
      leaf write latch -> stripe -> registry -> master
      order, recovery leaf activation registry+master
      under auth_keys empty, internal separator-only
      activation registry+master unchanged, phase-0/5
      mutation witness for the narrower leaf join
      (Critical 1); root publication serialized by holding
      the prepared root write latch from construction
      through flush-under-guard (no frame re-latch), swap
      and registry+shape+master publication exchange, lock
      edges audited in 3.4, idempotent helper rejected
      (Critical 2); tie helpers normalize the registry in
      the same exchange (key removed from other leaves'
      tied sets, FullRange downgraded to
      Keys((deposit ∩ old_range) \ {k})),
      activation range-normalizes overlapping non-group
      assertions (range_known/header_tied cleared,
      FullRange downgraded to Keys(deposit ∩ old_range),
      composing to Keys((deposit ∩ old_range) \
      group_tied_keys)) with no disjointness
      precondition (Major 1); interim invariant phases 1-4
      known_pages empty and no page assertions,
      create-root/recovery-lazy/orphan assertions phase 5
      only, reservoir tied-reset retest in phase-5 gate
      (Major 2); minors: claim-time reset releases pool
      state before registry+master, K1 mutation witness
      key in auth_keys, reservoir adjustment resets
      AuthKey deposits/auth_keys so final attempt starts
      auth_keys empty (segment/scan deposits final attempt
      only), page_bound seeded/raised to at least root+1.
      Further re-review of that revision: verdict again not
      ready for phase 0 (Major A/B + 8 minors); design
      amended again in design/10 (further re-review
      disposition table section 0): root publication
      range-normalizes non-group internal assertions at
      the new root level in the publication exchange
      (range_known/header_tied cleared, FullRange
      downgraded to Keys(deposit separators ∩ old_range);
      sections 3.3/4/5.3/6.2, phase-5 gate mutation)
      (Major A); writer/recovery tie normalizes its own
      target (range_known cleared, FullRange downgraded
      to Keys((deposit ∩ old_range) ∪ {k}), if k outside the
      known range or the copied header disagrees)
      (Major B); minors: activation normalization
      composition Keys((deposit ∩ old_range) \ group_tied_keys),
      separator posting joins registry+master stated,
      bundle+stripe activation-context signature shape
      for split_leaf/split_leaf_chain, activation range
      normalization same-kind/same-level wording,
      tied_seps absence semantics defined,
      flush-under-guard clears dirty_requested on
      success, claim point named evicting+table-claim+pin,
      normalization runtime reverse indexes with
      complexity bound.
      Latest re-review of that revision: verdict again
      not ready for phase 0 (Major 1/2 + minors, distinct
      from the focused re-review's Major 1/2); design
      amended again in design/10 (latest re-review
      disposition table section 0): every FullRange
      downgrade formula intersects deposit keys with the
      old known range -- tie Keys((deposit ∩ old_range)
      \ {k}), activation Keys(deposit ∩ old_range)
      composing to Keys((deposit ∩ old_range) \
      group_tied_keys), root Keys(deposit separators ∩
      old_range), own-target Keys((deposit ∩ old_range)
      ∪ {k}) -- so no stale out-of-range deposit key is
      newly tied, propagated through design/10 sections
      3.3/4/5.3/5.7/6.2/9 with phase-0/5 mutation checks
      against an out-of-range deposit witness (Major 1);
      separator posting does NOT copy/update the header
      and does NOT set header_tied, only adds the
      separator tie (Keys(S) -> Keys(S ∪ {key}),
      FullRange stays FullRange, header fields/
      header_tied/range_known unchanged), phase-0/5
      mutation check against a header_tied=false witness
      (Major 2); minors: writer/recovery target
      Keys(S) -> Keys(S ∪ {k}) explicit, section-5.4
      index bound carries per-assertion and
      per-downgraded-key log factors, reservoir
      reverse-index clear/rebuild cost stated as the
      open-path exception.
      Phase 0 specs delta landed (specs/proofs only, no
      runtime plumbing, no Tier B claim for the running
      system): design/10 section 4 assertion set (Pin
      mode/obs, AuthKey mode class, Leaf/Internal/Orphan
      tied assertions, AuthMaster, AgreeSession/
      AgreeDbWritten, absence rule, initial_part/
      base_part), IsAlgebra re-proved, transition helpers
      for agree/auth-db advance, begin/end/base exchange,
      grant/upgrade/release/validate, learn and all marks
      (bundle+stripe+registry+master), separator tie,
      load/claim-reset, page creation, writer/recovery
      tie, root publication, leaf activation
      (transactional bundle+stripe+registry+master;
      recovery registry+master under auth_keys empty),
      internal activation, and reservoir shape adjustment,
      with the section 4 mutation checks run in scratch
      and reverted (one correction: the exclusive-pin
      pairwise rule is redundant given pin-by-class plus
      pin budget, retained as defense in depth; design/10
      section 4 gate text amended accordingly).
      Plumbing phase 1 landed (design/10 sections 3.4,
      5, 7.1, 7.3, 9): Db<B>/Tx<B>/open(path, options,
      elem) with initial_part requires, genericity
      through DbInner/Tree/BufferPool/LogManager/
      DiskManager/LockManager/registry, stage-B base
      exchange + fragment reservoir (split at each
      build_inner wiring, join reclaim on failed attempt,
      combined adjustment between attempts; AuthKey
      deposit/auth_keys and tied resets vacuous),
      fragments parked in owners with fragment-absent
      invariants, interim known_pages empty / no page
      assertions, sealing pub(crate) with the in-crate
      test-helper binary root (proved=False, 259 checks
      unchanged), inject methods pub(crate), exact
      export list, tests/sealing-audit.sh in run-all.
      CLI passes one element under Brand; test suites
      use per-suite brand types. DbAlgebra is
      non-generic (generic DbAlgebra<B> not provable
      with the current toolchain; brand tie is the open
      requires + owner invariants). No claim-wording
      change; no Tier B claim for the running system.
      Plumbing phase 2 landed (design/10 sections 3.2,
      5.4, 5.5, 9): AuthSession write/sync/learn meetings
      in the WAL wrapper and AuthDbSession written-pages
      in the DB wrapper (auth fragments in their own
      KeyedMutexes nested inside the file mutexes -- a
      generic state holding a File cannot sit in a
      KeyedMutex inside a generic type), per-call scratch
      agree fragments split from the log/pool agree
      sources (absent-source branch returns DbClosed at
      callers, unreachable after wiring), handle
      AgreeSession(0,0) split from the log agree source
      at begin (phase 3 master exchange takes over),
      flush_exact(target, &mut AgreeSession), commit
      ensures over the handle fragment and write-back
      ordered ensures (literal-identity wording updated
      in README/VERIFICATION/PROOF_ABSTRACT EN+JA for
      commit/write-back only), retained watermark agree
      fragment in the log manager tying log watermarks to
      auth bounds for the flush ensures, auth
      covered/synced/written carried monotonically in
      the reservoir across open attempts, wal_set_len
      removed and set_wal_end shadow reset, dyn
      WalFlusher already absent since phase 1 (verified
      by grep). Written-pages records meeting write_page
      calls since wiring; pre-wiring plain initialization
      writes are excluded. Interim known_pages empty.
      Plumbing phase 3 landed (design/10 sections 3.4,
      5.2, 9): AuthMaster runtime mirrors
      (next/active/auth_keys, known_pages empty interim),
      begin under lifecycle with master as id source and
      agree issuance in the begin exchange, AtomicU64
      counter removed, TxView bundle fragment in TxState
      with named bundle states, finishing-path end
      exchanges removing the id from the active set when
      the master is present, failed begin consumes no id
      (tested), shutdown force-abort / writing-drop
      pending undo / retry bundle completion tested via
      the active mirror. Deviations: TxView pinned list
      stays empty until phase-4 pin fragments (a nonempty
      pinned mirror cannot be maintained soundly without
      AuthKey/Pin joins); write-history invariant extends
      the Tier A write-set map by a suffix retained across
      undo pops, with exact append ensures at each write
      push; reservoir carries next/active/auth_keys
      mirrors across open attempts (reset deferred to
      phase 5) and its next id is at least the recovery
      seed, closing the phase-1 build_inner gap.
      Phase 4 landed: stripe
      fragments/AuthKey mirrors owned in stripe mutexes,
      entry halves removed, runtime deposit retains learned
      provenance (relearn-after-removal retired for learned
      keys in runtime lock path), lock-manager/tx plumbing
      performs bundle+stripe and bundle+stripe+master
      exchanges on running paths for grant/denial/re-lock/
      upgrade/release-one/two-shared-holder/validate/marks,
      TxView pinned mirror populated, mark-before-put in
      exchange, exact conditional fallback on bundle
      disagreement (drop bundle fragment, bundle state to
      AbsentFinishing where applicable, exact runtime
      result, no exchange claim for that operation),
      known_pages empty, no page assertions, registry join
      deferred phase 5 and not claimed. Gate: verified
      build, audit, run-all with C++ compat, sealing audit,
      four scratch mutations refused and reverted.
      Phase 5 chunk 2 landed: orphan creation after allocation,
      lazy creation on routed fetch load of an unknown
      page, load transition (any old variant to loaded
      tied-empty leaf/internal), claim-time tied reset
      at victim reservation with pool state released
      before victim write-back (reset stands on claim
      unwind), separator tie on posting under the
      internal write latch (separator-only; header/
      header_tied/range_known unchanged), each joining
      registry+master with affected-pair candidate
      checks and incremental tied/range/position index
      maintenance; bound raise max(bound, pg + 1) with
      pg == u64::MAX refused; create/rebuild root
      assertion wired after build_inner, landing only
      on the empty registry of a fresh wiring (carried
      known pages exact fallback); guard snapshots
      after latch acquisition, historical for read
      guards, refreshed by write guards after their
      own exchanges; exact conditional fallback on
      absent/disagreement/already-known (incl. reused
      allocated id after rebuild retaining its reset
      assertion)/unknown target/bound overflow/
      separator out of range/mirror construction or
      candidate failure, runtime proceeding exactly
      with no exchange claim.
      Phase 5 chunk 3 landed: writer tie bundle+stripe+registry
      under leaf write latch (no master), recovery
      redo/undo tie registry+master (auth_keys empty,
      no AuthKey deposit), ordinary abort undo tie
      before mark, duplicate-key undo combined
      tie+re-mark bundle+stripe+registry+master
      (Committed(prev)->Committed(before), pin
      Known(prev)->Known(before), TxView entry popped
      atomically; remarked absent erase returns Ok);
      target deposit/tied/header normalization with
      FullRange downgrade via deposit intersect
      old_range, other-leaf normalization, no
      whole-page re-tie; context threaded through
      Tree put/erase/delete and split signatures with
      no tie on split application (later mark may
      exact-fallback until activation); pin mirrors
      may reorder to set-pin form; candidate
      construction scans/clones mirrors, no stronger
      cost bound claimed; exact conditional fallback
      on absent/disagreement/unknown or non-leaf
      target/candidate or agreement or header failure/
      split, bundle dropped where applicable, no
      exchange claim.
      Phase 5 chunk 4 landed: split activation transactional/
      recovery/internal, two-way and chain, in the
      parent-rewrite latch hold (transactional leaf
      bundle+stripe+registry+master, duplicate-undo
      activation+re-mark combined, recovery leaf
      registry+master auth_keys empty, internal
      registry+master; tied partition from parent,
      only triggering key/separator newly tied and
      only if it lands in a group, FullRange only
      from FullRange parent, exact sibling ranges,
      parent low retained only if previously known,
      non-group tie/range normalization with
      downgrade deposit intersect old_range minus
      group tied keys incl. absence-tie containment;
      separator tie when posting splits, separator-
      only, no header copy); root publication with
      prepared root write latch held through
      flush-under-guard (dirty_requested cleared
      only on success, never re-latching), sync,
      expected-root swap and registry+shape+master
      publication (whole-range FullRange root,
      same-level range normalization, epoch+1;
      flush/sync/swap loser remains orphan, publishes
      nothing); raw kind-0 application no activation/
      no claim; exact conditional fallback incl.
      template/parent/candidate/partition/trigger
      checks, level/epoch overflow, publication
      disagreement after successful swap, and
      remark-activation posting failure restoring
      caller mirrors/write-set and dropping bundle.
      Gates: verified build //crates/jomodb +
      //crates/jomodb-cli:jomodb_cli exit 0, no
      axioms, no new Owns/unconfined (test-helper
      only, pre-existing), run-all green (294 unit,
      repl, crash, stress incl. new root-split
      concurrent phase D, C++ compat both
      directions); scratch mutations refused:
      group_tied Keys->FullRange, activation
      normalization omitted, downgrade omitting
      group-key removal, root range normalization
      omitted, downgrade omitting old_range
      intersection, flush-under-guard leaving
      dirty_requested set, separator posting setting
      header_tied.
      Phase 5 chunk 5 landed: section 6.2 locate/get/put/erase/
      scan ensures in tied-residency form plus
      abstract-map theorems over map_lookup/own_lookup
      (committed, uncommitted before vs own new,
      unknown tied presence/absence, untied-unknown
      base None non-claim, validity tied/pin agreement,
      tie target + tied registry exact applied image
      conditional on target page in registry,
      provenance frame, load/reservoir reset tied
      none, root/sep/internal tied preservation,
      locate FullRange vs Keys untied no claim,
      ScanMapOk); code ensures strengthened with no
      behaviour change (guard snapshot identity
      through fetch/locate, tree get/lookup value
      bounds, tree scan bound ensures; Tx observed/
      temporal/scan ordered already named the form);
      reservoir tied/deposit reset retested across a
      rebuild attempt (final auth_keys empty,
      overwrite/delete/scan/reopen, four-frame pool);
      stress phase E split/evict/load/unposted-sibling
      four-frame pool with reopen. Gates: verified
      build //crates/jomodb +
      //crates/jomodb-cli:jomodb_cli exit 0, no
      axioms, no new Owns/unconfined, run-all green
      (298 unit, repl, crash, stress incl. phases D+E,
      C++ compat both directions); scratch mutations
      refused: committed map reading uncommitted new,
      tied_lookup ignoring tied state, tie
      normalization omitted, reset keeping tied state.
      Exact conditional fallback throughout: failed
      exchange attaches no claim, runtime exact.
      Remaining phase-5 gate gaps: locate image-range/
      level not a guard ensures (latched image identity
      not exported by guard model), tree-layer map
      alone not claimed, prepared-latch/sibling-order
      exhibits by construction/stress not
      proof-refused, first-learn base equality open
      (lazy learn boundary final, phase 6); full Tier B
      not claimed.
      Load/learn boundary: learn claimed only under
      the tied-lookup check; load transition resets
      tied state to empty.
      Phase 6 landed (master 9f20e4d):
      recovery fold on real code as the application
      sequence fold (specs/Abstract.antt fold_images/
      redo_apps/undo_apps/recovery_apps/rebuild_apps;
      proofs/Abstract.antt recovery_fold base-relative,
      rebuild_fold complete over empty, fold_both_paths,
      fold_images_frame/at, apply_image_commute,
      undo_omitted_not_fold/undo_after_not_before);
      redo/undo tied application registry+master with
      tie/own-target normalization and recovery split
      activation registry+master under auth_keys empty
      (phase 5), separator tie separator-only;
      run_recovery undo ensures over the returned
      RecoveryOutcome applied list (dropped at
      publication, transient distinct-loser-key state),
      apply_image bounds ensures, erase invalid-key
      never-NotFound ensures; Db::open publication
      ensures (master seed active/auth_keys empty,
      master_next >= 1) threaded through
      open_existing_once/open_existing; orphan/internal
      exclusion theorems (tied_lookup_orphan/internal,
      map_lookup_orphan_internal) plus runtime tests
      (unreachable copied/zero pages, exact scan/ghost/
      reopen; fold exact scan normal + rebuild).
      Owner decisions final by design default: no open
      scan, lazy learn boundary is the claim wording;
      no segment-key deposits per section 5.7 costing
      note (distinct segment keys retained for Db life
      buying only evicted/loaded segment keys), so
      auth_keys publishes empty. Gates: verified build
      exit 0, no axioms, no new Owns/unconfined,
      run-all green (303 unit, repl, crash, stress,
      C++ compat both directions); scratch mutation undo
      omitting before-image (applying None) refused by
      run_recovery undo ensures. Phase 7 final wording/evidence landed in this pass: scope exclusions now closed removed where accurate (internal bypass sealed, lock-table transition in conditional exchange form, literal commit/write-back/begin-end identity, relearn-after-removal retired for learned keys, tx-id wrap closed by AuthMaster allocation with exhaustion answering Corrupt); learn/base and physical-durability boundaries kept explicit; design/08, design/09, design/10 status and boundary sections, README, docs/VERIFICATION.md, PROOF_ABSTRACT.md and PROOF_ABSTRACT_JA.md updated to exact final claims/API/trust/residuals including exact conditional fallback, poisoned-commit exclusion, first-learn/base-map, untied-cell, locate-guard and tree-layer-map-alone non-claims, brand lifetime and trust base. Evidence re-captured in docs/verification-build-output.txt on master 9f20e4d plus phase-7 wording/evidence files only: clean verified build exit 0, axiom/unconfined greps, run-all green incl. C++ bidirectional compatibility, negative control refused. Load re-entry final: per-key tied + validate compare, no runtime image comparison, no open scan, no segment-key deposits. Optional separately-gated residuals: open scan, runtime image comparison, WAL byte content, dyn brand erasure.
- [x] Docs: README, docs/VERIFICATION.md,
      PROOF_ABSTRACT EN+JA, design/08/09/10 status and
      this file updated to the Tier B phase-7 final
      boundary; evidence re-captured in
      `docs/verification-build-output.txt` on master
      9f20e4d plus wording/evidence files only (clean
      verified build exit 0, axiom/unconfined greps,
      run-all incl. C++ compat, negative control refused)

## Key-lock deadlock freedom (No-Wait)

- [x] Decision-level proof (`specs/Lib.antt`
      `HolderModes`/`GrantOrDeny`, `proofs/NoWait.antt`):
      every key lock request in a real mode against a
      holder list of real modes resolves grant-or-deny
      exactly once (`grant_or_deny` by induction on
      holders, `grant_or_deny_exclusive` via
      `no_conflict_contra`, packaged as `grant_xor_deny`),
      tied to `grantable`'s ensures (true iff
      `NoConflict`, false only with a named
      `ConflictingHolder`); deny is the trace model's
      kind-1 self-loop (`deny_resolves`), grant its
      kind-0 step under `merged_holders`' ensures
      (`grant_resolves`). No waiting state, hence no
      wait-for edge between transactions over key locks.
      Boundary kept explicit: internal
      Mutex/RwLock/condvar deadlock, liveness/livelock/
      starvation, and the BufferFull abort-undo park-retry
      wait are not proved; abort-on-deny is tx.rt
      call-site inspection, not an ensures. Mutation
      (deny branch claiming grant) refused, restored.
      Docs: `docs/VERIFICATION.md`, design/03 section 1,
      design/08 sections 2.3/3, design/10 boundary,
      README, PROOF_ABSTRACT EN+JA; evidence re-captured.

## Internal deadlock freedom

Commissioned: prove deadlock-freedom including internal
Mutex/RwLock/KeyedMutex/Condvar waits and the BufferFull
abort-undo park-retry. Design: design/12. The toolchain's
leveled locks + total-main theorem do not apply (I/O
under leveled guard forbidden, KeyedMutex has no leveled
form, Condvar wait requires an unleveled guard); the
program is rank-token contract enforcement + abstract
wait-for acyclicity + sealing audit + informal bridge,
in the abstract-trace style.

- [x] Phase A: foundation. Lock/wait inventory and rank
      order (close > lifecycle > TxState > frame >
      stripe > registry > shape > master > root > meta >
      pool_state > agree > test > flush > log_state >
      wal_file > auth_wal > db_file > auth_db; frame one
      class with structural sub-potential: descent,
      scan/move-right, split sibling, eviction victim)
      audited and recorded in design/12; abstract proof
      specs/Deadlock.antt + proofs/Deadlock.antt
      (path_decreases by induction, no_wait_cycle,
      no_closing_step; condvar reacquire as rank edge;
      BufferFull park as no-outgoing-edge, deadline-
      bounded step); hang fixes: oversized direct-write
      completion advances buffer_base_lsn, notify_all on
      flush advance and on every retained take, log
      geometry defensive waits -> sticky Corrupt instead
      of no-notifier infinite wait, locate/scan
      self-reference (right_link/child == latched page)
      -> Corrupt; small-capacity oversized append+flush
      regression test. Claim boundary: Phase A does NOT
      claim the running system deadlock-free; rank
      discipline is audited, not contract-enforced.
      Condvar predicate progress and scheduler fairness
      are assumptions/exclusions; livelock/starvation
      (incl. BufferFull retry success) not claimed.
      Gates: verified build //crates/jomodb:all +
      //crates/jomodb-cli:jomodb_cli +
      //crates/jomodb-test-helper:jomodb_test_helper
      exit 0, no axioms, no new Owns/unconfined (only
      pre-existing test-helper unconfined), run-all
      green (304 unit incl. oversized regression, repl,
      crash, stress, C++ compat both directions);
      scratch mutation reversing the WaitEdge
      inequality refused (exit 1), reverted byte-exact.
      Module headers buffer_pool/log_manager/recovery/
      tree/tx/db/error updated from proofs-deferred to
      verified-build wording in the same commit.
- [x] Phase B1: rank-token infrastructure
      (src/rank.rt: linear RankToken, level = minimum
      held rank, enter/exit with linear RankSave stack
      discipline, lock_at/unlock_at, read_at/write_at
      with explicit unlock, wait_at condvar reacquire
      edge, enter/exit around KeyedMutex::with) +
      leaf/lower locks converted (75 acquisition sites:
      agree sources, auth_wal/auth_db, db_file/wal_file,
      meta, root latch, pool state + load_cv, log
      state/flush/test mutexes + log cv waits; test
      mutexes token-threaded, no exception), token
      threaded through B1-internal chains (flush ->
      disk -> auth, write-back -> flush_exact -> log ->
      WAL -> auth, meta -> write_page -> auth_db).
      Interim boundary tokens at not-yet-tokenized
      callers (18 sites, TODO(B2/B3)-marked, enumerated
      in design/12 section 8: tree frame x12, PageGuard
      Drop frame, db close, db lifecycle, tx TxState
      x3) assert the caller's minimum held rank by
      audit; entry tokens only pre-publication /
      public-entry / test-driver. Sealing audit
      extended (raw lock sites outside rank.rt are
      exactly the B2/B3 classes; auth .with/enter count
      match; mint sites enumerated; park only tx.rt).
      Independent Phase A review majors fixed in B1:
      bridge restated (wait step source = any held lock,
      token level = minimum held, condvar reacquire
      below all retained), eviction/load latch
      non-blocking by pin protocol (not sub-potential),
      corrupt-cycle guards (locate descent level /
      move-right high-key monotonic, scan high-key
      monotonic + empty-high right link -> Corrupt),
      direct-write buffer base unconditional + poison
      on short written advance (learn results no longer
      discarded), restore_retained bounded learn retry
      with poison exit + take_retained sticky exit,
      bridge assumptions named in design/12 section 5
      (structural validity, pin protocol, retained
      uniqueness, RwLock fairness excluded, I/O
      completion). Claim boundary unchanged: B1 does
      NOT claim the running system deadlock-free.
      Gates: verified build //crates/jomodb:all +
      cli + test-helper exit 0, no axioms, no new
      Owns/unconfined, run-all green (304 unit, repl,
      crash, stress, C++ compat both directions);
      scratch mutation reversing enter requires
      refused, reverted byte-exact.
- [x] Phase B2: frame latches (enter_frame at-or-above
      frame rank, structural sub-potential bridge;
      PageGuard carries its acquisition save, Drop
      unpin under the derived frame token, explicit
      release capped at TxState rank, scan visitor
      closure receives the token at frame rank with a
      restore postcondition), stripe, registry, shape,
      master token-threaded.
- [x] Phase B3: TxState, lifecycle, close threaded;
      all boundary mints removed and the boundary
      constructor deleted; sealing audit with no
      exception list for production modules; mutation
      check (reversed enter requires refused, exit 1,
      reverted byte-exact); conditional claim of
      design/12 section 5 for the running system, with
      bridge assumptions named and livelock/starvation
      excluded. BufferFull park explicitly: token at
      TxState rank (frame rank after a tree step;
      TxState below close on the shutdown path) across
      park_timeout, bounded exit per entry, no
      wait-for edge, success not guaranteed.
      B2+B3 landed in one combined commit (edits were
      mixed in one tree and gated together; phase
      separation is not preserved in commit history).
      Gates: verified build //crates/jomodb:all + cli
      + test-helper exit 0, no axioms, no new
      Owns/unconfined, build.sh exit 0, run-all green
      (304 unit, sealing audit, repl, crash, stress,
      C++ compat both directions).
