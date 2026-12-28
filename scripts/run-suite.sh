#!/usr/bin/env bash
# Runs the full test suite against the checked-out commit and exits non-zero
# unless the run was green by every measure this repository trusts.
#
# One script for both callers — the TestFlight release path and CI — so that
# "the suite passed" means the same thing on a laptop and in CI, which gates
# every push to main.
# Two gates that diverge on that definition would let a commit ship that CI
# never accepted, or block a commit CI was happy with, and either way the
# question "was it green" would have two answers.
#
# Usage: scripts/run-suite.sh [--software-keyboard] [xcodebuild test flags]
#   Without test filters, run the full suite and the software-keyboard phase.
#   --software-keyboard alone runs only that phase; with test flags it adds
#   the phase after the filtered run.
#   DEVELOPER_DIR, if set, names the Xcode to use; otherwise the selected one,
#   or /Applications/Xcode.app when the selection has no simulators.
#   SIM_UDID, if set, names the simulator; otherwise a pool slot is claimed.
#   ALFONSO_SIM_DEVICE=ipad claims an iPad instead of an iPhone.
#   ALFONSO_SIM_POOL=0 uses an available iPhone instead, for isolated CI runners.
#   DERIVED_DATA, if set, names the derived data folder; otherwise the suite
#   uses its own folder for this checkout (see below).
#   ALFONSO_TEST_PARTS says on how many pool simulators the tests run at the
#   same time: 4 for the full suite and 1 for named suites unless it is set.
#   Filters may use a suite's bare name (or -only-testing:<Suite> or the legacy
#   -only-testing:AlfonsoTests/<Suite>); they are resolved to the bundle that
#   declares each suite, both before and after the test split.
set -euo pipefail

cd "$(dirname "$0")/.."

# Resolve bare suite names and legacy AlfonsoTests/<Suite> filters to the bundle
# target that holds each suite, so callers never need to know the bundle name.
rewritten_args="$(python3 -B scripts/test_bundles.py rewrite-run-args -- "$@")" || exit 1
set --
if [ -n "$rewritten_args" ]; then
  while IFS= read -r line; do
    set -- "$@" "$line"
  done <<< "$rewritten_args"
fi
run_keyboard=0
filtered=0
test_args=()
for arg in "$@"; do
  case "$arg" in
    --software-keyboard) run_keyboard=1 ;;
    -only-testing:*|-skip-testing:*) filtered=1; test_args+=("$arg") ;;
    *) test_args+=("$arg") ;;
  esac
done
run_main=1
if [ "${#test_args[@]}" -eq 0 ] && [ "$run_keyboard" = 1 ]; then run_main=0; fi
if [ "$filtered" = 0 ]; then run_keyboard=1; fi

# A macOS machine whose selected developer directory is the Command Line Tools has no
# simctl. Without this check the simulator lookup below reads empty output and
# fails as a JSON parse error, before any test runs and without naming the cause.
if ! xcrun simctl help >/dev/null 2>&1; then
  if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  fi
  if ! xcrun simctl help >/dev/null 2>&1; then
    # xcode-select -p reports DEVELOPER_DIR when it is set, so this names
    # whichever directory xcrun actually searched.
    echo "error: no simctl in $(xcode-select -p 2>/dev/null)" >&2
    echo "       set DEVELOPER_DIR to an Xcode with an iOS simulator runtime" >&2
    exit 1
  fi
fi

if ! command -v xcodegen >/dev/null; then
  echo "error: xcodegen is required to produce Alfonso.xcodeproj" >&2
  exit 1
fi
xcodegen generate >/dev/null

# Sibling repositories for the tests' vectors, and Xcode's sandboxes turned off
# where a sandboxed worker can't start them.
. scripts/build-env.sh
. scripts/lib/check-tests.sh

