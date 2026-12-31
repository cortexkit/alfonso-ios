# Sourced by the scripts that boot a simulator for the tests. simslim (https://github.com/MobAI-App/simslim, MIT)
# switches off the background services that no test needs, such as Siri, Spotlight and the wallpapers. On GitHub's
# machines, which have 7 GB of memory, the simulator then takes 1.4 GB instead of 4.4, nothing is swapped out, and a
# part of the suite takes a third less time (31 December 2026). Push, the photo library, universal links and iCloud
# don't work in such a simulator.
#
# ALFONSO_SIMSLIM names the program. Without it a simulator stays as it comes.

SIMSLIM_VERSION=0.19.2
SIMSLIM_SHA256=a9cc1429d03f6a26094ae8112bb4fc4b94c39e87ee6512729048f9ea95e11e06

# Puts the program into the folder "$1" and sets ALFONSO_SIMSLIM. When it can't be fetched, the tests still run, only
# slower. A file other than the one named above is never started and ends the run.
fetch_simslim() {
  local file="$1/simslim.tar.gz"
  mkdir -p "$1/simslim-$SIMSLIM_VERSION"
  if ! curl -fsSL --retry 3 --max-time 120 -o "$file" \
    "https://github.com/MobAI-App/simslim/releases/download/v$SIMSLIM_VERSION/simslim-v$SIMSLIM_VERSION-macos-arm64.tar.gz"; then
    echo "warning: couldn't fetch simslim, so the simulator keeps all its background services" >&2
    return 0
  fi
  if ! echo "$SIMSLIM_SHA256  $file" | shasum -a 256 -c - >/dev/null; then
    echo "error: simslim $SIMSLIM_VERSION isn't the file that scripts/lib/slim-simulator.sh names" >&2
    return 1
  fi
  tar -xzf "$file" -C "$1/simslim-$SIMSLIM_VERSION"
  ALFONSO_SIMSLIM="$(find "$1/simslim-$SIMSLIM_VERSION" -type f -name simslim | head -1)"
  export ALFONSO_SIMSLIM
}

# Switches the services off in a simulator that is shut down. They stay off until `simslim off <udid>`.
slim_simulator() {
  [ -n "${ALFONSO_SIMSLIM:-}" ] || return 0
  case "$(xcrun simctl list devices booted)" in *"$1"*) return 0 ;; esac
  "$ALFONSO_SIMSLIM" on "$1" --no-boot >/dev/null \
    || echo "warning: simslim couldn't switch off the background services of $1" >&2
}
