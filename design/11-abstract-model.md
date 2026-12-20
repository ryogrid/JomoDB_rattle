# 11. Abstract model theorems (section-5 proof program, Phase 3)

The model is `crates/jomodb/specs/Abstract.antt`; the theorems
are `crates/jomodb/proofs/Abstract.antt`. This note records
what is proved, over what model, and where the informal
bridge to the code sits. It is the Phase 3 counterpart of
the abstract trace model of `08-repeatable-read.md`
section 2.2: machine-checked induction over an abstract
model whose step correspondence to real execution is
documented, not contracted.

## 1. The model

- **Keys/values** are byte strings (`List ℕ`), ordered by
  the Phase 1 `LexLt`/`LexLe` (`specs/Bytes.antt`, total
  order proved in `proofs/Bytes.antt`); `key_eq`/`key_lt`
  are the decidable forms, proved to decide equality and
  `LexLt`. Content is an abstract map
  `AbsKey → Option AbsVal`; applying an image
  (`apply_image`) installs `Some v` or removes the key.
- **Tree** (`AbsTree`): the leaf chain plus the root
  separator level. A leaf (`AbsLeaf`) is its cells in key
  order and its high key (`None` = rightmost, design/02
  section 4). `seps` is the separator sequence locate
  descends by, defined as the high keys of all but the
  last leaf. `LeavesOk` is the whole-tree invariant: at
  least one leaf, each leaf's cells strictly ascending,
  each non-rightmost leaf's high key strictly above its
  cells and at or below every later leaf's cells (the
  separator is the right sibling's lower bound, design/02
  section 4.3), rightmost leaf high key `None`.
  `locate_leaf` moves right while the high key is at or
  below the search key (the B-link move-right rule).
  Insert/erase act in the located leaf; `split_leaves`
  splits the located leaf after `n` cells, the separator
  being the first moved key, and posts it to the root
  level; `root_split` is the height-1-to-2 installation
  with the one separator. Scan is filtering the flattened
  leaf chain by inclusive-lo / exclusive-hi bounds
  (`None` = unbounded, the API's empty-string sentinels).
- **Write set / rollback** (`AbsWrite`, `rollback_abs`):
  one entry per operation in operation order, duplicates
  included as in `tx.rt`; rollback applies before-images
  in reverse order. `WritesChain` is the hypothesis that
  before-images chain accurately from a base content
  (what reading the before-image under the X lock gives,
  design/03 section 3).
- **WAL / recovery** (`AbsEv`): the valid-prefix event
  list — Update (tx, key, before/after images), Commit,
  Abort, Checkpoint. The torn tail is absent by
  construction; that the event list is the longest valid
  prefix of the file is the Phase 1 analysis vocabulary
  (`specs/Recovery.antt`), and the committed set is tied
  to it: `committed_txs` membership is `HasCommitAbs`,
  which is `HasKind 2` over the `WalRec` view of the
  events (`committed_txs_mem`, `mem_committed_txs`,
  `has_commit_walrec`, `walrec_has_commit`). Redo applies
  committed after-images in log order; per-key undo
  restores, for each key with no committed writer in the
  segment, the first Update's before-image (design/03
  section 4); rebuild replays committed after-images over
  a fresh file with no undo (section 5).

## 2. Theorems

Tree and scan:

- `flatten_sorted`, `flatten_no_dup`: a `LeavesOk` tree
  flattens to strictly ascending, duplicate-free entries.
- `locate_range`, `locate_complete`: locate lands in a
  leaf of the tree with the key below its high key (or
  rightmost), and a key present anywhere in the tree is
  present in the located leaf (move-right cannot
  overshoot).
- `insert_leaves_ok`, `erase_leaves_ok`, `tree_insert_ok`,
  `tree_erase_ok`: insert/erase preserve the invariant
  and the separator sequence, and content becomes exactly
  the old content with the key's image replaced/removed.
