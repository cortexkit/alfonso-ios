#!/usr/bin/env bash
# Hand out one simulator per caller, exclusively.
#
# Concurrent agents installing onto one simulator corrupt each other's runs:
# `simctl install` replaces the app bundle and terminates the running instance,
# so one agent's install kills another's test mid-flight with no crash log. That
# failure reads exactly like a flake in the victim's own feature, which is the
# expensive part — it sends someone debugging code that was never wrong.
#
# Claiming is a mkdir, which is atomic on every filesystem we care about, so two
# callers racing for the same slot cannot both win. A claim older than the
# staleness window is reclaimed, because agents die without releasing and a pool
# that only ever fills up is worse than no pool.
#
# Usage:
#   scripts/claim-simulator.sh claim <owner-label> [owner-pid]   prints a booted UDID
#     With owner-pid (a script passes its own $$), a claim whose process has
#     exited without releasing is freed by the next claim request, and its
#     simulator shut down, instead of waiting out the staleness window.
#   scripts/claim-simulator.sh release <owner-label>
#   scripts/claim-simulator.sh status
#   Set ALFONSO_SIM_DEVICE=ipad on each command for the iPad pool.

set -euo pipefail

SIM_DEVICE="${ALFONSO_SIM_DEVICE-iphone}"
case "$SIM_DEVICE" in
  iphone)
    CLAIM_NAMESPACE=alfonso-sim-claims
    POOL_LABEL=Pool
    POOL_SIZE=4
    DEVICE_TYPE="iPhone 17 Pro"
    DEVICE_TYPE_ID=""
    ;;
  ipad)
    CLAIM_NAMESPACE=alfonso-ipad-sim-claims
    POOL_LABEL="iPad Pool"
    POOL_SIZE=1
    DEVICE_TYPE="iPad Air 11-inch (M3)"
    DEVICE_TYPE_ID=com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M3
    ;;
  *) printf 'error: unknown ALFONSO_SIM_DEVICE %q; expected iphone or ipad\n' "$SIM_DEVICE" >&2; exit 2 ;;
esac

# Claims live in the per-user temp folder that `getconf DARWIN_USER_TEMP_DIR`
# names, not in $TMPDIR. A sandboxed worker's shell gets a fresh $TMPDIR on every
# call and loses it when the call ends, so a claim kept there lasts one call and
# no other caller sees it: two callers could then be handed the same simulator.
# The getconf folder is one per user, so an agent and every worker it launches
# see the same claims. ALFONSO_SIM_CLAIM_ROOT overrides it.
CLAIM_BASE="${ALFONSO_SIM_CLAIM_ROOT:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)}"
CLAIM_BASE="${CLAIM_BASE%/}"
CLAIM_ROOT="${CLAIM_BASE:-${TMPDIR:-/tmp}}/$CLAIM_NAMESPACE/${ALFONSO_SIM_RUNTIME:-26.5}"
STALE_SECONDS=5400   # 90 minutes: longer than any full suite run, short enough
                     # that a dead agent's slot returns the same working session.

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

# The requested runtime's version, as written rather than as resolved: it names
# the pool and the claim namespace, so asking for one version can never be
# served a device running another.
want_version() { echo "${ALFONSO_SIM_RUNTIME:-26.5}"; }

# Devices and claims are both namespaced by runtime version. Without this, a
# request for one version finds the same-named device created for another and
# hands it back silently — the caller then builds, runs and draws conclusions on
# an OS it did not ask for, with nothing on screen to say so.
pool_name() { echo "Alfonso $(want_version) $POOL_LABEL $1"; }

