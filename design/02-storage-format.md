# 02. Storage Format

## 1. Byte-compatibility commitment (decision D1)

The rattle port writes **exactly the same bytes** as the C++
implementation, in both files, for the same logical operations
(modulo page-allocation order under concurrency, which is
nondeterministic in both). Concretely:

- A database created by either implementation can be opened,
  recovered, read, written, and shut down by the other.
- The meta page magic (`JomoDB01`), format version (1), page size
  (4096), all field offsets, the WAL record encoding, and the
  CRC-32C parameters are unchanged.
- The one field that may legitimately differ is the meta page's
  "created-with version": the port writes its own library version
  there, as the original writes its. Readers ignore it except as
  information, in both implementations.

This document restates the format completely so the port can be
implemented and reviewed without flipping back to the original
design 02/05; the original remains normative if a discrepancy is
ever found (and the discrepancy is then a bug in this document or
in the port, to be fixed).

All multi-byte integers are little-endian. Rattle code encodes and
decodes them explicitly (`u32::to_le_bytes` / `from_le_bytes` and
friends); no struct is ever transmuted to or from disk bytes, and no
alignment assumptions are made. All offsets and sizes are in bytes.

## 2. The two files

Given the path passed to `Db::open`, say `/data/mydb`:

| File | Path | Contents |
|---|---|---|
| DB file | `/data/mydb` | array of 4 KiB pages; page `n` at offset `n * 4096` |
| WAL file | `/data/mydb` + `.wal` | append-only write-ahead log |

`Db::open` behaviour:

- Neither exists: create both; initialize the DB file with a meta
  page and one empty leaf as the initial root; empty WAL. Sync the
  files and the containing directory so creation itself is durable.
- Both exist: open and run recovery
  (`03-concurrency-and-recovery.md` section 4), including the
  torn-page rebuild fallback.
- Exactly one exists: `Error::Corrupt`. (Deleting a database means
  deleting both files.)

Neither file is memory-mapped (rattle std has no mmap; the original
did not use it either). All access is positioned I/O via
`read_at`/`write_at`. The DB file grows by whole pages only, when
the allocator hands out a new PageID. The WAL grows by appends only
and is never truncated, so a WAL byte offset is a stable identifier
and is used as the record's LSN.

## 3. Meta page (page 0)

| Offset | Size | Field | Notes |
|---|---|---|---|
| 0 | 8 | magic | ASCII `JomoDB01` |
| 8 | 4 | format version | 1 |
| 12 | 4 | page size | 4096; must match the compiled-in constant |
| 16 | 8 | root page ID | current B-link tree root |
| 24 | 8 | page count | pages in DB file = next PageID to allocate |
| 32 | 8 | next transaction ID | informational; recovery also seeds from WAL |
| 40 | 8 | created-with version | library version that created the file |
| 48 | 4036 | reserved | zero |
| 4084 | 4 | checksum | CRC-32C of bytes [0, 4084) |
| 4088 | 8 | reserved | zero |

The meta page is rewritten when a page is allocated (page count
changes) and when the root page ID changes. It is not WAL-logged and
not cached in the buffer pool: read once at open, kept in memory
(`MetaState`), written directly with `write_at`. Its fields are
reconstructible or conservative after a crash:

- Effective page count at open is
  `max(meta.page_count, file_size / 4096)`. A DB file whose size is
  not a whole number of pages is `Error::Corrupt` (file geometry;
  does not trigger the rebuild fallback).
- A stale root ID still names a valid node whose high key and right
  link lead to the true root (B-link property); recovery does not
  repair it.
- A meta page that fails checksum/magic/version validation at open
  triggers the torn-page rebuild fallback (if the WAL certifies a
  state), as in the original.

## 4. Tree page layout (pages >= 1)

Slotted page, 4096 bytes:

```
 offset 0                          64        64+HK                 4096
   +--------------------------------+----------+---------------------+
   | page header (64 bytes)         | high key | slot array ->       |
   |                                |  bytes   |   (u16 offsets)     |
   +--------------------------------+----------+----------+----------+
                                                          | free space
   +-----------------------------------+------------------+----------+
   |                        <- cell contents (grow down)             |
   +----------------------------------------------------------------+
```

- Header: fixed 64 bytes (section 4.1).
- High key (fence key) at offset 64, length in header. Length 0 =
  no high key = rightmost node on its level. It changes only on
  split, which rewrites the whole page.