- `split_leaves_ok`, `tree_split_ok`, `root_split_ok`:
  split and root split preserve the invariant, flatten to
  exactly the same entries, grow the separator count by
  exactly one, and the new separator is present in `seps`
  (root split: `seps = [separator]`).
- `scan_tree_complete`, `scan_tree_sound`,
  `scan_tree_sorted`, `scan_tree_empty_of_bounds`: scan
  returns exactly the in-bounds entries of the tree, in
  strictly ascending duplicate-free order, and is empty
  when `hi ≤ lo`.

Rollback (content level):

- `rollback_first_before`: every write-set key ends at
  its first before-image — inserted key removed
  (`rollback_inserted_removed`), deleted key revived with
  its original value (`rollback_deleted_revived`), updated
  key restored; duplicate writes of a key are handled by
  reverse order. `rollback_other`: keys outside the write
  set are unchanged.
- `rollback_split`, `pending_undo_resume`: undoing a
  suffix and later resuming with the retained prefix
  equals undoing the whole write set — the abstract
  content of the pending-undo / dropped-`Tx` / shutdown
  force-abort paths, which differ in when the retained
  prefix is undone, not in what it restores.
- `rollback_restores_base`: with `WritesChain`, rollback
  of the applied writes restores the base content at
  every key.

Recovery (Theorem B and redo):

- `redo_at`: redo leaves, per key, the last committed
  after-image or the starting content.
  `redo_idempotent`: redoing again changes nothing.
- `recover_target`: recovery of a segment over any
  durable starting content leaves exactly the target
  content — last committed after-image if a committed
  transaction wrote the key in the segment, else the
  first before-image if anyone wrote it, else the durable
  content. No hypothesis on the starting content: stolen
  uncommitted pages and missing committed pages are both
  corrected, per key. `recover_idempotent`: crash during
  recovery is safe.
- `rebuild_committed`: rebuild of a log is exactly its
  committed content (last committed after-image per key,
  absent otherwise).
- `recover_from_checkpoint`, `theorem_b_both_paths`:
  recovery from a checkpoint (durable content = committed
  content of the pre-checkpoint prefix) and rebuild of
  the whole log agree on the committed content of the
  whole log, under two stated hypotheses:
  `NoSpanCommit` (no transaction spans the checkpoint —
  in the code a checkpoint is written only at shutdown
  with no active transaction) and `FirstBeforeAccurate`
  (the first before-image of a key in the segment, where
  no committed segment writer touched it, is the
  committed content at the checkpoint — the first writer
  read it under its X lock).

## 3. Boundary

What is **not** proved here, by construction:

- **Model-to-code correspondence.** No contract ties a
  real execution to an abstract operation: that
  `tree.rt` insert/erase/split/scan, `tx.rt` rollback and
  `recovery.rt` realise these operations on the abstract
  content is inspection + tests. Connecting the abstract
  map to cell bytes is Phase 4 (design/10). In
  particular the provenance-level rollback facts of
  design/09 and the content-level facts above are about
  different state until Phase 4 identifies them.
- **Internal levels below the root**, page IDs, right
  links as pointers, latches, buffer pool, page byte
  layout and capacity: abstracted away. A split's
  capacity trigger is abstracted to `0 < n < cell count`;
  separator posting to a non-root parent has the same
  abstract shape as posting to the root level kept here.
- **Durability ordering** (WAL rule, root-installation
  sync order, checkpoint certification): content theorems
  only; the IO-claim boundary of design/07 section 6
  stands.
- **Before-image accuracy and checkpoint quiescence**
  enter as the hypotheses `WritesChain`,
  `FirstBeforeAccurate` and `NoSpanCommit`, not as proved
  facts about the code. `recover_target` itself needs no
  hypothesis on the durable starting content.
- Phantoms, lock behaviour and repeatable read are
  design/08–09 territory; the scan theorem here is about
  a single abstract tree state, not concurrent scans.
