# 04. Public API and REPL

## 1. Library API (crate `jomodb`)

The API mirrors the C++ header `jomodb.hpp` one-for-one, with
plain-rattle types and `requires`/`ensures` contracts on every
function (decision D8; contract policy in `01-architecture.md`
section 8). Signatures below are the contract; internal module
layout is in `01-architecture.md`. Contracts state validation,
error taxonomy, liveness (section 1.1), and the abstract-state
transition; they are not proved and insert no runtime checks, so
the implementation performs every check the contracts name.

```rust
pub const VERSION_MAJOR: u32 = 0;
pub const VERSION_MINOR: u32 = 1;
pub const MAX_KEY_SIZE: usize = 1024;
pub const MAX_VALUE_SIZE: usize = 1978;      // admission bound (see below)
pub const DEFAULT_FRAME_COUNT: usize = 1024;

pub enum Error {
    NotFound,        // get/delete of a missing key; tx continues
    TxAborted,       // No-Wait lock conflict; tx was rolled back
    TxNotActive,     // Tx already finished
    DbClosed,        // Db is closed (or closing)
    InvalidArgument, // empty key, scan bound misuse
    KeyTooLarge,     // key > 1024 bytes
    ValueTooLarge,   // value over the applicable limit
    BufferFull,      // no evictable frame; tx was rolled back
    Io,              // file operation failed
    Corrupt,         // checksum failure / inconsistent files
}

pub struct ErrorState {
    pub error: Error,
    pub os_error: Option<OsError>,  // Some only for Error::Io; Clone
}
pub struct OsError { pub kind: std::io::ErrorKind, pub raw: Option<i32> }
pub type Result<T> = std::result::Result<T, ErrorState>;

pub struct Options {
    pub frame_count: usize,   // default DEFAULT_FRAME_COUNT
}
impl Default for Options { /* frame_count = DEFAULT_FRAME_COUNT */ }

pub struct Entry {
    pub key: String,
    pub value: Vec<u8>,
}

// Tier B phase 1 (design/10 sections 7.1, 7.3, 9): one
// caller brand per Db instance. DbAlgebra is non-generic
// (a generic DbAlgebra<B> cannot yet be proved with the
// current toolchain); the brand tie is open's requires
// plus the owner invariants.
pub trait DbBrand: Drop + 'static {
    ghost element_name: { ℕ };
}
pub struct DbAlgebra;  // unsafe impl Algebra, compose =
                       // specs.composition

pub struct Db<B: DbBrand> { /* Arc<DbInner<B>> */ }
impl<B: DbBrand> Db<B> {
    pub fn open(
        filepath: &str,
        options: Options,
        elem: Element<DbAlgebra>,
    ) -> Result<Db<B>>;
    // requires: elem.part = encode_part initial_part,
    //           elem.name = B's ghost element_name,
    //           claim + IsDbPath + always io (below)
    pub fn begin(&self) -> Result<Tx<B>>;
    pub fn shutdown(&self) -> Result<()>;
}
impl<B: DbBrand> Clone for Db<B> { /* cheap Arc clone */ }

pub struct Tx<B: DbBrand> { /* Arc<DbInner<B>> + TxState;
                               move-only, Send, not Sync */ }
impl<B: DbBrand> Tx<B> {
    pub fn put(&mut self, key: &str, value: &[u8]) -> Result<()>;
    pub fn get(&mut self, key: &str) -> Result<Vec<u8>>;
    pub fn delete_(&mut self, key: &str) -> Result<()>;
    pub fn scan_range(&mut self, start: &str, end: &str) -> Result<Vec<Entry>>;
    pub fn commit(&mut self) -> Result<()>;
    pub fn rollback(&mut self) -> Result<()>;
}
impl<B: DbBrand> Drop for Tx<B> { /* roll back if still active */ }
```

Notes and deliberate mappings:

- **`delete_` keeps its trailing underscore**, for parity with the
  original API and its documentation.
- **Keys are `&str`.** UTF-8 validity is type-guaranteed; the
  runtime UTF-8 check of the C++ API disappears. Empty key ⇒
  `InvalidArgument`; key length is measured in bytes.
- **Values are `&[u8]` / `Vec<u8>`** — arbitrary bytes, owned copies
  on return, as in the original.