runtime_id() {
  # The test runtime is a deliberate choice, not whatever shipped most recently.
  # Taking the newest would move every agent onto a beta the day it installs,
  # injecting an unannounced variable into every run and making a failure
  # ambiguous between our code and an unreleased OS. Override explicitly to test
  # against a newer one; falls back to newest only when the preferred version is
  # genuinely absent.
  local want; want="$(want_version)"
  # Xcode can list a hardware-specific runtime before the general runtime
  # for the same version. Only the latter may support the pool's model.
  xcrun simctl list runtimes --json 2>/dev/null \
    | python3 -c "
import json,sys
want,model=sys.argv[1:]
rs=[r for r in json.load(sys.stdin)['runtimes']
    if r.get('isAvailable') and 'iOS' in r.get('name','')]
exact=[r for r in rs if r['version']==want]
compatible=[r for r in (exact or rs)
            if any(d.get('name')==model for d in r.get('supportedDeviceTypes', []))]
if compatible:
    print(max(compatible, key=lambda r: tuple(map(int,r['version'].split('.'))))['identifier'])
" "$want" "$DEVICE_TYPE"
}

load_pool() {
  RUNTIME_ID="$(runtime_id)"
  if [ -z "$RUNTIME_ID" ]; then
    echo "no compatible iOS runtime for $DEVICE_TYPE (requested $(want_version))" >&2
    exit 1
  fi
  refresh_devices
}

refresh_devices() {
  DEVICE_SNAPSHOT="$(xcrun simctl list devices --json 2>/dev/null)"
}

ensure_pool() {
  local created=0
  for i in $(seq 1 "$POOL_SIZE"); do
    local name; name="$(pool_name "$i")"
    if [ -z "$(udid_for_slot "$i")" ]; then
      if xcrun simctl create "$name" "$DEVICE_TYPE" "$RUNTIME_ID" >/dev/null 2>&1; then
        created=1
      fi
    fi
  done
  # A snapshot stays valid until this process creates a device. Refresh once
  # after creation rather than asking simctl separately for every pool slot.
  if [ "$created" -eq 1 ]; then refresh_devices; fi
}

# Resolved against the runtime the caller asked for rather than by name alone.
# The name carries the version too, but the runtime is the property that must
# hold, so it is the one checked.
device_for_slot() {
  printf '%s' "$DEVICE_SNAPSHOT" \
    | python3 -c "
import json,sys
runtime='$RUNTIME_ID'; name='$(pool_name "$1")'; field='$2'
device_type='$DEVICE_TYPE_ID'
for device in json.load(sys.stdin)['devices'].get(runtime, []):
    if (device.get('name') == name and device.get('isAvailable')
            and (not device_type or device.get('deviceTypeIdentifier') == device_type)):
        print(device.get(field, '')); break
"
}

udid_for_slot() { device_for_slot "$1" udid; }
state_for_slot() { device_for_slot "$1" state; }

