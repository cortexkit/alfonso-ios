#!/usr/bin/env bash
# Verify that a guard is actually load-bearing, by breaking it and watching a
# named test go red.
#
# WHY THIS IS A SCRIPT RATHER THAN A PROCEDURE. Doing this by hand needs four
# steps in order — back up, mutate, test, restore — and the two dangerous ones
# are invisible when they go wrong:
#
#   - A mutation that FAILS TO APPLY still runs the suite, and the suite passes.
#     That reads exactly like "the guard was not caught", which is the opposite
#     conclusion. So this refuses to run the tests unless the change is present
#     in the file afterwards.
#   - A restore that never happens leaves a sabotaged tree looking clean. A run
#     that times out or is interrupted is the common way in, so the restore is a
#     trap rather than a final line.
#
# It restores from a copy taken OUTSIDE the working tree, never with git: the
# mutant and any genuine uncommitted edit share one tree, and git's restore
# granularity is the file, so `git checkout` and `git reset --hard` revert both.
# That has destroyed real work here.
#
# Usage:
#   scripts/mutation-check.sh <file> <old-text-file> <new-text-file> [expected-test]
#
#   A short expected-test name selects its containing suite. FULL_SUITE=1 keeps
#   the full run. Ambiguous or missing names refuse before mutating any source.
#   SIM_UDID and DERIVED_DATA override the claimed simulator and private cache.
#
#   TEST_ARGS, if set, is added to the xcodebuild test command, split on
#   spaces. It is for a guard whose test fails only under repetition, such as a
#   race: `-only-testing:AlfonsoTests/Suite/test() -test-iterations 100` runs
#   that test enough times to catch the mutant while the restore stays
#   guaranteed. For custom narrowing without an expected-test name, set
#   BASELINE_TESTS=0 or a surviving mutant reads as inconclusive.
#
# The old and new text are read from files rather than passed as arguments so
# that multi-line anchors, quotes and Swift syntax survive intact — a shell-quoted
# anchor that does not match is the most common way a mutation silently no-ops.
set -euo pipefail

FILE="${1:?usage: mutation-check.sh <file> <old-text-file> <new-text-file> [expected-test]}"
OLD_FILE="${2:?missing the file holding the text to replace}"
NEW_FILE="${3:?missing the file holding the replacement text (may be empty)}"
EXPECTED_TEST="${4:-}"

[[ -f "$FILE" ]] || { echo "error: no such file: $FILE" >&2; exit 1; }
[[ -f "$OLD_FILE" ]] || { echo "error: no such file: $OLD_FILE" >&2; exit 1; }
[[ -f "$NEW_FILE" ]] || { echo "error: no such file: $NEW_FILE" >&2; exit 1; }

SUITE_ARGS=()
if [[ -n "$EXPECTED_TEST" && "${FULL_SUITE:-0}" != 1 ]]; then
  SUITE="$(python3 - "$EXPECTED_TEST" <<'PY'
import pathlib, re, sys
expected = sys.argv[1]
if not re.fullmatch(r'[A-Za-z_][A-Za-z0-9_]*', expected):
    sys.exit('error: expected-test must be a short function name, without a suite or parentheses')
matches = []
for path in sorted(pathlib.Path('AlfonsoTests').rglob('*.swift')):
    source = path.read_text()
    # Ignore declarations planted in comments and fixture strings. Braces in
    # those strings must not change the nesting of real Swift test suites.
    source = re.sub(r'//[^\n]*|/\*[\s\S]*?\*/|(?:\#*)"""[\s\S]*?"""(?:\#*)|(?:\#*)"(?:\\.|[^"\\])*"(?:\#*)', ' ', source)
    tokens = re.finditer(r'@Test\b|\b(?:struct|class|enum|actor|extension)\s+([\w.]+)[^{]*\{|\bfunc\s+(\w+)\s*\(|[{}]', source)
    scopes, test = [], False
    for token in tokens:
        if token.group(1):
            scopes.append(token.group(1).replace('.', '/'))
        elif token.group(2):
            if test and token.group(2) == expected:
                suite = '/'.join(scope for scope in scopes if scope)
                matches.append((str(path), suite))
            test = False
        elif token.group() == '@Test':
            test = True
        elif token.group() == '{':
            scopes.append(None)
        elif token.group() == '}' and scopes:
            scopes.pop()
if len(matches) != 1 or not matches[0][1]:
    detail = ', '.join(f'{path}: {suite}' for path, suite in matches) or 'no matching @Test function'
    sys.exit(f'error: cannot uniquely resolve expected test {expected}: {detail}; use FULL_SUITE=1 for an explicit full run')
print(matches[0][1])
PY
)"
  SUITE_SHORT="${SUITE##*/}"
  TEST_BUNDLE="$(python3 -B scripts/test_bundles.py target-for-suite "$SUITE_SHORT")"
  SUITE_ARGS=("-only-testing:$TEST_BUNDLE/$SUITE")
  echo "==> limiting the mutation run to $TEST_BUNDLE/$SUITE"