- **`scan_range(start, end)`** returns entries with
  `start <= key < end`, ascending, as materialized owned copies.
  Empty `start` scans from the first key; empty `end` is unbounded
  above. `start >= end` with both non-empty is an **empty-vector
  success**, not an error (original API). Each bound must be a
  legal key or empty: a bound over 1024 bytes is `KeyTooLarge`, as
  for any key argument. Every returned key is S-locked under the
  leaf read latch; non-existent keys are not locked and phantoms
  are possible (`03-concurrency-and-recovery.md` section 1). A
  mid-scan lock conflict discards the partial result and aborts
  the transaction.
- **`commit`/`rollback` take `&mut self`, not `self`.** The original
  leaves the `Tx` object usable-but-finished after commit (further
  calls return `TxNotActive`), and the REPL relies on observing
  that state. Consuming `self` would be more idiomatic Rust but
  would change observable behaviour and complicate the REPL's
  single-`Option<Tx>` state; parity wins. This is recorded here so
  reviewers do not "fix" it silently.
- **`Db` is `Clone + Send + Sync`; all methods take `&self`.**
  `begin` always succeeds on an open, healthy Db; `DbClosed` after
  shutdown begins; `Io` once poisoned. `Tx` is `Send`, not `Sync`
  (`PhantomData<*mut ()>`; `01-architecture.md` section 2).
- **`Options::frame_count == 0`** is rejected at open with
  `InvalidArgument`, before allocation (plain-rattle allocation
  failure aborts; validation is load-bearing). Absurdly large
  values are likewise validated against a documented ceiling
  rather than attempted.
- **Paths are `&str`**: a non-UTF-8 filesystem path cannot be
  named through this API, a deliberate narrowing vs the C++
  `string_view` API, recorded here. Directory sync after creation
  and after rebuild rename syncs the containing directory; for a
  bare filename with no parent component, the containing directory
  is `.`.
- **`shutdown` is idempotent on success, retryable on failure**
  (first error reported, files left open, no Checkpoint unless
  write-back + sync succeeded; poisoned Db still runs the steps
  it can and returns the error). It is the only checkpoint
  path.
- **Drop performs no I/O** (`07-io-claims.md` section 4,
  option (b): a `Drop` impl has no precondition, so it cannot
  discharge the `requires claim` of the shutdown/rollback
  protocols). Dropping the last `Db` handle without shutdown
  is crash-equivalent: field drop closes the files, dirty
  pool pages and unflushed WAL buffer bytes are lost, no
  Checkpoint, and the next open recovers from the WAL exactly
  as after a crash. Dropping a read-only `Tx` releases its
  locks in memory; dropping a writing `Tx` marks it
  pending-undo (`TxPhase::Aborting`, Abort record owed, write
  set and key locks retained) for shutdown force-abort, or
  for recovery as a loser if the `Db` is dropped first. Its
  keys stay locked until then, so uncommitted writes are
  never observable (No-Wait conflict aborts the reader);
  `rollback` is the immediate-undo path. This is a deliberate
  deviation from the C++ original's drop behaviour.
- **Claim preconditions in proved code** (`07-io-claims.md`):
  `Db::<B>::open(path, options, elem)` carries
  `requires claim`, `requires path` (`IsDbPath`: no NUL
  byte, length + 8 < 4096), `always io`, and the brand
  requires above; `Tx` operations and `Db::shutdown`
  carry `requires claim`, plus `always io` where the
  abort backoff clock can run. `jomodb::is_db_path`
  checks a runtime
  path for the `IsDbPath` precondition. Runtime behaviour for
  unproved callers is unchanged, except that a path failing
  `IsDbPath` previously failed in the OS at open.
- **`Error` displays as its enumerator name** (`"TxAborted"`), for
  logging and the REPL. `ErrorState` displays the name plus the OS
  error when present.
- No callbacks, no iterators that borrow the tree, no zero-copy
  reads: results are owned, as in the original. This keeps latch
  lifetimes internal.

### 1.1 Error liveness

Which errors leave the transaction active is contract, stated in
each operation's `ensures` and used by the REPL to decide whether
a transaction is still active:

