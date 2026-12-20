#!/bin/sh
# REPL transcript tests (design/05 section 3.4, design/04 section 2).
# Usage: tests/repl.sh [cli-binary]
set -eu
cd "$(dirname "$0")/.."
CLI="${1:-target/jomodb-cli}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "repl: FAIL: $1" >&2; exit 1; }

# --- acceptance session, verbatim (prompts suppressed by --no-prompt;
# is_terminal has no claimed form, design/07 Phase 3) ---
DB="$TMP/fruit.db"
cat > "$TMP/in.txt" <<'EOF'
begin
put apple red
put banana yellow
put cherry dark red
get apple
scan a c
commit
begin
del banana
scan
rollback
begin
get banana
commit
quit
EOF
cat > "$TMP/expect.txt" <<EOF
JomoDB REPL — opened $DB (created)
ok
ok
ok
ok
red
apple = red
banana = yellow
(2 entries)
ok
ok
ok
apple = red
cherry = dark red
(2 entries)
ok
ok
yellow
ok
bye
EOF
"$CLI" --no-prompt "$DB" < "$TMP/in.txt" > "$TMP/out.txt"
diff -u "$TMP/expect.txt" "$TMP/out.txt" || fail "acceptance session"

# --- persistence + recovered banner + EOF rollback ---
printf 'begin\nput plum purple\n' | "$CLI" --no-prompt "$DB" > "$TMP/out2.txt"
grep -q "(recovered)" "$TMP/out2.txt" || fail "recovered banner"
grep -q "^bye$" "$TMP/out2.txt" || fail "EOF bye"
printf 'begin\nget plum\nget apple\ncommit\nquit\n' | "$CLI" --no-prompt "$DB" > "$TMP/out3.txt"
grep -q "^(not found)$" "$TMP/out3.txt" || fail "EOF rollback discards put"
grep -q "^red$" "$TMP/out3.txt" || fail "committed data persists"

# --- error paths ---
DB2="$TMP/err.db"
cat > "$TMP/err-in.txt" <<'EOF'
put a b
get a
del a
scan
commit
rollback
bogus
begin
begin
put
get
del
get missing extra
del missing extra
put k v with spaces
get k extra tokens ignored
scan z a
help
rollback
quit
EOF
"$CLI" --no-prompt "$DB2" < "$TMP/err-in.txt" > "$TMP/err-out.txt"
for line in \
  "error: no active transaction (use 'begin')" \
  "error: unknown command 'bogus'" \
  "error: transaction already active" \
  "error: usage: put <key> <value...>" \
  "error: usage: get <key>" \
  "error: usage: del <key>" \
  "(not found)" \
  "v with spaces" \
  "(0 entries)" \
  "commands:" \
  "  quit               roll back any active transaction and exit" \
  "bye" ; do
  grep -qF "$line" "$TMP/err-out.txt" || fail "error path missing: $line"
done

# --- CRLF script + blank lines + exit alias ---
printf '\r\nbegin\r\nput crlf yes\r\ncommit\r\nexit\r\n' | "$CLI" --no-prompt "$DB2" > "$TMP/crlf.txt"
grep -q "^ok$" "$TMP/crlf.txt" || fail "CRLF handling"
grep -q "^bye$" "$TMP/crlf.txt" || fail "exit alias"

# --- validation error keeps tx active ---
LONG="$(printf 'k%.0s' $(seq 1 1025))"
printf 'begin\nput %s v\nget %s\nput ok fine\ncommit\nbegin\nget ok\ncommit\nquit\n' \
  "$LONG" "$LONG" | "$CLI" --no-prompt "$DB2" > "$TMP/val.txt"
grep -qF "[KeyTooLarge] key too large" "$TMP/val.txt" || fail "KeyTooLarge message"
grep -q "^fine$" "$TMP/val.txt" || fail "tx survives validation error"

# --- usage / open failure exit codes ---
if "$CLI" > /dev/null 2> "$TMP/usage.txt"; then fail "usage exit code"; fi
grep -qF "usage: jomodb-cli [--no-prompt] <dbfile>" "$TMP/usage.txt" || fail "usage text"
if "$CLI" a b > /dev/null 2>&1; then fail "usage exit code (2 args)"; fi
if "$CLI" "$DB2" --no-prompt > /dev/null 2>&1; then
  fail "usage exit code (flag after dbfile)"
fi
# prompt is printed by default
printf 'quit\n' | "$CLI" "$DB2" > "$TMP/prompt.txt"
grep -q "jomodb> bye" "$TMP/prompt.txt" || fail "default prompt"
# a path that cannot satisfy IsDbPath (too long) is refused up front
LONGPATH="$TMP/$(printf 'p%.0s' $(seq 1 5000)).db"
if "$CLI" --no-prompt "$LONGPATH" < /dev/null > /dev/null 2> "$TMP/longpath.txt"; then
  fail "long path exit code"
fi
grep -qF "[InvalidArgument] invalid argument" "$TMP/longpath.txt" \
  || fail "long path message"
# exactly one file present => Corrupt open failure
DB3="$TMP/one.db"
printf 'begin\nput a b\ncommit\nquit\n' | "$CLI" --no-prompt "$DB3" > /dev/null
rm "$DB3.wal"
if "$CLI" --no-prompt "$DB3" < /dev/null > /dev/null 2> "$TMP/openfail.txt"; then
  fail "open failure exit code"
fi
grep -qF "jomodb-cli: cannot open '$DB3': [Corrupt] database is corrupt" \
  "$TMP/openfail.txt" || fail "open failure message"

echo "repl: ok"
