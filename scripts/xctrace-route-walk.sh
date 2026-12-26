#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -ne 2 ]; then
  echo 'Usage: scripts/xctrace-route-walk.sh <booted-simulator-udid> <output.trace>' >&2
  echo 'Install the Release simulator build compiled with SWIFT_ACTIVE_COMPILATION_CONDITIONS="$(inherited) DEBUG" first.' >&2
  exit 64
fi

exec xcrun xctrace record --device "$1" --template 'Time Profiler' \
  --time-limit 45s --output "$2" --launch -- io.cortexkit.alfonso -route-walk-fixture
