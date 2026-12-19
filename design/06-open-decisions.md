# 06. Open Decisions

Each decision lists options, trade-offs, and a recommendation. The
other design documents assume the recommended option; if a decision
goes the other way, the affected documents are updated in the same
commit that records the decision. Decisions are recorded here with
their outcome once made (append "Decided: ..." — do not rewrite
history).

## D1. On-disk format byte compatibility with the C++ build

- **(a) Byte-compatible (recommended).** Same meta/page/WAL bytes;
  databases are interchangeable between implementations.
  - Pros: strongest possible parity evidence; cross-implementation
    tests (05 section 3.5) catch format bugs that self-tests
    cannot; users of the original can migrate by swapping binaries;
    the format is already fully specified, so the cost is
    discipline, not design.
  - Cons: any latent ambiguity in the original format spec must be
    resolved to match the C++ *code*, not just its docs; the port
    inherits format quirks (e.g. never-truncated WAL) — but it
    inherits those by design anyway.
- **(b) Logically equivalent, format free.** Same algorithms, own
  byte layout.
  - Pros: freedom to simplify encoding (e.g. different record
    framing).
  - Cons: loses the cross-check; "port" becomes "reimplementation
    of similar behaviour", harder to verify; no migration path.
- **Recommendation: (a).** The format documents (02) are written
  for (a).

## D2. Crate layout

- **(a) Library crate + CLI binary crate + test-helper binary
  crate (recommended).** `crates/jomodb`, `crates/jomodb-cli`,
  `crates/jomodb-test-helper`.
  - Pros: mirrors the original (library + `jomodb-cli`); the helper
    keeps crash/stress drivers out of the shipped CLI; library is
    reusable by future rattle programs.
  - Cons: two compiler invocations in `build.sh`, each recompiling
    std + library (no library-only build exists); crate wiring
    must be spelled out in the build command. The REPL is the CLI
    crate itself — no separate REPL crate (this absorbs the former
    D7).
- **(b) Single binary crate with modules.** Library code as modules
  of the CLI.
  - Pros: simplest build.
  - Cons: no reusable library; tests must go through the CLI or
    duplicate code; diverges from the original's shape.
- **Recommendation: (a).**

## D3. Error type shape

- **(a) `Result<T, ErrorState>` with `Error` enum + optional OS
  error (recommended).** One-for-one with the C++ taxonomy.
  - Pros: parity of observable errors; REPL bracket display falls
    out of `Display`; `?` ergonomics; OS error preserved for `Io`.
    The OS error is stored as `ErrorKind` + `raw_os_error()` (not
    an `io::Error` value, which is not `Clone`), so `ErrorState`
    is `Clone` and the WAL sticky error can be reported repeatedly.
  - Cons: `ErrorState` is heavier than a bare enum; every
    signature carries it.
- **(b) Bare `Result<T, Error>`, OS error stringified into a
  variant.** 
  - Pros: smaller error type.
  - Cons: loses structured OS error; diverges from original
    payload; stringification at every I/O site.
- **(c) Panic on I/O errors, `Result` only for expected failures.**
  - Cons: panic is abort in rattle — a disk-full would kill the
    host process. Rejected outright for an embedded library.
- **Recommendation: (a).**

## D4. Frame latch implementation

- **(a) One `RwLock` per frame (recommended).** Shared for
  search/scan descent, exclusive for modification — the original's
  per-page `shared_mutex`.
  - Pros: reader concurrency identical to the original; latch
    coupling protocol ports unchanged; scan/get don't serialize
    against each other.
  - Cons: rattle's `RwLock` is writer-preferring (waiting writer
    blocks new readers; recursive read can deadlock) — safe under
    the consistent descent latch order, but no frame may be
    re-latched by one operation; guard lifetimes across
    buffer-pool calls need care (01 section 3).
- **(b) One `Mutex` per frame.**
  - Pros: simpler; no read/write guard distinction.
  - Cons: serializes concurrent readers of the same page — an
    observable concurrency regression vs the original, and changes
    contention behaviour under the stress test.
- **Recommendation: (a).** Revisit only if rattle's `RwLock` proves
  broken or pathologically slow, with measurements recorded here.

## D5. CRC-32C implementation

