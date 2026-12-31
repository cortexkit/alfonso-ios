#!/usr/bin/env bash
# The full suite on GitHub's machines: one builds, the others test what it built.
#
# A free macOS machine there has 3 processors and 7 GB of memory, so one alone would take hours. GitHub starts many
# at once. .github/workflows/tests.yml calls this script; on a computer use scripts/run-suite.sh.
#
#   scripts/ci-suite.sh build <file> [<filter>...]  builds the app and its tests, or only the test bundles of those filters, and
#                                                   packs them into <file>
#   scripts/ci-suite.sh part <n> <of> <file>    runs one part of the tests from that file
#   scripts/ci-suite.sh suites <file> <filter>...   runs the named tests from that file, "-only-testing:AlfonsoTests/<Suite>"
#   scripts/ci-suite.sh keyboard <file>         runs the tests that need the on-screen keyboard
#
# Every machine needs this checkout at the same path: many tests read their samples from the source folder.
# ALFONSO_SIM_RUNTIME picks the iOS version, 26.5 unless it is set, because the recorded pages come from it.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib/check-tests.sh
. scripts/lib/prepare-simulator.sh
. scripts/lib/slim-simulator.sh
. scripts/lib/stuck-test.sh

DATA="$PWD/DerivedData/suite"
LOGS="$PWD/DerivedData/suite-logs"
mkdir -p "$DATA" "$LOGS"
# The same settings as in scripts/run-suite.sh, which says why.
export TEST_RUNNER_ALFONSO_FRAME_PNGS=0 TEST_RUNNER_ALFONSO_ON_DEVICE_SPEECH=1 TEST_RUNNER_TZ=Europe/Madrid
# These machines are slow: a rich reply gets more time than the 250 ms that it has in the app.
export TEST_RUNNER_ALFONSO_PREPARATION_BUDGET_MS=5000
# Where the tests keep a page that differs from its recording, for scripts/take-changed-pages.sh.
export TEST_RUNNER_ALFONSO_CHANGED_PAGES="$LOGS/changed-pages"

# Every suite stands in the test bundle of its area. Puts the filters for the named ones into `filters`.
resolve() {
  local filter named
  filters=()
  named="$(printf '%s\n' "$@" | python3 -B scripts/test_bundles.py resolve-stdin)" || exit 1
  while IFS= read -r filter; do if [ -n "$filter" ]; then filters+=("$filter"); fi; done <<< "$named"
}

