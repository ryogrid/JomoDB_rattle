#!/bin/sh
# Test driver (design/05-build-and-test.md section 4). Phase 0/1:
# unit suite via jomodb-test-helper. Later phases add REPL
# transcript, crash, stress and compat suites here.
set -eu

cd "$(dirname "$0")/.."

if [ ! -x target/jomodb-test-helper ]; then
    ./build.sh
fi

echo "== unit =="
./target/jomodb-test-helper unit all
echo "all suites passed"