SIM_OWNER=""
test_pid=""
part_pids=()
part_owners=()
restore_keyboard=0
keyboard_log=""
# Bash 3.2 can exit with status 0 on an unbound variable with an EXIT trap
# installed. Require the run to reach its last step before accepting status 0.
finished=0
cleanup() {
  local status=$?
  trap '' INT TERM HUP
  local pid owner
  for pid in $test_pid ${part_pids[@]+"${part_pids[@]}"}; do kill -TERM "$pid" 2>/dev/null || true; done
  for pid in $test_pid ${part_pids[@]+"${part_pids[@]}"}; do wait "$pid" 2>/dev/null || true; done
  if [ "$restore_keyboard" = 1 ] && ! set_hardware_keyboard 1; then
    echo "error: could not reconnect the hardware keyboard on $SIM_UDID" >&2
    status=1
  fi
  if [ -n "$keyboard_log" ] && [ "$keyboard_log" != "$TEST_LOG" ]; then
    { printf '\n==> software keyboard phase\n'; cat "$keyboard_log"; } >> "$TEST_LOG" || status=1
  fi
  for owner in $SIM_OWNER ${part_owners[@]+"${part_owners[@]}"}; do
    scripts/claim-simulator.sh release "$owner" >&2 || true
  done
  if [ "$status" -eq 0 ] && [ "$finished" != 1 ]; then
    echo "error: the suite run stopped before it finished" >&2
    status=1
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ -z "${SIM_UDID:-}" ] && [ "${ALFONSO_SIM_POOL:-1}" != 0 ]; then
  SIM_OWNER="run-suite-$(basename "$PWD")-$$"
  SIM_UDID="$(DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}" scripts/claim-simulator.sh claim "$SIM_OWNER" "$$")"
elif [ -z "${SIM_UDID:-}" ]; then
  # Isolated CI images need no shared pool and may lack its preferred device.
  # Resolve their destination from the runtimes actually installed there,
  # preferring the runtime that matches the selected Xcode's simulator SDK.
  # Images gain newer beta runtimes without notice, and taking the newest one
  # silently moved the suite onto a beta iOS release the app is not built for.
  SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null || true)"
  SIM_CHOICE="$(xcrun simctl list devices available -j 2>/dev/null | SDK_VERSION="$SDK_VERSION" python3 -c '
import json, os, sys
data = json.load(sys.stdin)
wanted = "iOS-" + os.environ.get("SDK_VERSION", "").replace(".", "-")
runtimes = sorted((r for r in data.get("devices", {}) if "iOS" in r), reverse=True)
# The SDK-matched runtime first, then the rest newest first as a fallback.
ordered = [r for r in runtimes if r.endswith(wanted)] + [r for r in runtimes if not r.endswith(wanted)]
for runtime in ordered:
    for device in data["devices"][runtime]:
        if device.get("isAvailable") and "iPhone" in device.get("name", ""):
            print(device["udid"], runtime.rsplit(".", 1)[-1], device["name"], sep="\t")
            raise SystemExit
')"
  SIM_UDID="$(printf '%s' "$SIM_CHOICE" | cut -f1)"
  if [ -n "$SIM_UDID" ]; then
    echo "==> SDK iphonesimulator ${SDK_VERSION:-unknown}; chose $(printf '%s' "$SIM_CHOICE" | cut -f2-)"
  fi
fi
if [ -z "$SIM_UDID" ]; then
  echo "error: no iPhone simulator available to run the suite on" >&2
  echo "       install one from Xcode > Settings > Components" >&2
  exit 1
fi

# The log stays inside the checkout (DerivedData/ is ignored by git): a
# sandboxed worker can read its own checkout but not the system temp folder.
if [ -z "${TEST_LOG:-}" ]; then
  mkdir -p DerivedData/suite-logs
  TEST_LOG="$PWD/$(mktemp DerivedData/suite-logs/suite.XXXXXX)"
fi

# THE SUITE NEVER SHARES DERIVED DATA WITH AN APP-ONLY BUILD.
#
# A test build links SubcFed into the app and the tests as one framework, with
# its module inside the framework. An app-only build (to install on a simulator)
# links it statically instead and leaves SubcFed.swiftmodule at the top of the
# products folder. Nothing removes that module, and the compiler searches that
# folder before frameworks, so every later test build compiled the app against
# the old module while it linked the current framework. When SubcFed's
# FedPairingGrant gained a field, the app misread the enum that carries it, and
# a granted pairing came back as not granted. The same stale module also lets
# the app compile against an interface SubcFed no longer has. Xcode's default
# folder is shared by every build of this checkout, so the suite keeps its own.
#
# That folder lives inside the checkout (DerivedData/ is ignored by git), so it
# goes when the checkout goes instead of leaving large build folders behind.
if [ -z "${DERIVED_DATA:-}" ]; then
  DERIVED_DATA="$PWD/DerivedData/suite"
fi
export TEST_RUNNER_ALFONSO_FRAME_PNGS="${ALFONSO_FRAME_PNGS:-${TEST_RUNNER_ALFONSO_FRAME_PNGS:-0}}"
# Whether the simulator holds the on-device speech model decides whether send
# boxes show a microphone. Pin it as an iPhone has it, so screens and their
# stored references don't depend on which simulator a run claims.
export TEST_RUNNER_ALFONSO_ON_DEVICE_SPEECH="${TEST_RUNNER_ALFONSO_ON_DEVICE_SPEECH:-1}"
# A few recorded pages show a time of day as it was in this zone.
export TEST_RUNNER_TZ=Europe/Madrid

