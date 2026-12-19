# JomoDB_rattle

A port of [JomoDB](https://github.com/ryogrid/JomoDB) — a simple
embedded on-disk key-value store — from C++23 to the rattle programming language.

JomoDB stores key/value pairs in a single namespace on top of a
concurrent B-link tree whose nodes are 4 KiB pages, managed by a
Clock-eviction buffer pool. All access happens inside transactions
(SS2PL No-Wait: Strong Strict Two-Phase Locking with No-Wait
conflict resolution), and a write-ahead log provides crash
recovery. The database consists of exactly two files: the database
file and its append-only WAL file (`<dbfile>.wal`, never truncated).

## Status

Design phase. The design documents under [`design/`](design/) and
the phased task list in [`TODO.md`](TODO.md) are in place;
implementation has not started yet. This README will be completed
in Phase 8, with build/run instructions and an API example verified
against the implementation.

Planned properties (see `design/00-overview.md` and
`design/06-open-decisions.md`):

- Behavioural parity with the C++ implementation: same API
  semantics, error taxonomy, isolation, durability, and REPL.
- On-disk byte compatibility with the C++ build (decision D1):
  databases interchangeable between implementations.
- Plain rattle with `requires`/`ensures` contracts written for
  future verification; proofs not discharged, built `--unproved`.
  No FFI; rattle standard library only.

## Design documents

- [`design/00-overview.md`](design/00-overview.md) — goals, scope,
  porting strategy
- [`design/01-architecture.md`](design/01-architecture.md) — crate
  layout, threading/latching, ownership mapping
- [`design/02-storage-format.md`](design/02-storage-format.md) —
  page/meta/WAL byte layouts
- [`design/03-concurrency-and-recovery.md`](design/03-concurrency-and-recovery.md)
  — SS2PL, buffer pool, WAL, recovery, rebuild, shutdown
- [`design/04-api-and-repl.md`](design/04-api-and-repl.md) — public
  API and REPL specification
- [`design/05-build-and-test.md`](design/05-build-and-test.md) —
  build script and test strategy
- [`design/06-open-decisions.md`](design/06-open-decisions.md) —
  open decisions D1–D9

The original design documents (`jomodb-design/` in the JomoDB
repository) remain normative for behaviour.

## License

MIT, same as the original JomoDB. See [`LICENSE`](LICENSE).