build() {
  local scheme=Alfonso
  xcodegen generate
  if [ $# -gt 1 ]; then
    resolve "${@:2}"
    scheme="$(python3 -B scripts/narrow-scheme.py "${filters[@]}")"
  fi
  # One processor architecture, no index and no separate debug files: nothing here reads them, and disk is short.
  local status=0
  # Go on after an error, so that one run names all of them.
  xcodebuild -IDEBuildingContinueBuildingAfterErrors=YES \
    -project Alfonso.xcodeproj -scheme "$scheme" -sdk iphonesimulator -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DATA" \
    ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    build-for-testing > "$LOGS/build.log" 2>&1 || status=$?
  if [ "$status" != 0 ]; then
    # The compiler draws each error once more below its line. Only the line with the place says where it is.
    sed $'s/\x1b\\[[0-9;]*m//g' "$LOGS/build.log" | grep -E "[^-] error:|^error:|Killed|signal" | sort -u | head -150 >&2 \
      || tail -40 "$LOGS/build.log" >&2
    exit "$status"
  fi
  # The machines with iOS 26.5 have an older Xcode, whose test library lacks what these tests were compiled against.
  # Tests look beside themselves first, so they take the library of the Xcode that built them along.
  local platform="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
  local products="$DATA/Build/Products/Debug-iphonesimulator"
  cp -R "$platform"/Library/Frameworks/*Testing*.framework "$products/"
  cp "$platform"/usr/lib/*Testing*.dylib "$products/"
  # The tests need what was built, not what the compiler read to build it.
  tar --zstd -cf "$1" --exclude '*.swiftmodule' --exclude '*.a' --exclude '*.o' -C "$DATA/Build/Products" .
  ls -lh "$1"
}

unpack() {
  mkdir -p "$DATA/Build/Products"
  tar --zstd -xf "$1" -C "$DATA/Build/Products"
  RUN="$(ls "$DATA"/Build/Products/*.xctestrun)"
}

# The iPhone that the recorded pages were taken on.
simulator() {
  local wanted="${ALFONSO_SIM_RUNTIME:-26.5}"
  SIM_UDID="$(xcrun simctl list devices available -j | WANTED="$wanted" python3 -c '
import json, os, sys
devices = json.load(sys.stdin)["devices"]
runtime = "iOS-" + os.environ["WANTED"].replace(".", "-")
found = [device["udid"] for name, listed in devices.items() if name.endswith(runtime)
         for device in listed if device["name"] == "iPhone 17 Pro"]
print(found[0] if found else "")
')"
  if [ -z "$SIM_UDID" ]; then
    SIM_UDID="$(xcrun simctl create 'Suite iPhone' com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro \
      "com.apple.CoreSimulator.SimRuntime.iOS-${wanted//./-}")"
  fi
  fetch_simslim "$DATA"
  slim_simulator "$SIM_UDID"
  xcrun simctl boot "$SIM_UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null
  prepare_simulator "$SIM_UDID"
}

# Ends the app when its tests have printed nothing for eight minutes, up to five times. The slowest test takes four here.
watch_tests() {
  local log="$1" lines before=-1 since=$SECONDS stuck=0
  while sleep 10; do
    # The marks of a test that starts, passes and fails, as in is_test_line.
    lines="$(grep -acE '◇ |✔ |✘ ' "$log" || true)"
    if [ "$lines" != "$before" ]; then before="$lines"; since=$SECONDS; continue; fi
    [ "$lines" -gt 0 ] && [ $((SECONDS - since)) -gt 480 ] || continue
    echo "==> no test printed a line for eight minutes, so one is stuck: $(grep -a '◇ Test' "$log" | tail -1)" >&2
    stuck=$((stuck + 1))
    [ "$stuck" -le 5 ] && end_stuck_app "$SIM_UDID" "$LOGS" || return 0
    since=$SECONDS
  done
}

run() {
  local name="$1" bundle="$LOGS/$1.xcresult" log="$LOGS/$1.log" status=0 watcher
  shift
  : > "$log"
  watch_tests "$log" &
  watcher=$!
  xcodebuild test-without-building -xctestrun "$RUN" -destination "platform=iOS Simulator,id=$SIM_UDID" \
    -derivedDataPath "$DATA/run" -collect-test-diagnostics never -parallel-testing-enabled NO \
    -resultBundlePath "$bundle" "$@" >> "$log" 2>&1 || status=$?
  kill "$watcher" 2>/dev/null || true
  # The app keeps no photo of an unsent message when less than a gigabyte is free, so a full disk fails tests.
  df -h . | awk 'NR == 2 {print "free disk space after the tests: " $4}'
  # When the app ends in the middle of a test, only its crash report says where. macOS writes it a moment later.
  if grep -q "Restarting after unexpected exit" "$log"; then
    sleep 20
    mkdir -p "$LOGS/crashes"
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Alfonso*.ips' -exec cp {} "$LOGS/crashes/" \;
    echo "the app ended in the middle of a test; crash reports kept: $(find "$LOGS/crashes" -name '*.ips' | wc -l | tr -d ' ')"
  fi
  check_tests "$log" "$name" "$bundle" "$status"
}

case "${1:-}" in
  build) : "${2:?the file to write}"; build "${@:2}" ;;
  part)
    unpack "${4:?the file from the build}"
    simulator
    plan="$(mktemp -d)"
    python3 -B scripts/test-shards.py plan "$3" "$plan" >/dev/null
    filters=()
    while IFS= read -r filter; do filters+=("$filter"); done < "$plan/$(($2 - 1)).args"
    run "part-$2-of-$3" "${filters[@]}"
    ;;
  suites)
    unpack "${2:?the file from the build}"
    shift 2
    [ $# -gt 0 ] || { echo "error: no test named" >&2; exit 2; }
    simulator
    resolve "$@"
    run suites "${filters[@]}"
    ;;
  keyboard)
    unpack "${2:?the file from the build}"
    simulator
    filters=()
    kb_filters="$(grep '^-only-testing:' scripts/software-keyboard-tests.txt | python3 -B scripts/test_bundles.py resolve-stdin)" || exit 1
    while IFS= read -r filter; do if [ -n "$filter" ]; then filters+=("$filter"); fi; done <<< "$kb_filters"
    scripts/hardware-keyboard.sh "$SIM_UDID" disconnect
    export TEST_RUNNER_ALFONSO_SOFTWARE_KEYBOARD_TESTS=1
    run keyboard "${filters[@]}"
    python3 -B scripts/check-software-keyboard-results.py "$LOGS/keyboard.log" "${filters[@]}"
    ;;
  *) sed -n '2,/^set /{/^#/p;}' "$0" >&2; exit 2 ;;
esac
