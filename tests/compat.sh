#!/bin/sh
# Cross-implementation byte compatibility (design/05 section 3.5, D1).
# Builds the original C++ jomodb-cli if cmake + sources are
# available; skips (exit 0, message) otherwise.
# Env: JOMODB_CPP_DIR (default ~/work/JomoDB), JOMODB_CLI, JOMODB_HELPER.
set -eu
cd "$(dirname "$0")/.."
CLI="${JOMODB_CLI:-target/jomodb-cli}"
HELPER="${JOMODB_HELPER:-target/jomodb-test-helper}"
CPP_DIR="${JOMODB_CPP_DIR:-$HOME/work/JomoDB}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "compat: FAIL: $1" >&2; exit 1; }

if [ ! -f "$CPP_DIR/CMakeLists.txt" ] || ! command -v cmake >/dev/null 2>&1; then
  echo "compat: skipped (C++ tree or cmake unavailable)"
  exit 0
fi
cmake -S "$CPP_DIR" -B "$TMP/cpp-build" -DCMAKE_BUILD_TYPE=Release \
  > "$TMP/cmake.log" 2>&1 || { cat "$TMP/cmake.log" >&2; fail "cmake configure"; }
cmake --build "$TMP/cpp-build" --target jomodb-cli -j 4 \
  > "$TMP/build.log" 2>&1 || { cat "$TMP/build.log" >&2; fail "cmake build"; }
CPP_CLI="$TMP/cpp-build/jomodb-cli"
[ -x "$CPP_CLI" ] || fail "C++ cli not produced"
echo "compat: C++ jomodb-cli built"

scan_all() { # $1=cli $2=db $3=optional flag (rattle CLI: --no-prompt)
  printf 'begin\nscan\ncommit\nquit\n' | "$1" ${3:-} "$2"
}

# 1. C++ creates, rattle reads + writes, C++ reads all.
DB="$TMP/cross1.db"
printf 'begin\nput apple red\nput banana yellow\ncommit\nquit\n' \
  | "$CPP_CLI" "$DB" > /dev/null
scan_all "$CLI" "$DB" --no-prompt > "$TMP/s1.txt"
grep -q "^apple = red$" "$TMP/s1.txt" || fail "rattle reads C++ data"
grep -q "^banana = yellow$" "$TMP/s1.txt" || fail "rattle reads C++ data (2)"
printf 'begin\nput cherry dark red\ndel banana\ncommit\nquit\n' \
  | "$CLI" --no-prompt "$DB" > /dev/null
scan_all "$CPP_CLI" "$DB" > "$TMP/s2.txt"
grep -q "^apple = red$" "$TMP/s2.txt" || fail "C++ reads rattle data"
grep -q "^cherry = dark red$" "$TMP/s2.txt" || fail "C++ reads rattle data (2)"
if grep -q "^banana" "$TMP/s2.txt"; then fail "C++ sees rattle delete"; fi
echo "compat: create/read/write both directions ok"

# 2. Larger seeded DB both directions (splits, many pages).
DB="$TMP/cross2.db"
"$HELPER" seed "$DB" 2000 > /dev/null
timeout 60 "$HELPER" verify "$DB" 2000 > /dev/null || fail "rattle seed verify"
scan_all "$CPP_CLI" "$DB" > "$TMP/s3.txt"
grep -q "^(2000 entries)$" "$TMP/s3.txt" || fail "C++ reads 2000 rattle entries"
grep -q "^k001999 = v001999$" "$TMP/s3.txt" || fail "C++ last entry"
DB="$TMP/cross3.db"
# Seed via C++ REPL in batches.
{
  echo begin
  i=0
  while [ "$i" -lt 500 ]; do
    printf 'put k%06d v%06d\n' "$i" "$i"
    i=$((i + 1))
  done
  echo commit
  echo quit
} | "$CPP_CLI" "$DB" > /dev/null
timeout 60 "$HELPER" verify "$DB" 500 > "$TMP/v3.log" 2>&1 \
  || { cat "$TMP/v3.log" >&2; fail "rattle verifies C++-seeded DB"; }
echo "compat: seeded DB both directions ok"

# 3. kill -9 writer cross-recovery: rattle write-loop killed,
#    C++ opens and scans a contiguous committed prefix.
DB="$TMP/cross4.db"
LOG="$TMP/cross4.log"
"$HELPER" write-loop "$DB" 100000 > "$LOG" 2>/dev/null &
PID=$!
sleep 0.3
kill -9 "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
LAST="$(tail -n 1 "$LOG" 2>/dev/null || true)"
case "$LAST" in ''|*[!0-9]*) MIN=0 ;; *) MIN=$((LAST + 1)) ;; esac
scan_all "$CPP_CLI" "$DB" > "$TMP/s4.txt" || fail "C++ recovers rattle crash DB"
COUNT="$(sed -n 's/^(\([0-9]*\) entries)$/\1/p' "$TMP/s4.txt")"
[ -n "$COUNT" ] || fail "C++ scan count parse"
[ "$COUNT" -ge "$MIN" ] || fail "C++ recovered $COUNT < committed $MIN"
echo "compat: C++ recovers rattle crash DB ($COUNT entries, min $MIN)"

# 4. Torn page in C++-written DB rebuilt by rattle.
DB="$TMP/cross5.db"
{
  echo begin
  i=0
  while [ "$i" -lt 500 ]; do
    printf 'put k%06d v%06d\n' "$i" "$i"
    i=$((i + 1))
  done
  echo commit
  echo quit
} | "$CPP_CLI" "$DB" > /dev/null
# Corrupt the root page (id from meta page offset 16): detected
# by open pre-checks even after a clean-shutdown checkpoint (a
# data leaf would only be found when read, per design torn-page
# detection limits).
ROOT_OFF="$(python3 -c "import struct,sys; d=open(sys.argv[1],'rb').read(24); print(struct.unpack('<Q', d[16:24])[0]*4096+100)" "$DB")"
printf '\377\377\377\377' | dd of="$DB" bs=1 seek="$ROOT_OFF" conv=notrunc 2>/dev/null
timeout 60 "$HELPER" verify "$DB" 500 > "$TMP/v5.log" 2>&1 \
  || { cat "$TMP/v5.log" >&2; fail "rattle rebuilds torn C++ DB"; }
echo "compat: rattle rebuilds torn C++ DB ok"
echo "compat: ok"
