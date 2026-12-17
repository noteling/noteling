#!/bin/bash
# Checks that scripts/test.sh removes the temporary NOTELING_HOME it made, keeps one you passed in,
# and returns the exit status of swift test. Runs test.sh against a stand-in `swift`; builds nothing.
# Usage: scripts/check-test-cleanup.sh
set -uo pipefail
cd "$(dirname "$0")/.."
TEST_SH="$PWD/scripts/test.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin" "$WORK/tmp"
# Stand-in swift: records the home it was given and whether it existed, then exits with $FAKE_RC.
cat > "$WORK/bin/swift" <<'EOF'
#!/bin/bash
printf '%s\n' "$NOTELING_HOME" > "$FAKE_LOG/home"
[ -d "$NOTELING_HOME" ] && echo yes > "$FAKE_LOG/existed"
printf '%s\n' "$*" > "$FAKE_LOG/args"
[ -n "${FAKE_SLEEP:-}" ] && sleep "$FAKE_SLEEP"
exit "${FAKE_RC:-0}"
EOF
chmod +x "$WORK/bin/swift"

# Someone else's earlier test home under the same TMPDIR: must survive every run.
mkdir "$WORK/tmp/noteling-tests.other" && echo keep > "$WORK/tmp/noteling-tests.other/keep.txt"

FAILS=0
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
pass() { echo "ok: $*"; }

# run <rc> [args...]: runs test.sh with no NOTELING_HOME; sets RC and LOG.
run() {
  local want_rc="$1"; shift
  LOG="$(mktemp -d "$WORK/log.XXXXXX")"
  env -u NOTELING_HOME PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp" FAKE_LOG="$LOG" FAKE_RC="$want_rc" \
    "$TEST_SH" "$@" >/dev/null 2>&1
  RC=$?
}

# 1. Own temp home, swift test passes: home existed during the run, is gone after, status 0.
run 0 --filter Foo
HOME1="$(cat "$LOG/home")"
[ "$RC" -eq 0 ] && pass "rc 0 kept" || fail "rc 0 became $RC"
[ "$(cat "$LOG/existed" 2>/dev/null)" = yes ] && pass "temp home existed during the run" || fail "temp home missing during the run"
case "$HOME1" in "$WORK/tmp/noteling-tests."*) pass "temp home made under TMPDIR";; *) fail "temp home not under TMPDIR: $HOME1";; esac
[ ! -e "$HOME1" ] && pass "own temp home removed after rc 0" || fail "own temp home left behind after rc 0: $HOME1"
grep -q -- '--filter Foo$' "$LOG/args" && pass "arguments passed on" || fail "arguments not passed on: $(cat "$LOG/args")"

# 2. Own temp home, swift test fails: its status comes back and the home is still removed.
run 3
HOME2="$(cat "$LOG/home")"
[ "$RC" -eq 3 ] && pass "rc 3 kept" || fail "rc 3 became $RC"
[ ! -e "$HOME2" ] && pass "own temp home removed after rc 3" || fail "own temp home left behind after rc 3: $HOME2"

# 3. A home passed in through NOTELING_HOME is used and never removed, whatever the status.
for rc in 0 4; do
  GIVEN="$(mktemp -d "$WORK/given.XXXXXX")"
  echo keep > "$GIVEN/keep.txt"
  LOG="$(mktemp -d "$WORK/log.XXXXXX")"
  PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp" FAKE_LOG="$LOG" FAKE_RC="$rc" NOTELING_HOME="$GIVEN" \
    "$TEST_SH" >/dev/null 2>&1
  RC=$?
  [ "$RC" -eq "$rc" ] && pass "rc $rc kept with a given home" || fail "rc $rc became $RC with a given home"
  [ "$(cat "$LOG/home")" = "$GIVEN" ] && pass "given home used" || fail "given home not used: $(cat "$LOG/home")"
  [ -f "$GIVEN/keep.txt" ] && pass "given home kept after rc $rc" || fail "given home removed after rc $rc: $GIVEN"
done

# 4. Only test.sh's own dirs are removed: the other home is untouched and nothing new is left.
[ -f "$WORK/tmp/noteling-tests.other/keep.txt" ] && pass "another test home under TMPDIR kept" || fail "another test home under TMPDIR removed"
LEFT="$(ls -A "$WORK/tmp")"
[ "$LEFT" = "noteling-tests.other" ] && pass "nothing new left under TMPDIR" || fail "under TMPDIR now: $LEFT"

if [ "$FAILS" -ne 0 ]; then echo "check-test-cleanup: $FAILS failed"; exit 1; fi
echo "check-test-cleanup: all passed"
