#!/bin/sh
# Build the two binary crates (jomodb-cli, jomodb-test-helper),
# each linking the jomodb library crate in. Plain rattle with
# contracts, proofs not discharged: --unproved -O3
# (design/05-build-and-test.md section 2).
#
# Environment:
#   RATTLE_HOME     rattle tree root (default /home/ryo/work/rattle/rattle)
#   RATTLE          compiler path   (default $RATTLE_HOME/build/rattle)
#   RATTLE_LIBRARY  std crates dir  (default $RATTLE_HOME/library)
set -eu

cd "$(dirname "$0")"

RATTLE_HOME="${RATTLE_HOME:-/home/ryo/work/rattle/rattle}"
RATTLE="${RATTLE:-$RATTLE_HOME/build/rattle}"
RATTLE_LIBRARY="${RATTLE_LIBRARY:-$RATTLE_HOME/library}"

if [ ! -x "$RATTLE" ]; then
    echo "build.sh: rattle compiler not executable: $RATTLE" >&2
    echo "build.sh: set RATTLE_HOME or RATTLE to your rattle tree" >&2
    exit 1
fi

L="$RATTLE_LIBRARY"
mkdir -p target

build_bin() {
    name="$1"   # crate name, e.g. jomodb_cli
    root="$2"   # crate root .rt
    out="$3"    # output path
    "$RATTLE" build --unproved -O3 \
        --library-crates core,os,access,global,heap,alloc,std \
        --crate-name "$name" --output "$out" \
        "core=$L/core/src/lib.rt" \
        "os=$L/os/src/lib.rt,core" \
        "access=$L/access/src/lib.rt,os,core" \
        "global=$L/global/src/lib.rt,core" \
        "heap=$L/heap/src/lib.rt,access,os,core" \
        "alloc=$L/alloc/src/lib.rt,global,core" \
        "std=$L/std/src/lib.rt,access,alloc,global,heap,os,core" \
        "jomodb=crates/jomodb/src/lib.rt,std,core" \
        "$name=$root,jomodb,std,core"
    echo "built $out"
}

build_bin jomodb_cli crates/jomodb-cli/src/main.rt target/jomodb-cli

# Test helper: in-crate binary root (design/10 section
# 7.3), crate name jomodb, no separate library link.
"$RATTLE" build --unproved -O3 \
    --library-crates core,os,access,global,heap,alloc,std \
    --crate-name jomodb --output target/jomodb-test-helper \
    "core=$L/core/src/lib.rt" \
    "os=$L/os/src/lib.rt,core" \
    "access=$L/access/src/lib.rt,os,core" \
    "global=$L/global/src/lib.rt,core" \
    "heap=$L/heap/src/lib.rt,access,os,core" \
    "alloc=$L/alloc/src/lib.rt,global,core" \
    "std=$L/std/src/lib.rt,access,alloc,global,heap,os,core" \
    "jomodb=crates/jomodb/src/test_helper.rt,std,core"
echo "built target/jomodb-test-helper"
