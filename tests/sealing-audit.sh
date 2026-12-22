#!/bin/sh
# Sealing audit (design/10-brand-token-redesign.md section
# 7.3): the public surface of the jomodb crate is exactly
# the export list in src/lib.rt; internal modules are
# pub(crate); no inject method is public. Checked by
# greps plus scratch crates: importing an internal path
# must fail to compile, importing the export list and
# opening a database must compile and run.
set -eu

cd "$(dirname "$0")/.."

fail() {
    echo "sealing audit FAILED: $1" >&2
    exit 1
}

# 1. lib.rt: no pub mod; pub use is exactly the export list.
if grep -q '^pub mod' crates/jomodb/src/lib.rt; then
    fail "pub mod in lib.rt"
fi
EXPORTS="$(grep '^pub use' crates/jomodb/src/lib.rt)"
EXPECTED='pub use brand::{DbAlgebra, DbBrand};
pub use db::{Db, Options};
pub use disk::is_db_path;
pub use error::{Error, ErrorState, OsError, Result};
pub use tree::Entry;
pub use tx::Tx;'
[ "$EXPORTS" = "$EXPECTED" ] || fail "export list drifted: $EXPORTS"

# 2. No public inject method anywhere in the library.
if grep -rn 'pub fn inject' crates/jomodb/src/; then
    fail "public inject method"
fi

# 3. Internal modules: no bare `pub` item outside the
#    exported types (Db/Options/Tx/Entry/Error family/
#    DbBrand/DbAlgebra/is_db_path) and lib constants.
#    Allowlist is by file+name; anything else must be
#    pub(crate).
for f in crates/jomodb/src/brand.rt \
         crates/jomodb/src/buffer_pool.rt \
         crates/jomodb/src/crc32c.rt \
         crates/jomodb/src/disk.rt \
         crates/jomodb/src/lock_manager.rt \
         crates/jomodb/src/log_manager.rt \
         crates/jomodb/src/log_record.rt \
         crates/jomodb/src/page.rt \
         crates/jomodb/src/rank.rt \
         crates/jomodb/src/recovery.rt \
         crates/jomodb/src/tree.rt; do
    # bare pub not followed by (crate), excluding the
    # exported Entry/is_db_path/DbBrand/DbAlgebra lines
    BAD="$(grep -nE '(^| )pub( |$)' "$f" \
        | grep -v 'pub(crate)' \
        | grep -vE 'pub (struct Entry|fn is_db_path|trait DbBrand|struct DbAlgebra)' \
        | grep -vE 'pub (key|value):' || true)"
    [ -z "$BAD" ] || fail "bare pub in $f: $BAD"
done


# 3b. Rank-token discipline (design/12 Phases B1-B3):
# every internal lock/wait acquisition goes through
# the rank helpers in rank.rt or an enter/exit pair
# around a KeyedMutex::with closure. No exception
# list: raw .lock()/.read()/.write()/.wait() sites
# outside rank.rt in production modules fail, except
# disk file-options builder calls (not locks).
RAW="$(grep -rnE '\.(lock|read|write|wait)\(' \
    crates/jomodb/src/brand.rt \
    crates/jomodb/src/buffer_pool.rt \
    crates/jomodb/src/db.rt \
    crates/jomodb/src/disk.rt \
    crates/jomodb/src/lock_manager.rt \
    crates/jomodb/src/log_manager.rt \
    crates/jomodb/src/recovery.rt \
    crates/jomodb/src/tree.rt \
    crates/jomodb/src/tx.rt \
    | grep -vE 'options\.(read|write)\(' || true)"
[ -z "$RAW" ] || fail "raw lock site outside rank discipline: $RAW"

# KeyedMutex::with sites are inside enter/exit pairs:
# disk auth meetings (counts match), brand agree (2),
# and brand registry/shape/master helpers (enter
# counts by rank are at least the .with sites that
# nest at that rank; exact counts are checked by the
# verified build's requires, this audit checks no
# .with site lacks a nearby enter by counting).
DISK_WITH="$(grep -c '\.with(' crates/jomodb/src/disk.rt)"
DISK_ENTER="$(grep -c 'enter(RANK_AUTH' crates/jomodb/src/disk.rt)"
[ "$DISK_WITH" = "$DISK_ENTER" ] \
    || fail "disk auth .with/enter count drift: $DISK_WITH/$DISK_ENTER"
