#!/bin/sh
# Crash harness + torn-page rebuild (design/05 section 3.2).
# Usage: tests/crash.sh [iterations]
# Env: JOMODB_CLI, JOMODB_HELPER override binary paths.
set -eu
cd "$(dirname "$0")/.."
CLI="${JOMODB_CLI:-target/jomodb-cli}"
HELPER="${JOMODB_HELPER:-target/jomodb-test-helper}"
ITER="${1:-${CRASH_ITERATIONS:-10}}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "crash: FAIL: $1" >&2; exit 1; }

# --- kill -9 write-loop: committed prefix must survive ---
i=1
while [ "$i" -le "$ITER" ]; do
  DB="$TMP/crash$i.db"
  LOG="$TMP/crash$i.log"
  "$HELPER" write-loop "$DB" 100000 > "$LOG" 2> "$TMP/crash$i.err" &
  PID=$!
  # Random-ish delay 0.05..0.55s (portable: awk srand).
  DELAY="$(awk -v s="$i" 'BEGIN{srand(s*7919+13); printf "%.2f", 0.05+rand()*0.5}')"
  sleep "$DELAY"
  kill -9 "$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  # Last fully printed index = last committed the writer reported.
  LAST="$(tail -n 1 "$LOG" 2>/dev/null || true)"
  case "$LAST" in
    ''|*[!0-9]*) MIN=0 ;;
    *) MIN=$((LAST + 1)) ;;
  esac
  timeout 60 "$HELPER" verify "$DB" "$MIN" > "$TMP/verify$i.log" 2>&1 \
    || { cat "$TMP/verify$i.log" "$TMP/crash$i.err" >&2; fail "iteration $i verify (min $MIN)"; }
  i=$((i + 1))
done
echo "crash: write-loop kill -9 x$ITER ok"

# --- REPL kill -9 mid-transaction ---
DB="$TMP/replkill.db"
printf 'begin\nput keep yes\ncommit\nquit\n' | "$CLI" --no-prompt "$DB" > /dev/null
FIFO="$TMP/in.fifo"
mkfifo "$FIFO"
"$CLI" --no-prompt "$DB" < "$FIFO" > "$TMP/replkill.out" 2>&1 &
PID=$!
exec 3> "$FIFO"
printf 'begin\nput lost nope\n' >&3
sleep 0.5
kill -9 "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
exec 3>&-
printf 'begin\nget keep\nget lost\ncommit\nquit\n' | "$CLI" --no-prompt "$DB" > "$TMP/replkill2.out"
grep -q "^yes$" "$TMP/replkill2.out" || fail "REPL kill: committed lost"
grep -q "^(not found)$" "$TMP/replkill2.out" || fail "REPL kill: uncommitted visible"
echo "crash: REPL kill -9 ok"

# --- torn-page rebuild: corrupt data page, meta page, root page ---
for WHAT in data meta root; do
  DB="$TMP/torn-$WHAT.db"
  # seed-drop: no checkpoint, so recovery replays from offset 0
  # and redo reads the corrupted page (rebuild trigger); meta/root
  # corruption is detected by the open pre-checks either way.
  "$HELPER" seed-drop "$DB" 500 > /dev/null
  SIZE="$(wc -c < "$DB")"
  case "$WHAT" in
    meta) OFF=100 ;;
    root) OFF="$(python3 -c "import struct,sys; d=open(sys.argv[1],'rb').read(24); print(struct.unpack('<Q', d[16:24])[0]*4096+100)" "$DB")" ;;
    data) OFF=$((SIZE - 100)) ;;
  esac
  printf '\377\377\377\377' | dd of="$DB" bs=1 seek="$OFF" conv=notrunc 2>/dev/null
  timeout 60 "$HELPER" verify "$DB" 500 > "$TMP/torn-$WHAT.log" 2>&1 \
    || { cat "$TMP/torn-$WHAT.log" >&2; fail "torn $WHAT rebuild"; }
  echo "crash: torn $WHAT page rebuild ok"
done

# --- rebuild gate: corrupt page + emptied WAL => Corrupt refusal ---
DB="$TMP/gate.db"
"$HELPER" seed "$DB" 100 > /dev/null
printf '\377\377\377\377' | dd of="$DB" bs=1 seek=4196 conv=notrunc 2>/dev/null
: > "$DB.wal"
timeout 60 "$HELPER" expect-open-fail "$DB" > "$TMP/gate.log" 2>&1 \
  || { cat "$TMP/gate.log" >&2; fail "rebuild gate"; }
echo "crash: rebuild gate ok"
echo "crash: ok"