fi

# Set here rather than assumed from the caller's environment: with the Command
# Line Tools selected, xcodebuild refuses to run at all, and that reads as an
# inconclusive mutation rather than as a misconfigured shell.
. "$(dirname "$0")/developer-dir.sh"

# Some tests read vectors from sibling repositories. From a checkout without
# them beside it, those tests would fail on every run here alongside whichever
# test the mutant was meant to kill, which reads as collateral damage from the
# mutation and is nothing of the sort. build-env.sh points them at the main
# checkout's siblings, and turns Xcode's sandboxes off where a sandboxed worker
# can't start them.
. "$(dirname "$0")/build-env.sh"
export TEST_RUNNER_ALFONSO_FRAME_PNGS="${ALFONSO_FRAME_PNGS:-${TEST_RUNNER_ALFONSO_FRAME_PNGS:-0}}"

# About how many tests a full run of the unmutated code executes, used below to
# tell a run that stopped early from a complete one. A figure that has fallen
# behind the suite errs one way only: a short run may go unflagged, as before
# this check existed, but a complete run is never taken for a short one, so it
# may lag the suite. A run narrowed to one suite (SUITE) skips the check.
BASELINE_TESTS="${BASELINE_TESTS:-${SUITE:+0}}"
BASELINE_TESTS="${BASELINE_TESTS:-1095}"

BACKUP="$(mktemp -t mutation-check)"
cp "$FILE" "$BACKUP"
SIM_OWNER=""

# The restore runs on ANY exit — success, failure, timeout, or Ctrl-C. A tree
# left holding a mutant is worse than a failed check, because it looks fine.
#
# Measured caveat: interrupting this does NOT restore instantly. The signal ends
# the wait, but the xcodebuild child keeps running and the trap fires only when
# the script itself exits — so the tree still holds the mutant for as long as
# that build takes. Verified by killing a run mid-test: the file was sabotaged
# 18 seconds later and correct once the child finished. If a run is interrupted,
# confirm the file before trusting the tree.
restore() {
  local status=$?
  cp "$BACKUP" "$FILE"
  if cmp -s "$BACKUP" "$FILE"; then
    echo "==> restored $FILE"
  else
    echo "ERROR: $FILE was NOT restored — recover it from $BACKUP" >&2
    exit 1
  fi
  rm -f "$BACKUP"
  if [[ -n "$SIM_OWNER" ]]; then
    scripts/claim-simulator.sh release "$SIM_OWNER" >&2 || true
  fi
  # macOS's /bin/bash 3.2 exits with status 0, even inside this trap, when
  # `set -u` meets an unbound variable while an EXIT trap is set. Status 0 here
  # means "mutant killed", so a run cut short that way would claim a test
  # catches the mutant. Without the flag set at the end it's inconclusive.
  if [[ $status -eq 0 && $finished != 1 ]]; then
    echo "INCONCLUSIVE: the check stopped before it finished" >&2
    status=2
  fi
  exit $status
}
finished=0
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

python3 - "$FILE" "$OLD_FILE" "$NEW_FILE" <<'PY'
import sys
target, old_path, new_path = sys.argv[1:4]
source = open(target).read()
old = open(old_path).read()
new = open(new_path).read()
if old not in source:
    sys.exit(
        "MUTATION DID NOT APPLY: the anchor text is not present in the file.\n"
        "The suite is NOT being run, because a pass here would mean nothing."
    )
open(target, "w").write(source.replace(old, new, 1))
PY

# The mutation is confirmed by reading the file back, not by the writer having
# exited zero: this is the check that separates "not caught" from "never tried".
#
# Compared in Python rather than with grep because an anchor is usually several
# lines, and a line-oriented tool cannot match one — it would report the anchor
# gone regardless, which is the same false confirmation this exists to prevent.
python3 - "$FILE" "$OLD_FILE" "$BACKUP" <<'PY'
import sys
target, old_path, backup = sys.argv[1:4]
source = open(target).read()
old = open(old_path).read()
if old in source:
    sys.exit("ERROR: the anchor text is still present after mutating — refusing to run")
if source == open(backup).read():
    sys.exit("ERROR: the file is byte-identical to the backup — nothing was mutated")
PY
echo "==> mutant applied to $FILE"
git diff --stat -- "$FILE"

# Overridable so concurrent workers each build into their own directory: two
# builds sharing one derived-data path overwrite each other's products, and a
# mutant can then be tested against the other worker's binary. A persistent
# worktree-local cache reuses builds without sharing products with other runs.
DERIVED_DATA="${DERIVED_DATA:-$PWD/DerivedData/mutation-check}"

# The simulator is named by SIM_UDID, the variable scripts/run-suite.sh reads,
# so one setting puts a mutant on the device the clean run used. Under a name
# of its own this script ran mutants on its default device while the suite ran
# on the caller's: a test that depends on the screen's size then failed only
# under the mutant, which read as the mutation's doing.
if [[ -n "${SIM_UDID:-}" ]]; then
  SIM="$SIM_UDID"