for rank in AGREE REGISTRY SHAPE MASTER; do
    N="$(grep -c "enter(RANK_$rank" crates/jomodb/src/brand.rt || true)"
    [ "$N" -ge 1 ] || fail "brand enter(RANK_$rank) missing"
done

# Token mints: entry is the only mint. No boundary
# constructor or call anywhere; entry only at
# public-entry/Drop/test-driver/pre-publication
# sites, never in internal modules that must thread
# a caller token (brand, buffer_pool, lock_manager,
# log_manager, tree). Tx/db/recovery/test_helper
# entry sites state their justification in comments.
if grep -rn 'RankToken::boundary\|fn boundary' crates/jomodb/src/; then
    fail "boundary mint remains"
fi
if grep -rn 'RankToken::entry' \
    crates/jomodb/src/brand.rt \
    crates/jomodb/src/buffer_pool.rt \
    crates/jomodb/src/lock_manager.rt \
    crates/jomodb/src/log_manager.rt \
    crates/jomodb/src/tree.rt; then
    fail "entry mint at non-entry site"
fi

# BufferFull park: only tx.rt production code (token
# at TxState/frame rank across park_timeout, bounded
# exit, no wait-for edge; design/12 section 5).
if grep -rln 'park_timeout' crates/jomodb/src/ \
    | grep -v 'tx\.rt' | grep -v 'test_helper\.rt'; then
    fail "park_timeout outside tx.rt"
fi

# 4. Scratch crates against the built library surface.
RATTLE_HOME="${RATTLE_HOME:-/home/ryo/work/rattle/rattle}"
RATTLE="${RATTLE:-$RATTLE_HOME/build/rattle}"
RATTLE_LIBRARY="${RATTLE_LIBRARY:-$RATTLE_HOME/library}"
L="$RATTLE_LIBRARY"
[ -x "$RATTLE" ] || fail "rattle compiler not found: $RATTLE"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

build_scratch() {
    # $1 = root file, $2 = output; unproved: sealing is a
    # name-resolution property.
    "$RATTLE" build --unproved \
        --library-crates core,os,access,global,heap,alloc,std \
        --crate-name scratch --output "$2" \
        "core=$L/core/src/lib.rt" \
        "os=$L/os/src/lib.rt,core" \
        "access=$L/access/src/lib.rt,os,core" \
        "global=$L/global/src/lib.rt,core" \
        "heap=$L/heap/src/lib.rt,access,os,core" \
        "alloc=$L/alloc/src/lib.rt,global,core" \
        "std=$L/std/src/lib.rt,access,alloc,global,heap,os,core" \
        "jomodb=crates/jomodb/src/lib.rt,std,core" \
        "scratch=$1,jomodb,std,core"
}

# 4a. Each internal module path must be refused.
for m in brand buffer_pool crc32c db disk lock_manager \
         log_manager log_record page rank recovery tree tx; do
    cat > "$TMP/bad_$m.rt" <<EOF
#![targets("x86_64-linux")]
use jomodb::$m::*;
fn main() {}
EOF
    if build_scratch "$TMP/bad_$m.rt" "$TMP/bad_$m" \
            > "$TMP/bad_$m.log" 2>&1; then
        fail "internal module jomodb::$m is importable"
    fi
done

# 4b. Inject methods must be refused from outside.
cat > "$TMP/bad_inject.rt" <<'EOF'
#![targets("x86_64-linux")]
use std::algebra::Element;
use std::marker::Brand;
use jomodb::{Db, DbAlgebra, Options};
fn main() {
    let mut db = Db::<Brand>::open(
        "/tmp/sealing-audit-inject.db",
        Options::default(),
        Element::<DbAlgebra>::new(),
    )
    .unwrap();
    db.inject_wal_flush_failure(true);
}
EOF
if build_scratch "$TMP/bad_inject.rt" "$TMP/bad_inject" \
        > "$TMP/bad_inject.log" 2>&1; then
    fail "inject method is callable from outside"
fi

# 4c. The export list compiles and opens a database.
cat > "$TMP/good.rt" <<'EOF'
#![targets("x86_64-linux")]
use std::algebra::Element;
use std::marker::Brand;
use jomodb::{
    is_db_path, Db, DbAlgebra, DbBrand, Entry, Error,
    ErrorState, Options, OsError, Result, Tx,
    CREATED_WITH_VERSION, DEFAULT_FRAME_COUNT,
    MAX_KEY_SIZE, MAX_VALUE_SIZE, VERSION_MAJOR,
    VERSION_MINOR,
};
fn use_types<B: DbBrand>(
    _db: &Db<B>,
    _tx: &Tx<B>,
    _e: &Entry,
    _err: Error,
    _state: ErrorState,
    _os: OsError,
) -> Result<()> {
    Ok(())
}
fn main() {
    assert!(is_db_path("/tmp/sealing-audit.db"));
    assert!(VERSION_MAJOR == 0 && VERSION_MINOR == 1);
    assert!(CREATED_WITH_VERSION > 0);
    assert!(MAX_KEY_SIZE == 1024 && MAX_VALUE_SIZE == 1978);
    assert!(DEFAULT_FRAME_COUNT == 1024);
    let _ = std::fs::remove_file("/tmp/sealing-audit.db");
    let _ = std::fs::remove_file("/tmp/sealing-audit.db.wal");
    let mut db = Db::<Brand>::open(
        "/tmp/sealing-audit.db",
        Options::default(),
        Element::<DbAlgebra>::new(),
    )
    .unwrap();
    let mut tx = db.begin().unwrap();
    tx.put("k", b"v").unwrap();
    tx.commit().unwrap();
    db.shutdown();
    println!("sealing audit scratch ok");
}
EOF
build_scratch "$TMP/good.rt" "$TMP/good" \
    || fail "export-list scratch crate does not compile"
"$TMP/good" | grep -q 'sealing audit scratch ok' \
    || fail "export-list scratch crate does not run"

echo "sealing audit passed"