- **(a) Software table-driven, constant 256-entry table
  (recommended).**
  - Pros: no FFI (FFI needs the image pipeline); portable; easily
    verified against known vectors and cross-implementation files;
    page-size checksums are not the bottleneck at this design's
    scale.
  - Cons: slower than SSE4.2 `crc32` instruction; table is 1 KiB of
    constants in source (const-generated if plain rattle accepts
    it, else checked in as a literal with a generation note).
- **(b) Bit-by-bit software CRC.**
  - Pros: tiny code.
  - Cons: ~8x slower than table; no reason to accept it.
- **(c) Hardware intrinsic via FFI/image pipeline.**
  - Cons: contradicts the no-FFI constraint; platform-specific.
    Rejected.
- **Recommendation: (a).** Slicing-by-8 is a possible later
  optimization if profiling demands it; format unchanged either
  way.

## D6. Test harness language

- **(a) Shell scripts driving a rattle helper binary
  (recommended).** Crash/stress/REPL/compat suites in `tests/*.sh`;
  the helper exposes write-loop/verify/stress/torn-page modes.
  - Pros: rattle cannot spawn processes, so the harness *must* live
    outside; shell is universally available on the target machine;
    kill -9 timing, `dd` corruption, and transcript diffing are
    natural in shell.
  - Cons: shell quoting discipline required; less structured than a
    real test framework.
- **(b) Python harness driving the same helper binary.**
  - Pros: better process control, timing, and assertions.
  - Cons: adds a Python dependency to the test path (available on
    Ryo's machine, but one more moving part); the original's
    harness style is shell/CMake-driven.
- **Recommendation: (a)** for v1; migrate individual suites to
  Python only if shell becomes the limiting factor, recording the
  change here.

## D7. (merged into D2)

REPL placement was formerly a separate decision; it is part of the
crate-layout decision D2 (REPL = the `jomodb-cli` crate itself) and
is not tracked separately.

## D8. Language mode: plain rattle with contracts (adopted)

- **(a) Plain rattle, contracts written, proofs deferred
  (adopted, Ryo's decision 2026-12-20).** No Rust dialect;
  `requires`/`ensures` and type invariants per
  `01-architecture.md` section 8; build `--unproved`.
  - Pros: the verification-relevant information is in the source
    from the start, so a future proof phase discharges stated
    obligations instead of reconstructing them; contracts compile
    unproved at no runtime cost (verified).
  - Cons: plain-rattle arithmetic/indexing are unchecked (wrap /
    garbage) with no runtime contract checks, so explicit
    bounds-checking discipline is load-bearing until proofs land;
    `#[derive(Drop)]` boilerplate; `println!` needs
    `#[unconfined]`.
- **(b) Rust dialect, no contracts.** Runtime-checked arithmetic
  and indexing, Rust ergonomics — but no place to state
  pre/postconditions, so formal-verification information would
  live only in comments and drift.
- **Decided: (a).**

## D9. Unit-test method

- **(a) Test-helper subcommands from Phase 0 (recommended).** The
  `jomodb-test-helper` binary exposes per-area suites
  (`unit page`, `unit wal`, …) that `tests/run-all.sh` invokes;
  Phase 0 lands the harness with a stub suite so every phase adds
  tests to a running mechanism.
  - Pros: known to work with the one-shot `rattle build`; same
    binary drives crash/stress modes; no toolchain unknowns.
  - Cons: hand-rolled assertions/reporting; internal access needs
    a documented test-only surface (also used for fault
    injection, `05-build-and-test.md` section 3.1).
- **(b) `#[test]` / `--tests` toolchain support.** Exists as a
  compiler flag, but its harness contract in plain-rattle
  unproved builds is unverified; adopting it risks Phase 0 time
  on toolchain archaeology.
- **Recommendation: (a).** Revisit (b) only if the helper harness
  becomes the limiting factor.

## Decisions inherited from the original (not reopened)

For the record, these original decisions carry over without
re-litigation; changing any of them is a behaviour change, not a
porting choice: SS2PL No-Wait (no deadlock detection); logical WAL,
never truncated, checkpoint only at shutdown; steal/no-force;
per-key undo; torn-page rebuild from WAL; no merge on delete; page
IDs never reused; `MAX_KEY_SIZE = 1024`, guaranteed
`MAX_VALUE_SIZE = 1978`; default 1024 frames; exactly two files;
REPL requires explicit `begin`. See the original
`jomodb-design/10-open-decisions.md` for their rationale.