| Outcome | Transaction |
|---|---|
| Success | stays active (commit/rollback finish it) |
| `NotFound` (get/delete of missing key) | stays active |
| `InvalidArgument`, `KeyTooLarge` (validation, before any change) | stays active, untouched |
| Per-operation `ValueTooLarge` (`V > 4026 - K - HK`, detected after key lock, before WAL append) | stays active, untouched |
| Residual split-placement `ValueTooLarge` | **finished** (aborted, rolled back) |

The 1978-byte bound is not an unconditional success guarantee in
mixed workloads: a value <= 1978 always passes the per-operation
limit, but if a larger value was previously admitted under that
limit, split placement can still fail (counterexample in
design/02 section 6). With only <= 1978-byte values ever written,
placement always succeeds.
| `TxAborted`, `BufferFull`, `Io`, `Corrupt`, `DbClosed` | **finished** |

Validation order for key arguments: empty key ⇒
`InvalidArgument`; then length > 1024 ⇒ `KeyTooLarge`; the same
order applies to `get`/`delete_` keys and to non-empty scan
bounds. After shutdown begins, every `Tx` operation returns
`DbClosed`, taking precedence over `TxNotActive` for an
already-finished transaction.

Usage example (must compile and run as written under
`build.sh`'s unproved build, and is included in the README;
plain rattle, so `main` is `#[unconfined]` — a proved caller
instead carries the claim clauses above):

```rust
use std::algebra::Element;
use std::marker::Brand;
use jomodb::{Db, DbAlgebra, Error, Options};

#[unconfined]
fn main() -> jomodb::Result<()> {
    // Verified callers instantiate Brand from this
    // element (with_elem wrapper, as the CLI does) and
    // the element ghost part to initial_part; one brand
    // per instance, including reopen and failed-open
    // retry.
    let db = Db::<Brand>::open(
        "/tmp/example.db",
        Options::default(),
        Element::<DbAlgebra>::new(),
    )?;
    let mut tx = db.begin()?;
    tx.put("apple", b"red")?;
    tx.put("banana", b"yellow")?;
    tx.commit()?;

    let mut tx = db.begin()?;
    let v = tx.get("apple")?;
    assert_eq!(v, b"red");
    match tx.get("cherry") {
        Err(e) if e.error == Error::NotFound => { /* tx continues */ }
        other => { other?; }
    }
    let entries = tx.scan_range("a", "c")?;
    assert_eq!(entries.len(), 2);
    tx.rollback()?;

    db.shutdown()
}
```

## 2. REPL (`jomodb-cli`)

Invocation: `jomodb-cli <dbfile>`. Wrong argument count prints
`usage: jomodb-cli <dbfile>` to stderr and exits 1. The banner's
created/recovered word is decided by checking, **before** `Db::open`,
whether the DB file exists (the API does not report it): existed ⇒
`(recovered)`, absent ⇒ `(created)`. (If another process creates
the file between the check and the open, the banner may say
"created" for a recovered database — accepted, as in the
original; multi-process access is out of scope.) Open failure
prints to stderr
`jomodb-cli: cannot open '<path>': [<ErrorName>] <message>` and
exits 1. On success:

```
JomoDB REPL — opened <path> (created|recovered)
```

At most one `Db` and one `Tx` active at a time; single-threaded.
The CLI defines the brand use: `main` creates one
`Element<DbAlgebra>`, `with_elem` instantiates
`std::marker::Brand`'s `DbBrand` ghost from that element,
and generic `run_cli<B: DbBrand>` opens `Db::<B>` once per
process.
Plain line-buffered stdin (no line editing), so scripted input
over a pipe works identically. The prompt `jomodb> ` is printed
before each read **unless `--no-prompt` is given** (the
original printed it only when stdin was a terminal;
`is_terminal` has no claimed form, so prompt suppression moved
to an argv flag in `design/07-io-claims.md` Phase 3 — usage
`jomodb-cli [--no-prompt] <dbfile>`), and stdout is flushed
before each read either way, so scripted drivers see each
response before the loop blocks. A database path that cannot
satisfy the open precondition (NUL byte, or too long with the
`.rebuild` suffix) is refused before opening with
`jomodb-cli: cannot open '<path>': [InvalidArgument] invalid
argument` on stderr and exit 1. A trailing `\r` is stripped (CRLF
scripts). Blank lines are ignored. On `quit`/`exit` or EOF: roll
back any active transaction, shut the Db down, print `bye`, exit
0. Values are printed as raw bytes (a non-UTF-8 value written via
the library prints as-is, as in the original).

