#!/usr/bin/env bash
# Boot the simulator and install a Release build compiled with the DEBUG condition.
set -euo pipefail
if [ "$#" -lt 1 ]; then
  echo 'Usage: scripts/xctrace-bell.sh <simulator-udid> [additional launch arguments]' >&2
  exit 64
fi
udid="$1"
shift
exec xcrun xctrace record --device "$udid" --template 'Time Profiler' \
  --launch -- io.cortexkit.alfonso -bell-profile-fixture "$@"
