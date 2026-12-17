#!/bin/bash
# Swift Testing is bundled with current Command Line Tools as well as Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."

TEST_ARGS=(--disable-xctest)
TEST_DEVELOPER="$(xcode-select -p)/Library/Developer"
TEST_FRAMEWORKS="$TEST_DEVELOPER/Frameworks"
if [ -d "$TEST_FRAMEWORKS/Testing.framework" ]; then
  TEST_ARGS+=(-Xswiftc -F -Xswiftc "$TEST_FRAMEWORKS" -Xlinker -rpath -Xlinker "$TEST_FRAMEWORKS"
             -Xlinker -rpath -Xlinker "$TEST_DEVELOPER/usr/lib")
fi
# Tests never touch your real data folder. A home this script makes is removed when it exits;
# one you pass in through NOTELING_HOME is never removed.
if [ -z "${NOTELING_HOME:-}" ]; then
  OWN_HOME="$(mktemp -d "${TMPDIR:-/tmp}/noteling-tests.XXXXXX")"
  trap 'rm -rf "$OWN_HOME"' EXIT
  export NOTELING_HOME="$OWN_HOME"
fi
swift test "${TEST_ARGS[@]}" "$@"