Commands (one per line; tokens split on space/tab; for `put`,
everything after the key token is the value verbatim, spaces
included, possibly empty):

| Command | Effect / exact output |
|---|---|
| `begin` | start a transaction, print `ok`; if one is active: `error: transaction already active` |
| `put <key> <value...>` | `tx.put(key, value)`, print `ok`; missing key: `error: usage: put <key> <value...>` |
| `get <key>` | print the value, or `(not found)`; missing key: `error: usage: get <key>`; extra tokens ignored |
| `del <key>` | print `ok`, or `(not found)`; missing key: `error: usage: del <key>`; extra tokens ignored |
| `scan [start [end]]` | one `key = value` line per entry, then `(<N> entries)`; no bounds = everything, one bound = to the end; extra tokens ignored |
| `commit` | `tx.commit()`, print `ok` |
| `rollback` | `tx.rollback()`, print `ok` |
| `help` | print the command list (below) |
| `quit` / `exit` | roll back any active tx, shut down, print `bye` |

Behaviour rules (parity with the original `src/cli/main.cpp`,
which is normative for wording):

- Data commands (`put`/`get`/`del`/`scan`) and `commit`/`rollback`
  without an active transaction print
  `error: no active transaction (use 'begin')` and do not
  implicitly start one.
- Unknown command: `error: unknown command '<cmd>'`.
- Library errors print `[<ErrorName>] <message>` with the exact
  messages: `NotFound` → `not found` (but `get`/`del` special-case
  it as `(not found)`), `TxAborted` → `transaction aborted and
  rolled back`, `TxNotActive` → `transaction is not active`,
  `DbClosed` → `database is closed`, `InvalidArgument` →
  `invalid argument`, `KeyTooLarge` → `key too large`,
  `ValueTooLarge` → `value too large`, `BufferFull` →
  `buffer pool full; transaction aborted and rolled back`, `Io` →
  `I/O error`, `Corrupt` → `database is corrupt`.
- After a Tx-operation error, the REPL drops the transaction iff
  the error finishes it (section 1.1 liveness table); validation
  errors and `NotFound` keep it active. `commit`/`rollback` drop
  the handle either way.
- `help` output, verbatim:

```
commands:
  begin              start a transaction
  put <key> <value>  insert or overwrite an entry (the value may contain spaces)
  get <key>          print an entry's value
  del <key>          delete an entry
  scan [start] [end] list entries with start <= key < end
  commit             commit the active transaction
  rollback           roll back the active transaction
  help               print this list
  quit               roll back any active transaction and exit
```

Acceptance session (must run verbatim against a fresh database;
prompt shown as in an interactive session — the transcript
test passes `--no-prompt` and expects the same session with
the prompts absent):

```
$ jomodb-cli /tmp/fruit.db
JomoDB REPL — opened /tmp/fruit.db (created)
jomodb> begin
ok
jomodb> put apple red
ok
jomodb> put banana yellow
ok
jomodb> put cherry dark red
ok
jomodb> get apple
red
jomodb> scan a c
apple = red
banana = yellow
(2 entries)
jomodb> commit
ok
jomodb> begin
ok
jomodb> del banana
ok
jomodb> scan
apple = red
cherry = dark red
(2 entries)
jomodb> rollback
ok
jomodb> begin
ok
jomodb> get banana
yellow
jomodb> commit
ok
jomodb> quit
bye
```

Further acceptance behaviour: a second invocation on the same file
shows committed data (persistence across processes); killing the
client mid-transaction (`kill -9` between `put` and `commit`)
followed by a restart shows the uncommitted change absent and
previously committed data intact (end-to-end WAL recovery smoke
test, driven by the shell harness in `05-build-and-test.md`).

## 3. What the API does not provide

Same omissions as the original, deliberately: no async API, no
iterator/cursor that holds latches across calls, no batch/multi-key
atomic operation beyond a transaction, no secondary indexes, no
statistics/introspection API, no configuration beyond
`Options::frame_count`. Additions require a design change here
first, not just code.