else
  SIM_OWNER="mutation-check-$(basename "$PWD")-$$"
  SIM="$(scripts/claim-simulator.sh claim "$SIM_OWNER" "$$")"
fi
echo "==> testing the mutant on simulator $SIM"

read -r -a EXTRA_TEST_ARGS <<<"${TEST_ARGS:-}"
[[ -n "${TEST_ARGS:-}" ]] && echo "==> extra test arguments: $TEST_ARGS"

LOG="$(mktemp -t mutation-check-log)"
set +e
# The array is expanded through ${…+…} because macOS's bash 3.2 treats an
# empty array as unbound under `set -u`.
xcodebuild -project Alfonso.xcodeproj -scheme Alfonso -sdk iphonesimulator \
  -configuration Debug -derivedDataPath "$DERIVED_DATA" \
  -destination "platform=iOS Simulator,id=$SIM" \
  ${SUITE_ARGS[@]+"${SUITE_ARGS[@]}"} \
  ${EXTRA_TEST_ARGS[@]+"${EXTRA_TEST_ARGS[@]}"} \
  ${XCODE_SANDBOX_ARGS[@]+"${XCODE_SANDBOX_ARGS[@]}"} \
  test >"$LOG" 2>&1
set -e

# `|| true` on both greps, because a grep that matches nothing exits non-zero and
# `set -o pipefail` would kill the script HERE — silently, before it can report
# the very case it exists to report. An absent summary means the build failed or
# the suite never ran, which is the inconclusive verdict below, not a crash.
# Singular and plural both, because a narrowed run of one test in one suite
# prints "1 test in 1 suite", and missing it reads as no summary at all.
SUMMARY="$(grep -oE 'Test run with [0-9]+ tests? in [0-9]+ suites? (passed|failed)' "$LOG" | tail -1 || true)"
# Both spellings, because a failing test prints "recorded an issue" FIRST and
# "failed" only when its run completes — and xcodebuild restarts the run after a
# failure, so the second line can be missing entirely. Reading only "failed" then
# finds nothing and reports the mutant as surviving: a verdict that condemns a test
# which actually caught the mutant, which is how a correct guard gets weakened.
#
# For the same reason the summary line cannot be trusted alone: the line printed
# after a restart describes only the re-run, so it can read "passed" over a run that
# failed.
#
# A test that takes arguments names itself with their labels, as
# "✘ Test name(_:)", so the parentheses may hold anything. Each name is reduced
# to "name()", the form the checks below compare against.
FAILED="$(grep -oE '✘ Test [a-zA-Z0-9_]+\([^)]*\) (failed|recorded an issue)' "$LOG" \
  | sed -E 's/ (failed|recorded an issue)$//; s/\([^)]*\)$/()/' | sort -u || true)"

echo "==> ${SUMMARY:-no test summary produced — see $LOG}"
if [[ -n "$FAILED" ]]; then
  echo "$FAILED" | sed 's/^/    /'
fi

if [[ -z "$SUMMARY" ]]; then
  echo "INCONCLUSIVE: the run produced no summary line (compile error, or the" >&2
  echo "              run was cut short). Read $LOG before drawing a conclusion." >&2
  exit 2
fi

if [[ -z "$FAILED" ]]; then
  if [[ -n "$EXPECTED_TEST" ]] && ! grep -Eq "✔ Test $EXPECTED_TEST\\([^)]*\\) passed" "$LOG"; then
    echo "INCONCLUSIVE: the expected test $EXPECTED_TEST never completed; see $LOG" >&2
    exit 2
  fi
  # A short run can't say a mutant survived, only that nothing it ran caught it.
  # A run that executed fewer tests than BASELINE_TESTS stopped early, for example
  # because the test host crashed, and the test meant to catch this mutant may be
  # among those that never ran. "Survived" would then be a false verdict about a
  # guard that works, so such a run is inconclusive (exit 2), not survived (exit 3).
  EXECUTED="$(sed -E 's/.*Test run with ([0-9]+) tests?.*/\1/' <<<"$SUMMARY")"
  if [[ -n "$BASELINE_TESTS" && "$EXECUTED" -lt "$BASELINE_TESTS" ]]; then
    echo "INCONCLUSIVE: only $EXECUTED of $BASELINE_TESTS tests ran, so the test that" >&2
    echo "              would catch this mutant may never have executed." >&2
    exit 2
  fi
  echo "MUTANT SURVIVED: nothing failed, so no test proves this code is reached." >&2
  echo "                 Suspect the TEST before the guard." >&2
  exit 3
fi

if [[ -n "$EXPECTED_TEST" ]] && ! echo "$FAILED" | grep -Fxq "✘ Test $EXPECTED_TEST()"; then
  echo "WRONG TEST FAILED: expected $EXPECTED_TEST to catch this." >&2
  echo "                   Something failed, but not the test that claims this rule." >&2
  exit 4
fi

echo "==> MUTANT KILLED${EXPECTED_TEST:+ by $EXPECTED_TEST}"
rm -f "$LOG"
finished=1