reap_stale() {
  [ -d "$CLAIM_ROOT" ] || return 0
  local now; now=$(date +%s)
  for d in "$CLAIM_ROOT"/*; do
    [ -d "$d" ] || continue
    local mt; mt=$(stat -f %m "$d" 2>/dev/null || echo "$now")
    if [ $(( now - mt )) -gt "$STALE_SECONDS" ]; then rm -rf "$d"; fi
  done
}

# The simulator keeps two caches that nothing ever empties: a symbolication
# entry for each test host it has run (on 19 Nov 2026 one pool simulator held
# 90 GB of them), and the wallpaper service's poster snapshots, which grow
# slowly from boot to boot (10 GB in one pool simulator on 27 Nov 2026).
# The symbolication cache is emptied whenever a pool simulator is shut down
# after a run. The poster store is emptied only once it passes 2 GB: an empty
# store makes the next boot render every poster again, about 1,200 snapshots
# with several poster extensions at full CPU each, and emptying it after
# every run did that on every boot, pushing the Mac's one-minute load average
# (runnable threads, as `uptime` shows it) past 400 on 27 Nov 2026.
POSTER_STORE_LIMIT_KB=2097152
clear_rebuilt_caches() {
  [ -n "$1" ] || return 0
  local data="$HOME/Library/Developer/CoreSimulator/Devices/$1/data"
  local symbols="$data/Library/Caches/com.apple.coresymbolicationd"
  local posters="$data/Library/Application Support/PRBPosterExtensionDataStore"
  if [ -d "$symbols" ]; then rm -rf "${symbols:?}"/* 2>/dev/null || true; fi
  if [ -d "$posters" ]; then
    local size
    size=$(du -sk "$posters" 2>/dev/null | cut -f1)
    if [ "${size:-0}" -gt "$POSTER_STORE_LIMIT_KB" ]; then rm -rf "${posters:?}"/* 2>/dev/null || true; fi
  fi
}

# SwiftUI builds its accessibility tree only while the simulator has
# application accessibility switched on; UIKit views answer either way. The
# reference tests that compare a screen before and after its port to UIKit read
# that tree, so with the setting off every SwiftUI capture comes back empty and
# reads as a screen that lost its content. Pool simulators had it on or off
# depending on which tools had touched them, so every claim boots its
# simulator and switches it on. The claimed UDID is this script's only output,
# so a failure is reported on stderr.
boot_with_app_accessibility() {
  local u="$1"
  # bootstatus -b boots the simulator if needed and returns once it is up;
  # `simctl spawn` needs a running simulator.
  xcrun simctl bootstatus "$u" -b >/dev/null 2>&1 || true
  if ! { xcrun simctl spawn "$u" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true \
      && xcrun simctl spawn "$u" defaults write com.apple.Accessibility AccessibilityEnabled -bool true; } >/dev/null 2>&1; then
    echo "warning: couldn't switch on application accessibility on $u; SwiftUI accessibility reads there come back empty" >&2
  fi
}

# SwiftUI builds its accessibility tree only while the simulator has
# application accessibility switched on; UIKit views answer either way. The
# reference tests that compare a screen before and after its port to UIKit read
# that tree, so with the setting off every SwiftUI capture comes back empty and
# reads as a screen that lost its content. Pool simulators had it on or off
# depending on which tools had touched them, so every claim boots its
# simulator and switches it on. The claimed UDID is this script's only output,
# so a failure is reported on stderr.
boot_with_app_accessibility() {
  local u="$1"
  # bootstatus -b boots the simulator if needed and returns once it is up;
  # `simctl spawn` needs a running simulator.
  xcrun simctl bootstatus "$u" -b >/dev/null 2>&1 || true
  if ! { xcrun simctl spawn "$u" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool true \
      && xcrun simctl spawn "$u" defaults write com.apple.Accessibility AccessibilityEnabled -bool true; } >/dev/null 2>&1; then
    echo "warning: couldn't switch on application accessibility on $u; SwiftUI accessibility reads there come back empty" >&2
  fi
}

# A claim whose recorded owner process no longer exists was never released,
# for example because the run was killed with a signal its EXIT trap can't
# catch. Each claim request frees such a slot and shuts its simulator down,
# rather than leaving both until the staleness window ends. A claim made
# without an owner pid still waits for that window.
#
# An owner counts as gone only when the system answers "No such process" to
# `kill -0`, which sends no signal and only asks whether the process exists.
# Any other failure, such as a sandbox refusing to ask about a process outside
# it, means the caller can't tell, and the claim is kept. `ps` can't be used
# for this: it is setuid, so it can't run inside a macOS sandbox at all, and
# agents' sandboxed runs then took live claims for dead ones and shut down a
# simulator another run was testing on. `kill -0` works from those sandboxes,
# so a sandboxed run frees a dead run's claim too.
owner_gone() {
  local answer
  answer="$(kill -0 "$1" 2>&1)" && return 1
  case "$answer" in
    *"No such process"*) return 0 ;;
    *) return 1 ;;
  esac
}

reap_dead() {
  [ -d "$CLAIM_ROOT" ] || return 0
  for i in $(seq 1 "$POOL_SIZE"); do
    local pid_file="$CLAIM_ROOT/$i/pid"
    [ -f "$pid_file" ] || continue
    local pid; pid="$(cat "$pid_file")"
    if [ -n "$pid" ] && owner_gone "$pid"; then
      local u; u="$(udid_for_slot "$i")"
      [ -n "$u" ] && xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
      clear_rebuilt_caches "$u"
      rm -rf "${CLAIM_ROOT:?}/$i"
    fi
  done
}

# A pool simulator left booted with no claim, such as one whose claim was
# reaped as stale, keeps using memory and CPU until someone shuts it down.
# Each free slot is taken for a moment while it is checked, so a claim made by
# another run at the same time is never shut down.
shutdown_unclaimed() {
  for i in $(seq 1 "$POOL_SIZE"); do
    if mkdir "$CLAIM_ROOT/$i" 2>/dev/null; then
      if [ "$(state_for_slot "$i")" = Booted ]; then
        xcrun simctl shutdown "$(udid_for_slot "$i")" >/dev/null 2>&1 || true
      fi
      rm -rf "$CLAIM_ROOT/$i"
    fi
  done
}

cmd_claim() {
  local owner="${1:?owner label required}"
  local owner_pid="${2:-}"
  load_pool
  mkdir -p "$CLAIM_ROOT"
  reap_stale
  reap_dead
  shutdown_unclaimed

  # An owner that already holds a slot gets the same one back, so a retried
  # claim inside one task does not consume a second simulator.
  for i in $(seq 1 "$POOL_SIZE"); do
    if [ -f "$CLAIM_ROOT/$i/owner" ] && [ "$(cat "$CLAIM_ROOT/$i/owner")" = "$owner" ]; then
      if [ -n "$owner_pid" ]; then echo "$owner_pid" > "$CLAIM_ROOT/$i/pid"; fi
      local u; u="$(udid_for_slot "$i")"
      if [ -z "$u" ] && [ "$SIM_DEVICE" = iphone ]; then
        ensure_pool
        u="$(udid_for_slot "$i")"
      fi
      if [ -n "$u" ]; then
        boot_with_app_accessibility "$u"
        echo "$u"; return 0
      fi
    fi
  done

  if [ "$SIM_DEVICE" = iphone ]; then ensure_pool; fi
  for i in $(seq 1 "$POOL_SIZE"); do
    if mkdir "$CLAIM_ROOT/$i" 2>/dev/null; then
      if [ -n "$owner_pid" ]; then echo "$owner_pid" > "$CLAIM_ROOT/$i/pid"; fi
      if [ "$SIM_DEVICE" = ipad ]; then
        # Only the slot holder may create the iPad. Refresh in case a claim
        # created it and released the slot after our first snapshot.
        refresh_devices
        ensure_pool
      fi
      local u; u="$(udid_for_slot "$i")"
      if [ -z "$u" ]; then rm -rf "$CLAIM_ROOT/$i"; continue; fi
      echo "$owner" > "$CLAIM_ROOT/$i/owner"
      boot_with_app_accessibility "$u"
      echo "$u"; return 0
    fi
  done

  echo "all $POOL_SIZE simulators are claimed; run 'status' to see by whom" >&2
  exit 1
}

cmd_release() {
  local owner="${1:?owner label required}"
  for i in $(seq 1 "$POOL_SIZE"); do
    if [ -f "$CLAIM_ROOT/$i/owner" ] && [ "$(cat "$CLAIM_ROOT/$i/owner")" = "$owner" ]; then
      load_pool
      local u; u="$(udid_for_slot "$i")"
      xcrun simctl shutdown "$u" >/dev/null 2>&1 || true
      clear_rebuilt_caches "$u"
      rm -rf "$CLAIM_ROOT/$i"
      echo "released slot $i"
      return 0
    fi
  done
  echo "no slot held by $owner"
}

cmd_status() {
  load_pool
  if [ "$SIM_DEVICE" = iphone ]; then ensure_pool; fi
  reap_stale
  for i in $(seq 1 "$POOL_SIZE"); do
    local u; u="$(udid_for_slot "$i")"
    if [ -f "$CLAIM_ROOT/$i/owner" ]; then
      echo "slot $i  $u  held by $(cat "$CLAIM_ROOT/$i/owner")"
    else
      echo "slot $i  $u  free"
    fi
  done
}

case "${1:-status}" in
  claim)   shift; cmd_claim "$@" ;;
  release) shift; cmd_release "$@" ;;
  status)  cmd_status ;;
  *) echo "usage: $0 {claim <owner>|release <owner>|status}" >&2; exit 2 ;;
esac