has_paired_computers() {
  local group
  group="$(xcrun simctl get_app_container "$SIM_UDID" io.cortexkit.alfonso group.io.cortexkit.alfonso 2>/dev/null)" &&
    /usr/libexec/PlistBuddy -c 'Print :fed.paired.computers' \
      "$group/Library/Preferences/group.io.cortexkit.alfonso.plist" >/dev/null 2>&1
}

# A pool simulator gets the app installed fresh for every run. iOS keeps an
# app's window session between launches, and a session saved by a build that
# launches differently (through SwiftUI's app or UIKit's scene delegate) comes
# back on the next launch: the app then opens with no window, and every test
# that needs one fails. Removing the app first drops that session, so runs of
# either kind of build can share the pool. Only pool devices are touched. Any
# other device, such as the simulator paired with real computers, keeps its
# app: removing the last app of the shared group deletes the group's container
# and the pairings in it.
prepare_pool_simulator() {
  local device name type
  device="$(xcrun simctl list devices -j 2>/dev/null | SIM_UDID="$SIM_UDID" python3 -c '
import json, os, sys
for devices in json.load(sys.stdin).get("devices", {}).values():
    for device in devices:
        if device.get("udid") == os.environ["SIM_UDID"]:
            print(device.get("deviceTypeIdentifier", ""), device.get("name", ""), sep="\t")
')"
  type="${device%%$'\t'*}"
  name="${device#*$'\t'}"
  if ! [[ "$name" =~ ^Alfonso\ [0-9][0-9.]*\ Pool\ [0-9]+$ ||
    ( "$name" =~ ^Alfonso\ [0-9][0-9.]*\ iPad\ Pool\ 1$ &&
      "$type" = com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M3 ) ]]; then
    echo "==> keeping the installed app on $name ($SIM_UDID): not a pool simulator"
    return 0
  fi
  xcrun simctl boot "$SIM_UDID" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null 2>&1 || true
  # A pool device that holds pairings was set up by hand for something else;
  # its name alone is not trusted to say otherwise.
  if has_paired_computers; then
    echo "==> keeping the installed app on $name ($SIM_UDID): it holds paired computers" >&2
    return 0
  fi
  xcrun simctl terminate "$SIM_UDID" io.cortexkit.alfonso >/dev/null 2>&1 || true
  xcrun simctl uninstall "$SIM_UDID" io.cortexkit.alfonso >/dev/null 2>&1 || true
  # A killed keyboard phase can leave the hardware keyboard disconnected.
  # Restore it only on pool slots claimed by this runner or marked by the
  # pre-push gate that claimed them. Leave other caller-supplied devices alone.
  if [ -n "$SIM_OWNER" ] || [ "${ALFONSO_SIM_POOL_CLAIMED:-0}" = 1 ]; then
    set_hardware_keyboard 1
  fi
}

run_tests() {
  local log="$1" phase="$2" test_status=0 arg bundle="" previous=""
  shift 2
  for arg in "$@"; do
    if [ "$previous" = -resultBundlePath ]; then bundle="$arg"; fi
    previous="$arg"
  done
  if [ -z "$bundle" ]; then
    mkdir -p DerivedData/suite-logs || return 1
    bundle="$(mktemp -d DerivedData/suite-logs/app.XXXXXX)" || return 1
    bundle="$bundle/tests.xcresult"
    set -- -resultBundlePath "$bundle" "$@"
  fi
  local scheme; scheme="$(python3 -B scripts/narrow-scheme.py "$@")" || return 1
  echo "==> running the $phase on simulator $SIM_UDID, scheme $scheme"
  # Without filters every bundle runs, and only the last one's summary is the end.
  export ALFONSO_TEST_BUNDLES
  ALFONSO_TEST_BUNDLES="$(cd scripts && python3 -B -c 'import test_bundles; print(len(test_bundles.test_targets()))')" || return 1
  # Skip simulator diagnostics: on CI their collection can hang for ten
  # minutes even after all tests pass, and the log is all CI keeps.
  xcodebuild -project Alfonso.xcodeproj -scheme "$scheme" \
    -sdk iphonesimulator -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIM_UDID" \
    -derivedDataPath "$DERIVED_DATA" \
    ${XCODE_SANDBOX_ARGS[@]+"${XCODE_SANDBOX_ARGS[@]}"} \
    -collect-test-diagnostics never \
    test "$@" > "$log" 2>&1 &
  # A signal to this shell interrupts wait immediately. Cleanup stops the
  # build wrapper and waits for it before restoring or releasing the simulator.
  test_pid=$!
  wait "$test_pid" || test_status=$?
  test_pid=""
  check_tests "$log" "$phase" "$bundle" "$test_status"
}

