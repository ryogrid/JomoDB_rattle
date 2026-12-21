#!/bin/sh
# Test driver (design/05-build-and-test.md section 4): unit,
# REPL transcript, crash harness, concurrency stress, and
# cross-implementation compat (skipped if C++ tree unavailable).
# Env: CRASH_ITERATIONS (default 10), STRESS_THREADS (4),
#      STRESS_OPS (200), SKIP_COMPAT=1 to skip compat suite.
set -eu

cd "$(dirname "$0")/.."

if [ ! -x target/jomodb-test-helper ] || [ ! -x target/jomodb-cli ]; then
    ./build.sh
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "== sealing audit =="
./tests/sealing-audit.sh

echo "== unit =="
./target/jomodb-test-helper unit all

echo "== repl =="
./tests/repl.sh

echo "== crash =="
./tests/crash.sh "${CRASH_ITERATIONS:-10}"

echo "== stress =="
timeout 300 ./target/jomodb-test-helper stress "$TMP/stress.db" \
    "${STRESS_THREADS:-4}" "${STRESS_OPS:-200}"

if [ "${SKIP_COMPAT:-0}" != "1" ]; then
    echo "== compat =="
    ./tests/compat.sh
fi

echo "all suites passed"