- Slot array: one u16 cell-content offset per cell, in key order,
  starting at `64 + high_key_len`, growing up.
- Cell contents grow down from 4096; header `content_start` is the
  lowest offset in use. Free space is the gap between slot-array end
  and `content_start`.
- Insert writes content at `content_start - cell_size`, inserts a
  slot, shifts slots. Delete removes the slot; content bytes become
  a hole (no immediate compaction). If an insert does not fit in the
  gap but live bytes would fit, compact in memory and retry. Splits
  rewrite both pages fully compacted.

### 4.1 Page header (64 bytes)

| Offset | Size | Field | Notes |
|---|---|---|---|
| 0 | 1 | page type | 1 = leaf, 2 = internal |
| 1 | 1 | flags | bit 0: initialized (always 1 in a written page) |
| 2 | 2 | level | 0 = leaf; internal counts up from 1 |
| 4 | 2 | cell count | number of slots |
| 6 | 2 | content start | lowest offset used by cell contents |
| 8 | 8 | page LSN | end offset of last WAL record that modified this page |
| 16 | 8 | right link | next node on same level; 0 = none |
| 24 | 2 | high key length | 0 = no high key |
| 26 | 2 | reserved | zero |
| 28 | 4 | checksum | CRC-32C of whole page with this field zeroed; verified on read |
| 32 | 32 | reserved | zero |

PageID 0 is the meta page and doubles as the null page ID in the
right-link field. Tree pages have PageID >= 1.

### 4.2 Leaf cell

| Size | Field |
|---|---|
| 2 | key length K (1..1024) |
| 2 | value length V (0..4025) |
| K | key bytes (UTF-8) |
| V | value bytes |

Cell size = `4 + K + V`.

### 4.3 Internal cell

| Size | Field |
|---|---|
| 2 | key length K (1..1024) |
| 8 | child PageID |
| K | separator key bytes |

Cell size = `10 + K`. An internal node with `n` separator cells has
`n + 1` children: cell `i` (slots 1..n) stores the separator that is
the lower bound of child `i + 1`. The leftmost child is a
pseudo-cell with K = 0 (10 bytes: `2 + 8`), always slot 0, never
binary-searched as a separator.

## 5. Key comparison and validation

Keys compare as raw byte strings (lexicographic, unsigned). For
UTF-8 this equals code-point order. No normalization. At the API,
keys are `&str`, so UTF-8 well-formedness is guaranteed by the type
— a small ergonomic improvement over the C++ `string_view` API,
which had to validate at runtime. The empty key is still rejected
with `Error::InvalidArgument`; keys over 1024 bytes with
`Error::KeyTooLarge`. Scan bounds follow the original: empty start
= from the first key, empty end = unbounded above; bounds are also
`&str` (empty string is the sentinel, as in the original). Keys read
from disk are handled as byte strings internally and converted to
`String` only at the API boundary; a non-UTF-8 key found on disk
(only possible via corruption that also passed CRC, i.e. not
expected) surfaces as `Error::Corrupt`.

## 6. Size limits — derivation

Constants: `PAGE_SIZE = 4096`, `HEADER_SIZE = 64`, `SLOT_SIZE = 2`,
`LEAF_CELL_OVERHEAD = 4`, `MAX_KEY_SIZE = 1024`.

A single leaf entry must fit in an otherwise empty leaf together
with the page's high key:

```
64 + HK + 2 + 4 + K + V <= 4096
V <= 4026 - K - HK
```

- Absolute ceiling: **4,025** bytes (K = 1, HK = 0).
- Per-operation limit: a `put` is legal iff `V <= 4026 - K - HK`
  for its target leaf; otherwise `Error::ValueTooLarge`. Values are
  never split across pages.
- Guaranteed capacity: **`MAX_VALUE_SIZE = 1978`**
  (worst case K = HK = 1024). A value <= 1978 bytes always passes
  the per-operation limit for any legal key in any leaf, and is
  accepted whenever every value ever written also stayed within
  1978 bytes (each such cell fits alone under any successor high
  key, so a split partition always exists). The guarantee is
  **weakened in mixed workloads** (H4): once a larger value has
  been admitted under the per-operation limit, a later
  <= 1978-byte put can still fail with the residual
  split-placement `ValueTooLarge` (transaction aborted), because
  no partition of the merged leaf sequence may exist.
  Counterexample: a rightmost leaf (HK = 0) holding key `"a"`
  with a 4,020-byte value (legal per-operation), then putting a
  1,024-byte key with a 1,978-byte value — the first cell cannot
  move under the second key as its high key, and the two cannot
  share a page, so no partition exists. The published API
  constant is 1978, as in the original; it is an admission bound,
  not an unconditional success guarantee once larger values
  exist. Recovery replay that hits this placement failure is
  treated as a torn page (rebuild trigger, design/03 section 5).

