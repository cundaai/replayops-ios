#!/bin/bash
# Builds and runs the crash-handler test on macOS (needs only the Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
clang -O1 -Wall -Wno-infinite-recursion -I Sources/ReplayOpsCrash/include \
  Tests/CrashHandler/crash_handler_test.c Sources/ReplayOpsCrash/crash.c -o "$out/test"
"$out/test" "$out/report.txt"
