# Sourced by scripts/run-suite.sh and scripts/ci-suite.sh, so that a green run means the same on a computer and on GitHub.

# Whether the run that wrote this log and result bundle, and ended with this
# status, was green.
check_tests() {
  local log="$1" phase="$2" bundle="$3" test_status="$4" summary failures
  # XCTest reports zero tests for a Swift Testing suite, even when it ran.
  summary="$(grep -oE 'Test run with [0-9]+ tests? in [0-9]+ suites? (passed|failed)' "$log" | tail -1 || true)"
  if [ "$test_status" -ne 0 ] || [[ "$summary" = *' failed' ]]; then
    if [ -n "$summary" ]; then echo "==> $summary"; fi
    echo "error: the $phase did not pass" >&2
    # Omit haptics noise so it does not fill the short failure excerpt.
    grep -E "✘ Test|error:" "$log" | grep -v -e simctl -e CHHaptic | head -12 >&2 || true
    echo "       full log: $log" >&2
    return 1
  fi

  if [ -z "$summary" ]; then
    echo "error: xcodebuild reported success but ran no swift-testing suite" >&2
    echo "       a run must not pass because nothing was tested" >&2
    echo "       full log: $log" >&2
    return 1
  fi

  # Xcode can retry a failed test and report only the retry in its summary.
  # Look for failures anywhere in the log so a passing retry cannot hide one.
  failures="$(grep -oE '✘ Test [a-zA-Z0-9_]+\([^)]*\)( with [0-9]+ test cases?)? (failed|recorded an issue)' "$log" \
    | sed -E 's/ (failed|recorded an issue)$//' | sort -u || true)"
  if [ -n "$failures" ]; then
    echo "error: a test failed during the run, even though the suite reports:" >&2
    echo "       $summary" >&2
    echo "$failures" | sed 's/^/       /' >&2
    echo "       a retry passing does not make this run green" >&2
    echo "       full log: $log" >&2
    return 1
  fi
  summary="$(python3 scripts/swift_results.py "$log" --bundle "$bundle")" || return 1
  echo "==> $phase: $summary"
}