## 7. Page allocation

- PageIDs are handed out sequentially from `meta.page_count`; freed
  pages are never reused (no merge). The DB file grows monotonically,
  one page per split.
- Allocation: take the meta mutex, take `page_count` as the new
  PageID, increment, rewrite the meta page, release. The new page
  is installed in the buffer pool via **`fetch_new`** — a
  zero-formatted frame claimed in the page table without a disk
  read (the page does not exist on disk yet, and a zero page would
  fail checksum on the normal fetch path) — and becomes durable
  via normal write-back. Allocation is off the hot path (splits
  only).
- A crash between meta write and first write of the new page can
  leave the page missing (short file), zero, or torn — and it may
  already be reachable (meta root after root installation, a
  right link, a separator). Root installation therefore writes
  back and syncs the new root page **before** persisting the meta
  page that names it. For other split pages, a short read,
  checksum failure or structural validation failure at open is
  classified `Error::Corrupt` and triggers the WAL rebuild
  (design/03 section 5), so committed state stays recoverable
  instead of the open failing permanently.

## 8. WAL record format

All integers little-endian. Each record:

| Offset | Size | Field | Notes |
|---|---|---|---|
| 0 | 4 | total length | whole record incl. this field and CRC |
| 4 | 1 | record type | 1 = Update, 2 = Commit, 3 = Abort, 4 = Checkpoint |
| 5 | 8 | transaction ID | 0 for Checkpoint |
| 13 | 8 | prev LSN | this tx's previous record LSN; 0 = none |
| 21 | … | body | below |
| len-4 | 4 | CRC-32C | over all preceding bytes of the record |

Update body (one key operation):

| Size | Field |
|---|---|
| 2 | key length K (1..1024) |
| K | key bytes |
| 1 | before-image kind (0 = did not exist, 1 = existed) |
| 2 + n | before value length + bytes (only if kind = 1) |
| 1 | after-image kind (0 = deleted, 1 = set) |
| 2 + n | after value length + bytes (only if kind = 1) |

`put` records before = old state, after = new value. `delete_`
records before = old state, after = deleted. Commit and Abort
bodies are empty. There is no Begin record; a read-only transaction
writes nothing to the WAL.

Checkpoint body: one u64, the recovery-point LSN, equal to the
Checkpoint record's own LSN (shutdown appends it immediately after
syncing the DB file). Written only by `Db::shutdown`, after the
flush it certifies — ordering is the correctness point; see
`03-concurrency-and-recovery.md` sections 3–4.

Maximum record size is 9,107 bytes (21 header + 2 + 1024 key +
1 + 2 + 4025 before-image + 1 + 2 + 4025 after-image + 4 CRC),
well under the 256 KiB append buffer; the log manager still handles
the oversized-record path for completeness, as the original does
(`03-concurrency-and-recovery.md` section 3).

Decoding is defensive: a record whose total length is implausible
(< minimum record size, or running past the file size) or whose CRC
fails marks the torn tail; scanning stops there and everything from
that offset on is ignored (and later overwritten by new appends
starting at `valid_log_end`). Length arithmetic is checked; overflow
is treated as torn tail, never a panic.

## 9. CRC-32C

Castagnoli polynomial (reflected, `0x82F63B78`), initial value
`0xFFFFFFFF`, final XOR `0xFFFFFFFF` — the standard CRC-32C as used
by the original for page checksums, the meta checksum, and WAL
record CRCs. Implemented in software with a 256-entry table (decision D5); no
hardware intrinsic, no FFI. The table is generated at compile
time if plain rattle's const evaluation accepts the generating
loop (verified in Phase 1); otherwise the generated table is
checked in as a literal with a generation note — the values, not
the mechanism, are the contract. The implementation is verified against known
vectors (e.g. CRC-32C of `"123456789"` = `0xE3069283`) and, for byte
compatibility, against pages/WAL produced by the C++ build in the
cross-implementation test (`05-build-and-test.md` section 4).
