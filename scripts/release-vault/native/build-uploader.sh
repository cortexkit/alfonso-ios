#!/bin/bash
# Builds, signs, checks and installs the TestFlight uploader for this user:
#
#   build-uploader.sh           generate the project, build Release, check the
#                               signed app, then install it
#   build-uploader.sh --check   check the installed app and change nothing
#
# It never runs the uploader, so it never asks the vault for anything.
set -euo pipefail

BUNDLE_ID=io.cortexkit.alfonso.release-uploader
TEAM=5R5846NBPW
NAME=AlfonsoUploader
# The same requirement asc_client.py verifies before it runs the program.
REQUIREMENT="identifier \"$BUNDLE_ID\" and anchor apple generic and certificate leaf[subject.OU] = \"$TEAM\""
CODESIGN=/usr/bin/codesign

fail() {
  echo "error: $1" >&2
  exit 1
}

# The home folder of this user in the user database. HOME can name another one.
home_folder() {
  /usr/bin/python3 -c 'import os, pwd; print(pwd.getpwuid(os.geteuid()).pw_dir)'
}

# Whether the entitlements in the property list $1 are the ones this app needs.
check_entitlements() {
  /usr/bin/python3 - "$1" "$BUNDLE_ID" "$TEAM" <<'PY'
import plistlib, sys

path, bundle, team = sys.argv[1:]
try:
    with open(path, 'rb') as source:
        held = plistlib.load(source)
except Exception:
    sys.exit('error: could not read the entitlements')
required = {
    # The Keychain group depends on both identifiers: macOS compares them with
    # the provisioning profile before it grants the group.
    'com.apple.application-identifier': f'{team}.{bundle}',
    'com.apple.developer.team-identifier': team,
    'keychain-access-groups': [f'{team}.{bundle}'],
}
for key, value in required.items():
    if held.get(key) != value:
        sys.exit(f'error: wrong or missing entitlement {key}')
# With it, any program of this user could read the tokens from memory.
for key in ('get-task-allow', 'com.apple.security.get-task-allow'):
    if key in held:
        sys.exit(f'error: the app carries {key}')
PY
}

# Checks the signed app at $1 without changing it.
check_app() {
  local app="$1" details flags scratch status=0
  local program="$app/Contents/MacOS/$NAME"
  if [[ -L "$app" || ! -d "$app" ]]; then fail "no app at $app"; fi
  if [[ -L "$program" || ! -f "$program" ]]; then fail "no program in $app"; fi
  "$CODESIGN" --verify --strict -R "=$REQUIREMENT" "$app" 2>/dev/null \
    || fail "the signature is not valid for $BUNDLE_ID of team $TEAM"
  details=$("$CODESIGN" --display --verbose=4 "$app" 2>&1) || fail "could not read the signature"
  grep -qxF "Identifier=$BUNDLE_ID" <<<"$details" || fail "wrong identifier"
  grep -qxF "TeamIdentifier=$TEAM" <<<"$details" || fail "wrong team"
  flags=$(sed -nE 's/^CodeDirectory .* flags=0x[0-9a-f]+\(([a-z,-]*)\).*/\1/p' <<<"$details")
  [[ ",$flags," == *,runtime,* ]] || fail "the hardened runtime is off"
  scratch=$(mktemp) || fail "no scratch file for the entitlements"
  "$CODESIGN" --display --entitlements - --xml "$app" >"$scratch" 2>/dev/null || status=1
  if [[ "$status" == 0 ]]; then check_entitlements "$scratch" || status=1; fi
  rm -f "$scratch"
  [[ "$status" == 0 ]] || fail "the entitlements are not the expected ones"
  echo "==> checked $app: identifier, team, signature, hardened runtime and Keychain group"
}

# Puts the checked app $1 at $2 in one rename. An app already there is swapped
# out in the same step, so callers always find one complete app.
install_app() {
  local app="$1" target="$2" folder staged
  folder=$(dirname "$target")
  if [[ -L "$folder" || -L "$target" ]]; then fail "$target must not lead through a symbolic link"; fi
  if [[ -e "$target" && ! -d "$target" ]]; then fail "$target is not an app"; fi
  mkdir -p "$folder"
  chmod 700 "$folder"
  staged=$(mktemp -d "$folder/.new.XXXXXX") || fail "could not write to $folder"
  # Runs in a subshell so that a failed check still removes the copy.
  if ! (/usr/bin/ditto "$app" "$staged/$NAME.app" && check_app "$staged/$NAME.app" >/dev/null); then
    rm -rf "$staged"
    fail "the copy to install did not pass its check"
  fi
  if ! /usr/bin/python3 - "$staged/$NAME.app" "$target" <<'PY'
import ctypes, os, sys

RENAME_SWAP, RENAME_EXCL, AT_FDCWD = 2, 4, -2
source, target = map(os.fsencode, sys.argv[1:])
libc = ctypes.CDLL(None, use_errno=True)
flags = RENAME_SWAP if os.path.lexists(target) else RENAME_EXCL
if libc.renameatx_np(AT_FDCWD, source, AT_FDCWD, target, ctypes.c_uint(flags)):
    sys.exit(f'error: {os.strerror(ctypes.get_errno())}')
PY
  then
    rm -rf "$staged"
    fail "could not put the app in place; an earlier one is unchanged"
  fi
  rm -rf "$staged"
  echo "==> installed $target"
}

build_app() {
  local here="$1" root
  root=$(git -C "$here" rev-parse --show-toplevel)
  # shellcheck source=/dev/null
  source "$root/scripts/developer-dir.sh"
  cd "$root"
  # shellcheck source=/dev/null
  source "$root/scripts/build-env.sh"
  rm -rf "$here/App/build"
  xcodegen generate --quiet --spec "$here/App/project.yml" --project "$here/App"
  xcodebuild -quiet -project "$here/App/$NAME.xcodeproj" -scheme "$NAME" -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$here/App/build" \
    ${XCODE_SANDBOX_ARGS[@]+"${XCODE_SANDBOX_ARGS[@]}"} build
}

main() {
  local here home target
  home=$(home_folder)
  [[ "$home" == /* ]] || fail "no home folder in the user database"
  target="$home/Library/Application Support/Alfonso Release/$NAME.app"
  if [[ $# == 1 && "$1" == --check ]]; then
    check_app "$target"
    return
  fi
  [[ $# == 0 ]] || fail "usage: build-uploader.sh [--check]"
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
  (build_app "$here")
  check_app "$here/App/build/Build/Products/Release/$NAME.app"
  install_app "$here/App/build/Build/Products/Release/$NAME.app" "$target"
  check_app "$target"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
