#!/usr/bin/env bash
# Connects or disconnects one simulator's hardware keyboard, as Simulator's
# I/O > Keyboard menu does, for the software keyboard phase of
# scripts/run-suite.sh.
#
# Usage: scripts/hardware-keyboard.sh <udid> connect|disconnect
#   disconnect boots the simulator first if it is not running, then
#   disconnects its hardware keyboard, so the on-screen keyboard shows when a
#   field is focused.
#   connect reconnects it on a running simulator. A simulator that is shut
#   down is left as it is: the setting lasts only while the simulator runs,
#   and every boot starts with the hardware keyboard connected.
#
# The setting lasting only one boot is why run-suite.sh has this script run by
# scripts/bin/xcodebuild once the test run holds a build slot: that wrapper
# shuts a waiting run's simulator down, and on 1 Dec 2026 the reboot that
# followed undid a disconnect made before the wait. The same reboot happened
# inside xcodebuild, which shut the simulator down again when its run ended,
# and connecting a shut-down simulator fails ("Unable to lookup in current
# state: Shutdown").
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: scripts/hardware-keyboard.sh <udid> connect|disconnect" >&2
  exit 2
fi
udid="$1"
case "$2" in
  connect) wanted=1 ;;
  disconnect) wanted=0 ;;
  *) echo "usage: scripts/hardware-keyboard.sh <udid> connect|disconnect" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"

# The simulator's state as simctl names it (Booted, Shutdown, Booting, ...).
device_state() {
  xcrun simctl list devices -j | SIM_UDID="$udid" python3 -c '
import json, os, sys
for devices in json.load(sys.stdin).get("devices", {}).values():
    for device in devices:
        if device.get("udid") == os.environ["SIM_UDID"]:
            print(device.get("state", ""))
'
}

state="$(device_state)"
if [ -z "$state" ]; then
  echo "error: no simulator $udid" >&2
  exit 1
fi

if [ "$wanted" = 1 ]; then
  case "$state" in
    Shutdown|'Shutting Down')
      echo "hardware keyboard: $udid is shut down, so it boots with the hardware keyboard connected"
      exit 0
      ;;
    Booted) ;;
    *) xcrun simctl bootstatus "$udid" -b >/dev/null ;;
  esac
else
  if [ "$state" != Booted ]; then
    xcrun simctl boot "$udid" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
  fi
fi

xcrun swift scripts/simulator-hardware-keyboard.swift "$udid" "$wanted"