# The tests spread over several simulators: one build, then one xcodebuild for
# each part. Nearly every test runs on the main thread, so one simulator uses
# little more than one core.
run_tests_in_parts() {
  local wanted="$1" log="$2" arg entry previous="" part udid owner count run failed=0
  shift 2
  local suites=() build_args=() udids=("$SIM_UDID") logs=() bundles=()
  for arg in "$@"; do
    case "$arg" in
      # Every test of the legacy single test bundle (before the split).
      -only-testing:AlfonsoTests) ;;
      -only-testing:*/*)
        entry="${arg#-only-testing:}"
        suites+=("${entry#*/}") ;;
      # A whole area bundle: test-shards.py expands it to its suites.
      -only-testing:*)
        suites+=("${arg#-only-testing:}") ;;
      # Only a run of tests takes this one.
      -parallel-testing-enabled) ;;
      *) [ "$previous" = -parallel-testing-enabled ] || build_args+=("$arg") ;;
    esac
    previous="$arg"
  done

  for part in $(seq 2 "$wanted"); do
    owner="suite-part-$part-$(basename "$PWD")-$$"
    udid="$(scripts/claim-simulator.sh claim "$owner" "$$")" || break
    part_owners+=("$owner"); udids+=("$udid")
    ( SIM_UDID="$udid"; SIM_OWNER="$owner"; prepare_pool_simulator )
  done

  mkdir -p DerivedData/suite-logs || return 1
  local plan; plan="$(mktemp -d DerivedData/suite-logs/plan.XXXXXX)" || return 1
  count="$(python3 -B scripts/test-shards.py plan "${#udids[@]}" "$plan" ${suites[@]+"${suites[@]}"})" || return 1

  echo "==> building the tests, then running them in $count parts"
  rm -f "$DERIVED_DATA"/Build/Products/*.xctestrun
  xcodebuild -project Alfonso.xcodeproj -scheme Alfonso \
    -sdk iphonesimulator -configuration Debug \
    -destination "platform=iOS Simulator,id=$SIM_UDID" \
    -derivedDataPath "$DERIVED_DATA" \
    ${XCODE_SANDBOX_ARGS[@]+"${XCODE_SANDBOX_ARGS[@]}"} \
    build-for-testing ${build_args[@]+"${build_args[@]}"} > "$log" 2>&1 &
  test_pid=$!
  if ! wait "$test_pid"; then
    test_pid=""
    echo "error: the tests did not build" >&2
    grep -E "error:" "$log" | head -12 >&2 || true
    echo "       full log: $log" >&2
    return 1
  fi
  test_pid=""
  run="$(ls "$DERIVED_DATA"/Build/Products/*.xctestrun)" || return 1

  for part in $(seq 1 "$count"); do
    local filters=()
    while IFS= read -r arg; do filters+=("$arg"); done < "$plan/$((part - 1)).args"
    logs+=("$log.part$part")
    bundles+=("$(mktemp -d DerivedData/suite-logs/app.XXXXXX)/tests.xcresult")
    # A derived data folder of its own: two runs in one folder wait for each other.
    ALFONSO_TEST_PART="$part" xcodebuild test-without-building -xctestrun "$run" \
      -destination "platform=iOS Simulator,id=${udids[$((part - 1))]}" \
      -derivedDataPath "$DERIVED_DATA/part$part" \
      -collect-test-diagnostics never -parallel-testing-enabled NO \
      -resultBundlePath "${bundles[$((part - 1))]}" "${filters[@]}" > "${logs[$((part - 1))]}" 2>&1 &
    part_pids+=("$!")
  done
  for part in $(seq 1 "$count"); do
    local status=0
    wait "${part_pids[$((part - 1))]}" || status=$?
    check_tests "${logs[$((part - 1))]}" "test part $part of $count" "${bundles[$((part - 1))]}" "$status" || failed=1
  done
  part_pids=()
  # scripts/swift_results.py reads the parts from one log.
  for part in $(seq 1 "$count"); do
    { printf '\n==> test part %s of %s\n' "$part" "$count"; cat "${logs[$((part - 1))]}"; } >> "$log"
  done
  return "$failed"
}

set_hardware_keyboard() {
  local action=connect
  [ "$1" = 1 ] || action=disconnect
  scripts/hardware-keyboard.sh "$SIM_UDID" "$action"
}

run_software_keyboard() {
  local filter result_dir kb_filter_lines
  local filters=()
  kb_filter_lines="$(python3 -B scripts/test_bundles.py resolve-stdin < scripts/software-keyboard-tests.txt)" || return 1
  while IFS= read -r filter || [ -n "$filter" ]; do
    case "$filter" in
      ''|'#'*) ;;
      -only-testing:*/*/*\(*\)) filters+=("$filter") ;;
      *) echo "error: not a test identifier in scripts/software-keyboard-tests.txt: $filter" >&2; return 1 ;;
    esac
  done <<< "$kb_filter_lines"
  if [ "${#filters[@]}" -eq 0 ]; then
    echo "error: scripts/software-keyboard-tests.txt names no tests" >&2
    return 1
  fi

  xcrun simctl boot "$SIM_UDID" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null || return 1
  if has_paired_computers; then
    echo "error: refusing to change the hardware keyboard on $SIM_UDID: it holds paired computers" >&2
    return 1
  fi

  mkdir -p DerivedData/suite-logs || return 1
  result_dir="$(mktemp -d DerivedData/suite-logs/keyboard.XXXXXX)" || return 1
  if [ "$run_main" = 1 ]; then
    keyboard_log="$TEST_LOG.software-keyboard.$$"
  else
    keyboard_log="$TEST_LOG"
  fi
  : > "$keyboard_log" || return 1

  restore_keyboard=1
  set_hardware_keyboard 0 || return 1
  # The build wrapper shuts the simulator down while the run waits for a build
  # slot, and the reboot after it connects the hardware keyboard again. The
  # wrapper runs this command once the run holds its slot, after that
  # shutdown, so the run starts with the keyboard disconnected either way.
  local after_slot
  after_slot="$(printf '%q ' "$PWD/scripts/hardware-keyboard.sh" "$SIM_UDID" disconnect)"
  # Parallel testing can clone the simulator; only the claimed device has had
  # its keyboard disconnected.
  ALFONSO_XCODEBUILD_AFTER_SLOT="$after_slot" TEST_RUNNER_ALFONSO_SOFTWARE_KEYBOARD_TESTS=1 \
    run_tests "$keyboard_log" 'software keyboard phase' \
    -parallel-testing-enabled NO -resultBundlePath "$result_dir/tests.xcresult" "${filters[@]}" || return 1

  # A sandboxed run can print its verdict and then hang before Xcode finishes
  # the result bundle. The build wrapper bounds that wait for both phases.
  if [ ! -f "$result_dir/tests.xcresult/Info.plist" ] &&
      grep -Fq 'the test run printed its summary and went quiet; stopping xcodebuild' "$keyboard_log"; then
    echo '==> Xcode left the software keyboard result bundle unfinished; checking the Swift Testing log' | tee -a "$keyboard_log" || return 1
  fi
  # An unmatched filter can disappear silently when another filter ran tests.
  python3 -B scripts/check-software-keyboard-results.py "$keyboard_log" "${filters[@]}"
}

prepare_pool_simulator
status=0
if [ "$run_main" = 1 ]; then
  parts="${ALFONSO_TEST_PARTS:-}"
  if [ -z "$parts" ]; then
    parts=1
    # The other parts run on the pool's iPhones, so the first one has to be one, too.
    if [ "$filtered" = 0 ] && { [ -n "$SIM_OWNER" ] || [ "${ALFONSO_SIM_POOL_CLAIMED:-0}" = 1 ]; } &&
        [ "${ALFONSO_SIM_DEVICE:-iphone}" = iphone ]; then parts=4; fi
  fi
  # The plan spreads whole suites, so a run of single tests stays in one piece.
  for arg in ${test_args[@]+"${test_args[@]}"}; do
    case "$arg" in -skip-testing:*|-only-testing:*/*/*) parts=1 ;; esac
  done
  if [ "$parts" -gt 1 ]; then
    run_tests_in_parts "$parts" "$TEST_LOG" ${test_args[@]+"${test_args[@]}"} || status=1
  else
    run_tests "$TEST_LOG" suite ${test_args[@]+"${test_args[@]}"} || status=1
  fi
fi
if [ "$run_keyboard" = 1 ]; then
  run_software_keyboard || status=1
fi
finished=1
exit "$status"
