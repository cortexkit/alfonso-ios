#!/usr/bin/env bash
# Build, sign, and ship the current commit to TestFlight.
#
# Every App Store Connect request uses a short-lived token that a signed program
# on this computer gets from CortexKit's vault (scripts/asc_client.py). No Apple
# key lies in a file. docs/releasing.md describes the release.
#
# The App Store Connect app record must already exist: Apple's API refuses to
# create one ("the resource 'apps' does not allow CREATE"), so that step is
# web-UI only and happens once per app, not once per release.
#
# Usage: scripts/testflight-release.sh <build-number>
#        scripts/testflight-release.sh --check
# The same build number again continues an interrupted release where it stopped.
# --check only reads: it archives, tags and uploads nothing.
# Set ALFONSO_PRIVATE_APPLE_CHECK=1 to opt this archive into the private Apple check.
set -euo pipefail

fail() {
  echo "error: $1" >&2
  shift
  for line in "$@"; do echo "       $line" >&2; done
  exit 1
}

# Python's compiled files would show up as uncommitted changes in the checkout.
export PYTHONDONTWRITEBYTECODE=1

cd "$(dirname "$0")/.."
HERE=$(pwd -P)

# Either every tool is the real one, or every tool is a stand-in from the
# wrapper test's throwaway fixture. A fixture that is named but incomplete stops
# here: falling back to a real tool would let a test build, sign or contact Apple.
if [[ -n "${ALFONSO_OFFLINE_FIXTURE+set}" ]]; then
  [[ -n "$ALFONSO_OFFLINE_FIXTURE" ]] || fail 'ALFONSO_OFFLINE_FIXTURE is set but names no fixture'
  FIXTURE=$(cd "$ALFONSO_OFFLINE_FIXTURE" && pwd -P) || fail 'offline release fixture not found'
  for entry in bin home origins scratch work; do
    [[ -d "$FIXTURE/$entry" && ! -L "$FIXTURE/$entry" ]] || fail "invalid fixture directory: $entry"
  done
  FIXTURE_BIN="$FIXTURE/bin"
  for tool in asc_release.py codesign PlistBuddy xcodebuild xcodegen; do
    [[ -f "$FIXTURE_BIN/$tool" && -x "$FIXTURE_BIN/$tool" && ! -L "$FIXTURE_BIN/$tool" ]] \
      || fail "missing fixture stand-in: $tool"
  done
  export HOME="$FIXTURE/home" TMPDIR="$FIXTURE/scratch" GIT_ALLOW_PROTOCOL=file
  export PATH="$FIXTURE_BIN:/usr/bin:/bin:/usr/sbin:/sbin"
  XCODEBUILD="$FIXTURE_BIN/xcodebuild"
  XCODEGEN="$FIXTURE_BIN/xcodegen"
  PLISTBUDDY="$FIXTURE_BIN/PlistBuddy"
  CODESIGN="$FIXTURE_BIN/codesign"
  ASC_RELEASE="$FIXTURE_BIN/asc_release.py"
  WORK="$FIXTURE/scratch"
  APP_ID="${ASC_APP_ID:?the fixture must specify an app number}"
  TESTER_EMAIL="${ASC_TESTER_EMAIL:?the fixture must specify a tester address}"
else
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  XCODEBUILD=$(command -v xcodebuild) || fail 'xcodebuild not found'
  XCODEGEN=$(command -v xcodegen) || fail 'xcodegen not found'
  PLISTBUDDY=/usr/libexec/PlistBuddy
  CODESIGN=/usr/bin/codesign
  # In a release this script runs from the pinned checkout, so this is the
  # App Store Connect code of the commit being shipped.
  ASC_RELEASE="$HERE/scripts/asc_release.py"
  WORK=/tmp
  APP_ID="${ASC_APP_ID:-6794609541}"
  # The person who gets each build. The address stays out of the repository: set it once
  # with `git config alfonso.testerEmail <address>`, which every worktree shares.
  TESTER_EMAIL="${ASC_TESTER_EMAIL:-$(git -C "$HERE" config --get alfonso.testerEmail || true)}"
  [ -n "$TESTER_EMAIL" ] || fail 'set the tester address: git config alfonso.testerEmail <address>'
fi

PROFILE="${ASC_PROFILE:-Alfonso App Store}"
EXTENSION_PROFILE="${ASC_EXTENSION_PROFILE:-Alfonso Notifications App Store}"
SHARE_PROFILE="${ASC_SHARE_PROFILE:-Alfonso Share App Store}"
# Scratch space for one run. Nothing here is needed to resume an upload: the
# export a reservation was made with is kept under the home folder instead
# (PENDING_IPA below), because /tmp does not reliably survive a restart.
ARCHIVE="$WORK/Alfonso.xcarchive"
EXPORT_DIR="$WORK/AlfonsoExport"
EXPORT_OPTIONS="$WORK/ExportOptions.plist"
# One fixed path for every release: Xcode keys its derived data on the
# project's path, so a new path per build would start each archive cold and
# leave several gigabytes behind every time. Releases already share one
# archive path, so they never run two at once.
STAGE="$WORK/alfonso-release"

# REQUIRED, deliberately, with no default.
#
# It used to fall back to a timestamp, on the reasoning that a unique number
# beats reading the last one back from the server. It is unique, and it is also
# twelve digits nobody can hold in their head — and because Apple only accepts a
# build number ABOVE the highest already uploaded in a version, one accidental
# timestamp permanently forecloses the short numbers beneath it.
#
# A default that is usually wrong is worse than no default, because the day it is
# taken is the day nobody meant to take it.
BUILD_NUMBER="${1:?usage: testflight-release.sh <build-number> or --check   (the next number after the last build; there is no default)}"
if [[ $# != 1 || ! "$BUILD_NUMBER" =~ ^(--check|[0-9]+)$ || ! "$APP_ID" =~ ^[0-9]+$ ]]; then
  fail 'expected a numeric app, and one build number or --check'
fi
LOCK="$HOME/.appstoreconnect/alfonso-release.lock"

# The transport SDK is a LOCAL PATH dependency, so the shipped binary is
# determined by two trees rather than one, and neither is recorded anywhere by
# the build itself. Uncommitted changes in either would produce a build that
# exists in no commit and cannot be reconstructed later — which matters most
# for the build a user reports a bug against.
SDK_DIR="$(cd ../subconscious 2>/dev/null && pwd -P || true)"
if [[ -z "$SDK_DIR" ]]; then
  echo "error: transport SDK checkout not found at ../subconscious" >&2
  exit 1
fi

# A fixture's checkouts and origins must be its own throwaway ones too. Check the
# effective fetch and push URLs, including any Git URL rewrites.
if [[ -n "${ALFONSO_OFFLINE_FIXTURE+set}" ]]; then
  if [[ "$HERE" != "$FIXTURE/work/alfonso-ios" && "$HERE" != "$STAGE/alfonso-ios" ]]; then
    fail 'the app is not a checkout in the offline release fixture'
  fi
  [[ "$SDK_DIR" == "${HERE%/*}/subconscious" ]] || fail 'the SDK is not a checkout in the offline release fixture'
  for origin in app sdk; do
    [[ -d "$FIXTURE/origins/$origin.git" && ! -L "$FIXTURE/origins/$origin.git" ]] \
      || fail "missing fixture origin: $origin"
  done
  if [[ "$(git remote get-url --all origin)" != "file://$FIXTURE/origins/app.git" \
     || "$(git remote get-url --push --all origin)" != "file://$FIXTURE/origins/app.git" \
     || "$(git -C "$SDK_DIR" remote get-url --all origin)" != "file://$FIXTURE/origins/sdk.git" ]]; then
    fail 'both origins must point to bare repositories in the offline release fixture'
  fi
fi

# Everything --check does: read this app, its versions and its build numbers.
if [[ "$BUILD_NUMBER" == --check ]]; then
  exec "$ASC_RELEASE" check "$APP_ID"
fi
echo "==> build number $BUILD_NUMBER"

# BUILD FROM PINNED COPIES, NOT FROM THE CHECKOUTS.
#
# The SDK checkout at ../subconscious is shared: the seat that owns the SDK
# fast-forwards it to its own pushes, at any moment. The build reads that
# directory from disk, so a push landing mid-release changes the SDK under the
# archive, and the SDK commit recorded below can differ from the bytes that
# were compiled. That happened on build 207, which recorded a commit
# pushed while it was archiving. The same holds for this repo, which other
# work can move while a release runs.
#
# So both commits are fixed here, and everything else (the release checks,
# the tag, the archive, the upload, the ledger line) runs in detached
# worktrees made at exactly those commits, side by side so the project's
# relative SDK path resolves to the pinned copy. The script re-runs itself
# from the pinned app tree, so the release logic that runs is also the one at
# the commit shipped.
#
# ALFONSO_RELEASE_STAGED marks that pinned run. It is only ever set by this
# block, so any value found here, including 0 or an empty string, was
# inherited from somewhere else; the pinned run below refuses it unless every
# part of the pinning checks out, before it does anything.
if [[ -z "${ALFONSO_RELEASE_STAGED+set}" ]]; then
  # The app tree is checked whole; the SDK repo is checked only under the Swift
  # package this app actually compiles. That repo holds unrelated crates other
  # seats work in continuously, and refusing to ship because someone else has an
  # edit open in one of them would block releases over files no build consumes —
  # a guard that fires on the wrong thing gets disabled, and then it guards
  # nothing. A status that cannot be read is a failure, not a clean tree: it
  # prints nothing either way.
  app_changes=$(git -C . status --porcelain) \
    || fail "could not read the status of $(pwd -P)"
  if [[ -n "$app_changes" ]]; then
    echo "error: $(git -C . rev-parse --show-toplevel) has uncommitted changes" >&2
    echo "       a shipped build must be reconstructible from commits alone" >&2
    exit 1
  fi
  sdk_changes=$(git -C "$SDK_DIR" status --porcelain -- clients/subc-client-swift) \
    || fail "could not read the status of $SDK_DIR"
  if [[ -n "$sdk_changes" ]]; then
    echo "error: the Swift SDK package has uncommitted changes" >&2
    echo "       (clients/subc-client-swift in $SDK_DIR)" >&2
    echo "       a shipped build must be reconstructible from commits alone" >&2
    exit 1
  fi

  # Archive, export and pinned worktrees are shared by every invocation. Keep
  # the lock in the outer shell until its EXIT trap has removed the worktrees.
  # The pinned run inherits this descriptor and checks that it holds the lock.
  mkdir -p "$HOME/.appstoreconnect"
  exec 9>"$LOCK"
  python3 -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' || {
    echo 'error: could not take the TestFlight release lock' >&2
    exit 1
  }
  PIN_APP="$(git rev-parse --verify 'HEAD^{commit}')"
  PIN_SDK="$(git -C "$SDK_DIR" rev-parse --verify 'HEAD^{commit}')"
  # Only the EXIT trap supplies a status. macOS bash 3.2 can supply 0
  # after an unbound variable, so require a separate completion mark.
  finished=0
  unstage() {
    git worktree remove --force "$STAGE/alfonso-ios" 2>/dev/null || true
    git -C "$SDK_DIR" worktree remove --force "$STAGE/subconscious" 2>/dev/null || true
    rm -rf "$STAGE"
    if [ "${1:-1}" -eq 0 ] && [ "$finished" != 1 ]; then
      echo "error: the release stopped before it finished" >&2
      exit 1
    fi
  }
  unstage
  mkdir -p "$STAGE"
  trap 'unstage "$?"' EXIT
  git worktree add --detach --quiet "$STAGE/alfonso-ios" "$PIN_APP"
  git -C "$SDK_DIR" worktree add --detach --quiet "$STAGE/subconscious" "$PIN_SDK"
  echo "==> pinned app ${PIN_APP:0:12} and sdk ${PIN_SDK:0:12} in $STAGE"
  # Not exec: the trap above must run after the pinned release finishes, to
  # remove the worktrees it built from.
  status=0
  ALFONSO_RELEASE_STAGED="$PIN_APP:$PIN_SDK" bash "$STAGE/alfonso-ios/scripts/testflight-release.sh" "$BUILD_NUMBER" \
    || status=$?
  finished=1
  exit "$status"
fi

# From here on this is the pinned run. Before anything with an effect, check
# that it is the one the block above started: the marker names the two pinned
# commits, both trees are the clean detached worktrees at exactly those
# commits in the stage, and descriptor 9 is the release lock, held.
PIN_APP="${ALFONSO_RELEASE_STAGED%%:*}"
PIN_SDK="${ALFONSO_RELEASE_STAGED#*:}"
if [[ ! "$ALFONSO_RELEASE_STAGED" =~ ^[0-9a-f]{40}([0-9a-f]{24})?:[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
  fail "ALFONSO_RELEASE_STAGED is set, but not by this script's pinning step" \
    "unset it and run scripts/testflight-release.sh <build-number> from your checkout"
fi
# Probe with a fresh descriptor first: if it can take the lock, nobody holds
# it. Then descriptor 9 can take it only if it is the descriptor holding it.
if ! python3 - "$LOCK" <<'PY'
import fcntl, os, sys
try:
    held = os.fstat(9)
    probe = os.open(sys.argv[1], os.O_RDONLY)
except OSError:
    raise SystemExit(1)
if (held.st_dev, held.st_ino) != (os.fstat(probe).st_dev, os.fstat(probe).st_ino):
    raise SystemExit(1)
try:
    fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    pass
else:
    raise SystemExit(1)
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    raise SystemExit(1)
PY
then
  fail "the pinned release does not hold the release lock" \
    "run scripts/testflight-release.sh <build-number> from your checkout"
fi
# Exact locations, physical paths on both sides: /tmp is a link on macOS.
expected_app=$(cd "$STAGE/alfonso-ios" 2>/dev/null && pwd -P) \
  || fail "the pinned app tree is missing from $STAGE"
expected_sdk=$(cd "$STAGE/subconscious" 2>/dev/null && pwd -P) \
  || fail "the pinned SDK tree is missing from $STAGE"
# Succeeds only for the top of a clean worktree at $2, with HEAD detached
# there (symbolic-ref exits 1 for a detached HEAD, and higher on an error).
pinned_at() {
  local top head changes detached=0
  top=$(git -C "$1" rev-parse --show-toplevel) || return 1
  [[ "$top" == "$1" ]] || return 1
  git -C "$1" symbolic-ref -q HEAD >/dev/null || detached=$?
  [[ "$detached" == 1 ]] || return 1
  head=$(git -C "$1" rev-parse --verify 'HEAD^{commit}') || return 1
  [[ "$head" == "$2" ]] || return 1
  changes=$(git -C "$1" status --porcelain) || return 1
  [[ -z "$changes" ]]
}
if [[ "$(pwd -P)" != "$expected_app" || "$SDK_DIR" != "$expected_sdk" ]] \
    || ! pinned_at "$expected_app" "$PIN_APP" || ! pinned_at "$expected_sdk" "$PIN_SDK"; then
  fail "the pinned trees are not clean detached copies of app ${PIN_APP:0:12} and sdk ${PIN_SDK:0:12}" \
    "in $STAGE; run scripts/testflight-release.sh <build-number> from your checkout"
fi
APP_COMMIT="$PIN_APP"
SDK_COMMIT="$PIN_SDK"

RECEIPT="$HOME/.appstoreconnect/upload-$APP_ID-$BUILD_NUMBER.json"
# A second export of the same commit is not byte-identical. An interrupted
# upload must use the existing export, verified again below and against the
# SHA-256 and source revisions in the receipt. That export is kept per app and
# build in a private folder under the home folder, so a resume needs neither
# the archive nor anything else in /tmp.
PENDING_DIR="$HOME/.appstoreconnect/exports/$APP_ID-$BUILD_NUMBER"
PENDING_IPA="$PENDING_DIR/Alfonso.ipa"

# Everything after a confirmed upload. An uploaded build is NOT an installable
# one: it still needs its export compliance declared and an assignment to the
# tester, and Apple cannot accept either until processing finishes. That gap used
# to be closed by remembering to run a second script afterwards, which worked
# twelve times and then did not: a build sat uploaded and unusable for ninety
# minutes while the release had already reported itself done. So the release
# finishes what it started, and running it again for the same build continues here.
finish_release() {
  # Apple has confirmed the upload of the exact bytes the receipt names, and
  # nothing after this reads the export, so the kept copy goes. Only that one
  # file: it must still be the regular file that was uploaded, and its folder
  # goes only if nothing else is in it. A leftover never holds up the tester.
  python3 - "$PENDING_IPA" "$RECEIPT" <<'PY' || echo "WARNING: couldn't remove $PENDING_IPA"
import hashlib, json, os, stat, sys

ipa, receipt = sys.argv[1:]
if not os.path.lexists(ipa):
    raise SystemExit
with open(receipt) as f:
    digest = json.load(f)['source']['sha256']
if not stat.S_ISREG(os.lstat(ipa).st_mode):
    raise SystemExit(f'{ipa} is no longer the uploaded file; left in place')
with open(ipa, 'rb') as f:
    if hashlib.sha256(f.read()).hexdigest() != digest:
        raise SystemExit(f'{ipa} is no longer the uploaded file; left in place')
os.unlink(ipa)
try:
    os.rmdir(os.path.dirname(ipa))
except OSError:
    pass
PY
  "$ASC_RELEASE" finish "$APP_ID" "$BUILD_NUMBER" "$TESTER_EMAIL"
  # Lists the crash reports testers sent from TestFlight since the previous
  # release, so a crash on a recent build can't go unseen between releases. Only
  # informational: failing to read them doesn't undo the assignment above.
  "$ASC_RELEASE" crashes "$APP_ID" "$BUILD_NUMBER" \
    || echo "WARNING: couldn't read the TestFlight crash reports"
}

# Check the App Store Connect code of the commit being shipped, then find out
# where this build number stands. That stops here, before a tag or an archive, for
# an unreadable ledger, for a number that is already recorded without a matching
# receipt, and for an upload that was reserved from other commits.
python3 -B scripts/test-asc-release.py
NEXT_STEP=$("$ASC_RELEASE" progress "$APP_ID" "$BUILD_NUMBER" "$APP_COMMIT" "$SDK_COMMIT")
"$ASC_RELEASE" preflight "$APP_ID"
if [[ "$NEXT_STEP" == finish ]]; then
  echo "==> build $BUILD_NUMBER is already uploaded; finishing it"
  finish_release
  exit 0
fi
[[ "$NEXT_STEP" == upload ]] || fail "unknown next step for build $BUILD_NUMBER"

# The app carries the license texts of the software inside it. Nothing is pushed or
# built when that list was written for other packages than the ones this commit pins.
scripts/licenses.sh pins || fail "the license list isn't current" "see licenses/README.md"

# The app builds against the SDK's master, so the pinned SDK commit must be on
# origin's master as it is now, not only in the shared checkout: otherwise the
# ledger records an SDK commit nobody else can resolve. Fetched into the pinned
# worktree, whose FETCH_HEAD is its own, and without updating any shared ref,
# so no other checkout of the SDK changes.
#
# Here and below, 9>&- keeps the lock's descriptor from git and Xcode. Either can
# leave a helper running in the background, and a helper that inherited the
# descriptor would hold the lock after this release has ended.
git -C "$SDK_DIR" fetch --quiet --no-tags --refmap= origin refs/heads/master 9>&- \
  || fail "could not fetch the SDK's origin master"
SDK_MASTER=$(git -C "$SDK_DIR" rev-parse --verify 'FETCH_HEAD^{commit}') \
  || fail "could not read the SDK's fetched origin master"
if ! git -C "$SDK_DIR" merge-base --is-ancestor "$SDK_COMMIT" "$SDK_MASTER"; then
  fail "sdk ${SDK_COMMIT:0:12} is not on the SDK's origin master (${SDK_MASTER:0:12})" \
    "push it to master first: a shipped build must be reconstructible by someone who is not this laptop"
fi
echo "==> sdk ${SDK_COMMIT:0:12} is on origin master"

# Committed is not the same as durable. A push that fails on auth leaves the
# commit looking entirely normal — git log shows it, the tree is clean — and the
# only tell is that origin does not have it. For a release that matters more
# than usual: the build number recorded below is a CLAIM ABOUT WHAT IS ON
# ORIGIN, so shipping from an unpushed commit records provenance nobody else can
# resolve.
#
# The commit doesn't have to be on main yet. A release ships first, and the same
# commit lands on main through the CI train alongside it, so a TestFlight never
# waits for CI. The commit is pushed as a tag named for the build: a tag starts
# no CI run (the test workflow runs on main and train branches only), and it
# outlives the train branch, which is deleted once it lands. A build number
# names one commit, so a tag that already names another commit stops the
# release. The remote is then asked what the tag names, rather than trusting
# the push's exit, since commit and push fail independently and only one is
# loud.
TAG="testflight-$BUILD_NUMBER"
if ! git push -q origin "$APP_COMMIT:refs/tags/$TAG" 9>&-; then
  echo "error: could not push tag $TAG for ${APP_COMMIT:0:12}" >&2
  echo "       if it names another commit and build $BUILD_NUMBER never uploaded," >&2
  echo "       remove it with: git push origin :refs/tags/$TAG" >&2
  exit 1
fi
remote_tag=$(git ls-remote origin "refs/tags/$TAG") || fail "could not read $TAG back from origin"
if [[ "$remote_tag" != "$APP_COMMIT"$'\t'"refs/tags/$TAG" ]]; then
  echo "error: origin's $TAG does not name app ${APP_COMMIT:0:12}" >&2
  echo "       a shipped build must be reconstructible by someone who is not this laptop" >&2
  exit 1
fi
echo "==> origin holds app ${APP_COMMIT:0:12} as $TAG"

"$XCODEGEN" generate >/dev/null 9>&-
# Regenerating can dirty the project file; that is the one exception, since it is
# derived from project.yml rather than authored.

if [[ ! -e "$RECEIPT" ]]; then
  echo "==> archiving"
  echo "    app ${APP_COMMIT:0:12}  sdk ${SDK_COMMIT:0:12}"
  rm -rf "$ARCHIVE" "$EXPORT_DIR"
  archive_settings=(
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_IDENTITY="Apple Distribution"
    DEVELOPMENT_TEAM=5R5846NBPW
  )
  if [[ "${ALFONSO_PRIVATE_APPLE_CHECK:-}" == 1 ]]; then
    archive_settings+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) ALFONSO_PRIVATE_APPLE_CHECK")
  fi
  "$XCODEBUILD" -project Alfonso.xcodeproj -scheme Alfonso \
    -sdk iphoneos -configuration Release \
    -archivePath "$ARCHIVE" -destination 'generic/platform=iOS' \
    "${archive_settings[@]}" archive 9>&- | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)"
  # No PROVISIONING_PROFILE_SPECIFIER here: a command-line value applies to EVERY
  # target, and a profile matches exactly one bundle id — so passing the app's
  # would fail the extension. Each target pins its own in project.yml.
  # The team is passed here, though: it is the same for every target, and a Swift
  # package that carries resource files gets a bundle target of its own (SubcFed's
  # pairing word list makes SubcClient_SubcFed). Such a target is generated from
  # the package, not from project.yml, so it has no team of its own, and the
  # manual signing above refuses to archive a target without one.

  # The build number reaching the BUNDLE is what Apple rejects duplicates on, and
  # it is not the same thing as the value passed to xcodebuild: a literal in the
  # Info.plist silently outranks the command-line override. Verify the archive
  # before spending an upload to discover it.
  ARCHIVED_VERSION=$("$PLISTBUDDY" -c "Print :CFBundleVersion" \
    "$ARCHIVE/Products/Applications/Alfonso.app/Info.plist") \
    || fail "could not read the build number from the archive"
  if [ "$ARCHIVED_VERSION" != "$BUILD_NUMBER" ]; then
    echo "error: archive carries build $ARCHIVED_VERSION, expected $BUILD_NUMBER" >&2
    echo "       the Info.plist is overriding CURRENT_PROJECT_VERSION" >&2
    exit 1
  fi
  echo "==> archive carries build $ARCHIVED_VERSION"
  python3 -B scripts/check-app-libraries.py "$ARCHIVE/Products/Applications/Alfonso.app" \
    || fail "the archive would end at once on a phone"
  ARCHIVED_MARKETING=$("$PLISTBUDDY" -c "Print :CFBundleShortVersionString" \
    "$ARCHIVE/Products/Applications/Alfonso.app/Info.plist") \
    || fail "could not read the marketing version from the archive"
else
  echo "==> checking the kept export before resuming build $BUILD_NUMBER"
  # The reservation was made for one file from these two commits. Resume only
  # with that file, and take its version from the file itself.
  ARCHIVED_MARKETING=$(python3 - "$RECEIPT" "$PENDING_IPA" "$APP_ID" "$BUILD_NUMBER" \
      "$APP_COMMIT" "$SDK_COMMIT" <<'PY'
import hashlib, io, json, os, plistlib, stat, sys, zipfile
from pathlib import Path

receipt, ipa, app, build, app_commit, sdk_commit = sys.argv[1:]
if not stat.S_ISREG(os.lstat(ipa).st_mode):
    raise SystemExit(f'{ipa} is not a regular file')
data = Path(ipa).read_bytes()
source = json.loads(Path(receipt).read_text())['source']
expected = dict(app=app, build=build, app_commit=app_commit, sdk_commit=sdk_commit, name='Alfonso.ipa',
                size=len(data), sha256=hashlib.sha256(data).hexdigest())
if any(source.get(key) != value for key, value in expected.items()):
    raise SystemExit('The kept export or the pinned commits differ from the ones this build was reserved for')
with zipfile.ZipFile(io.BytesIO(data)) as archive:
    plists = [name for name in archive.namelist()
              if name.count('/') == 2 and name.startswith('Payload/') and name.endswith('.app/Info.plist')]
    if len(plists) != 1:
        raise SystemExit('Expected one app in the kept export')
    info = plistlib.loads(archive.read(plists[0]))
if info.get('CFBundleVersion') != build or info.get('CFBundleShortVersionString') != source.get('version'):
    raise SystemExit('The kept export carries another version or build')
print(source['version'])
PY
  ) || fail "cannot resume build $BUILD_NUMBER from $PENDING_IPA" \
    "the receipt $RECEIPT names the exact file and commits it was reserved for" \
    "Do not delete it: Apple may already hold this build"
fi
if [[ -z "$ARCHIVED_MARKETING" ]]; then
  fail "no marketing version to check"
fi

# TestFlight groups builds by the MARKETING version and presents the highest
# group as the current one. A version that sorts BELOW something already
# uploaded therefore stops reaching the tester: the build uploads, processes and
# validates, and simply appears under an older-looking heading they have to go
# looking for. Nothing anywhere reports an error, which is why this is checked
# rather than remembered.
"$ASC_RELEASE" version "$APP_ID" "$ARCHIVED_MARKETING"

if [[ ! -e "$RECEIPT" ]]; then
  echo "==> exporting"
  cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>5R5846NBPW</string>
  <key>uploadSymbols</key><true/>
  <!-- By default Xcode picks another build number when this one is taken. It
       reserves the number at Apple during the export either way; see below. -->
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>io.cortexkit.alfonso</key><string>${PROFILE}</string>
    <!-- The notification extension is a separate bundle with its own identity,
         so it needs its own profile here. Omitting it fails the export rather
         than shipping an unsigned extension. -->
    <key>io.cortexkit.alfonso.notifications</key><string>${EXTENSION_PROFILE}</string>
    <!-- The share sheet's extension is another bundle with its own profile. -->
    <key>io.cortexkit.alfonso.share</key><string>${SHARE_PROFILE}</string>
  </dict>
</dict>
</plist>
PLIST
  EXPORT_STARTED=$(date +%s)
  "$XCODEBUILD" -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist "$EXPORT_OPTIONS" 9>&- | grep -E "error:|EXPORT (SUCCEEDED|FAILED)"
  # The upload refuses a reservation it didn't make, so Xcode's empty one goes first.
  "$ASC_RELEASE" discard-reservation "$APP_ID" "$ARCHIVED_MARKETING" "$BUILD_NUMBER" "$EXPORT_STARTED"
  # Kept outside /tmp, readable only by this account, until Apple confirms the
  # upload. A partial copy never takes the final name.
  [[ ! -L "$HOME/.appstoreconnect/exports" && ! -L "$PENDING_DIR" ]] \
    || fail "$PENDING_DIR must not be a symbolic link"
  mkdir -p "$PENDING_DIR"
  chmod 700 "$HOME/.appstoreconnect/exports" "$PENDING_DIR"
  rm -f "$PENDING_IPA.partial"
  cp "$EXPORT_DIR/Alfonso.ipa" "$PENDING_IPA.partial"
  chmod 600 "$PENDING_IPA.partial"
  mv -f "$PENDING_IPA.partial" "$PENDING_IPA"
fi

# What the exported binary actually claims, read back from the signature rather
# than from the profile in the portal. Those are different facts: the export
# resolves its profile BY NAME, and a regenerated profile keeps the name while
# taking a new id, so a stale fetch exports happily and silently omits whatever
# capability was just added. Nothing else in this pipeline would notice — the
# export succeeds, the upload succeeds, the build installs and runs, and the
# first symptom is a feature that never works on the device.
echo "==> verifying the exported entitlements"
VERIFIED_DIGEST=$(python3 - "$PENDING_IPA" "$ARCHIVED_MARKETING" "$BUILD_NUMBER" "$CODESIGN" <<'PY'
import hashlib, io, plistlib, subprocess, sys, tempfile, zipfile
from pathlib import Path

# Only the verified digest goes to the uploader. Keep progress visible.
result, sys.stdout = sys.stdout, sys.stderr

required = {
    # Shared with the notification extension. An item written without it is
    # private to the app, and the extension then cannot read what it must read.
    "keychain-access-groups": "5R5846NBPW.io.cortexkit.alfonso.shared",
    # TestFlight and the App Store serve the production APNs environment, and a
    # device token is only valid in the environment that issued it. A build
    # carrying "development" here registers successfully and receives nothing:
    # the push is accepted for delivery and dropped, which looks like a silent
    # feature rather than a signing mistake.
    "aps-environment": "production",
    # Lets a deadline ask break through Focus. Without it a notification marked
    # time-sensitive is delivered as an ordinary one: held by Focus or a
    # scheduled summary until the deadline it was about has passed, with no
    # error at signing, upload or delivery.
    "com.apple.developer.usernotifications.time-sensitive": True,
    # Lets a notification show its agent's picture where the app icon would be
    # (Apple calls these communication notifications). Without it iOS refuses
    # the extension's update and every notification shows the app icon, with
    # no error anywhere.
    "com.apple.developer.usernotifications.communication": True,
    # The folder the app shares with the notification extension, where the app
    # leaves each agent's picture for the extension to read.
    "com.apple.security.application-groups": "group.io.cortexkit.alfonso",
    # App Attest from Apple's production environment, the only one a computer
    # accepts as proof of a genuine release build. A build carrying
    # "development" here attests without error, and no computer ever marks it
    # as a production build.
    "com.apple.developer.devicecheck.appattest-environment": "production",
    # The passkey a vault recovery file names belongs to recovery.cortexkit.io,
    # and an account's own passkey to cortexkit.io. GitHub's sign-in page
    # returns to account.cortexkit.io. Without its domain here the system
    # refuses the passkey request, or never opens GitHub's page, and the person
    # learns it only when they open their recovery file or sign in. With
    # applinks, the code on a new computer opens the app from the Camera app;
    # without it the person lands on the website instead.
    "com.apple.developer.associated-domains": ["webcredentials:account.cortexkit.io",
                                               "webcredentials:recovery.cortexkit.io",
                                               "webcredentials:cortexkit.io",
                                               "applinks:cortexkit.io"],
    # Sign in with Apple, on the sign-in page and in the Diagnostics page's
    # Apple account check. Without this Apple's sheet fails at once.
    "com.apple.developer.applesignin": "Default",
}

# Entitlements only the app may carry. An extension holding Sign in with Apple
# could ask for the person's Apple account from a process with no reason to.
app_only_entitlements = ["com.apple.developer.applesignin"]

# The extension needs both of these entitlements too: it is the process that
# turns a notification into a message from its agent, and it reads the agent's
# picture from the shared folder.
extension_required = {
    "com.apple.developer.usernotifications.communication": True,
    "com.apple.security.application-groups": "group.io.cortexkit.alfonso",
}

# The FIRST group is the default for any keychain write that does not name one.
# Existing installs wrote the device key and enrollment token into that default,
# so a reordering sends new writes to a different group and orphans them. The
# device still holds its enrollment and the app cannot see it, which presents as
# a paired phone asking to enrol again — with nothing failing at build time.
required_first_group = "5R5846NBPW.io.cortexkit.alfonso"

# The app's whole keychain group list, in order. The last group is the
# app-only one (AppPrivateKeychain in the app): it holds the keys that sign
# settings-change, device and vault approvals, the vault deposit key, the
# device and enrollment tokens and the App Attest key ids. Only the app may
# hold it, after the default and shared groups, and neither extension may list
# it, or code running there could read or replace those items.
required_app_groups = [
    "5R5846NBPW.io.cortexkit.alfonso",
    "5R5846NBPW.io.cortexkit.alfonso.shared",
    "5R5846NBPW.io.cortexkit.alfonso.consent",
]
consent_group = "5R5846NBPW.io.cortexkit.alfonso.consent"
# Each extension's exact keychain group list. Exact, not "contains": a group
# added to an extension by mistake would let that process read the items in
# it, and nothing would fail at signing or upload.
required_notification_groups = ["5R5846NBPW.io.cortexkit.alfonso.shared"]
required_share_groups = ["5R5846NBPW.io.cortexkit.alfonso"]

with tempfile.TemporaryDirectory() as tmp:
    signed_bytes = Path(sys.argv[1]).read_bytes()
    with zipfile.ZipFile(io.BytesIO(signed_bytes)) as ipa:
        ipa.extractall(tmp)
    apps = list(Path(tmp, "Payload").glob("*.app"))
    if len(apps) != 1:
        print(f"    expected one .app in the ipa, found {len(apps)}")
        raise SystemExit(1)

    # Every codesign read below must also exit cleanly: a failed read that
    # still printed entitlements is a failure, not a pass.
    blob = subprocess.run([sys.argv[4], "-d", "--entitlements", "-", "--xml", str(apps[0])],
                          capture_output=True, check=True).stdout
    start = blob.find(b"<?xml")
    if start < 0:
        print("    could not read entitlements from the signed app")
        raise SystemExit(1)
    entitlements = plistlib.loads(blob[start:])

    # A control, so a lookup that reaches nothing cannot read as a clean pass:
    # every signed iOS binary carries this, so its absence means the read failed
    # rather than that the entitlement is missing.
    if "application-identifier" not in entitlements:
        print("    entitlements read returned nothing recognisable")
        raise SystemExit(1)

    for key, value in required.items():
        present = entitlements.get(key)
        # A list here names values that must all be granted.
        values = value if isinstance(value, list) else [value]
        holds = all(one in present for one in values) if isinstance(present, list) else present == value
        if not holds:
            print(f"    MISSING {key}: expected {value!r}, found {present!r}")
            print("    The archive was signed with a profile that does not grant it.")
            raise SystemExit(1)
        print(f"    {key}: {value}")

    groups = entitlements.get("keychain-access-groups") or []
    if not groups or groups[0] != required_first_group:
        print(f"    WRONG DEFAULT GROUP: expected {required_first_group!r} first, got {groups!r}")
        print("    Existing installs would lose their device key and enrollment token.")
        raise SystemExit(1)
    print(f"    default keychain group: {groups[0]}")
    if groups != required_app_groups:
        print(f"    WRONG KEYCHAIN GROUPS: expected {required_app_groups!r}, got {groups!r}")
        raise SystemExit(1)
    print(f"    keychain groups: {groups}")

    # The notification extension is a SEPARATE bundle inside PlugIns, so nothing
    # above has looked at it. It must hold the shared keychain group or it cannot
    # read the key that opens a notification — every payload then renders as the
    # same generic placeholder as a locked phone, with no error anywhere. That
    # failure is a property of the two-process arrangement rather than of the
    # payload, so no test vector can reach it; this is where it gets caught.
    # Found by name: the app carries two extensions, and the share sheet's has
    # checks of its own further down.
    expected_extensions = {"AlfonsoNotificationService.appex", "AlfonsoShare.appex"}
    found_extensions = {path.name for path in apps[0].glob("PlugIns/*.appex")}
    if found_extensions != expected_extensions:
        print(f"    expected extensions {sorted(expected_extensions)}, found {sorted(found_extensions)}")
        raise SystemExit(1)
    notification_extension = apps[0] / "PlugIns" / "AlfonsoNotificationService.appex"

    ext_blob = subprocess.run([sys.argv[4], "-d", "--entitlements", "-", "--xml", str(notification_extension)],
                              capture_output=True, check=True).stdout
    ext_start = ext_blob.find(b"<?xml")
    if ext_start < 0:
        print("    could not read entitlements from the extension")
        raise SystemExit(1)
    ext_entitlements = plistlib.loads(ext_blob[ext_start:])

    # Same control as above: present on every signed bundle, so its absence means
    # the read failed rather than the entitlement being missing.
    if "application-identifier" not in ext_entitlements:
        print("    extension entitlements read returned nothing recognisable")
        raise SystemExit(1)

    ext_groups = ext_entitlements.get("keychain-access-groups") or []
    if consent_group in ext_groups:
        print(f"    NOTIFICATION EXTENSION HOLDS {consent_group!r}: only the app may")
        raise SystemExit(1)
    shared = required["keychain-access-groups"]
    if shared not in ext_groups:
        print(f"    EXTENSION MISSING {shared}: found {ext_groups!r}")
        print("    It could not read the sealing key, so no notification would open.")
        raise SystemExit(1)
    if ext_groups != required_notification_groups:
        print(f"    NOTIFICATION EXTENSION KEYCHAIN: expected exactly {required_notification_groups!r}, found {ext_groups!r}")
        raise SystemExit(1)
    print(f"    extension keychain groups: {ext_groups}")

    for key in app_only_entitlements:
        if key in ext_entitlements:
            print(f"    NOTIFICATION EXTENSION HOLDS {key}: only the app may")
            raise SystemExit(1)

    for key, value in extension_required.items():
        present = ext_entitlements.get(key)
        holds = value in present if isinstance(present, list) else present == value
        if not holds:
            print(f"    EXTENSION MISSING {key}: expected {value!r}, found {present!r}")
            print("    Notifications would show the app icon instead of the Fonso's picture.")
            raise SystemExit(1)
        print(f"    extension {key}: {value}")

    # Both Info.plists must name the message kind the extension describes a
    # notification with; without them iOS refuses the update, silently.
    ext_info = plistlib.loads(Path(notification_extension, "Info.plist").read_bytes())
    intents = ((ext_info.get("NSExtension") or {}).get("NSExtensionAttributes") or {}).get("IntentsSupported") or []
    if "INSendMessageIntent" not in intents:
        print(f"    EXTENSION MISSING IntentsSupported INSendMessageIntent: found {intents!r}")
        raise SystemExit(1)
    print(f"    extension intents: {intents}")

    # Read from the SHIPPED Info.plist rather than the one in the source tree,
    # which is generated and therefore proves only what the generator was asked
    # for. Without this background mode iOS discards a silent push before any app
    # code runs, so the handler that clears a withdrawn notification is never
    # invoked: notifications for resolved questions stay on the lock screen until
    # the app is next opened, and the sender waits for an acknowledgement that
    # cannot arrive. Nothing fails at build time, and the device reports nothing.
    info = plistlib.loads(Path(apps[0], "Info.plist").read_bytes())

    # A control, so a plist that failed to parse into something useful cannot read
    # as a clean pass: every app carries its own bundle identifier.
    if (info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")) != (
            "io.cortexkit.alfonso", sys.argv[2], sys.argv[3]):
        raise SystemExit("The signed export does not match the app, version and build being released")

    modes = info.get("UIBackgroundModes") or []
    if "remote-notification" not in modes:
        print(f"    MISSING remote-notification background mode: found {modes!r}")
        print("    Withdrawn notifications could not be cleared while the app is closed.")
        raise SystemExit(1)
    print(f"    background modes: {modes}")

    activity_types = info.get("NSUserActivityTypes") or []
    if "INSendMessageIntent" not in activity_types:
        print(f"    MISSING NSUserActivityTypes INSendMessageIntent: found {activity_types!r}")
        print("    Notifications would show the app icon instead of the Fonso's picture.")
        raise SystemExit(1)
    print(f"    activity types: {activity_types}")

    # The share sheet's extension runs as its own process. It needs the shared
    # folder, where it reads the agents and rooms to offer and leaves shares
    # for the app. It also needs the app's own keychain group, first, where it
    # finds the phone's identity to open its share connection. Missing either,
    # Alfonso still shows in the share sheet but offers nothing or can't send,
    # with no error at signing or upload.
    share_extension = apps[0] / "PlugIns" / "AlfonsoShare.appex"
    share_blob = subprocess.run([sys.argv[4], "-d", "--entitlements", "-", "--xml", str(share_extension)],
                                capture_output=True, check=True).stdout
    share_start = share_blob.find(b"<?xml")
    if share_start < 0:
        print("    could not read entitlements from the share extension")
        raise SystemExit(1)
    share_entitlements = plistlib.loads(share_blob[share_start:])
    if "application-identifier" not in share_entitlements:
        print("    share extension entitlements read returned nothing recognisable")
        raise SystemExit(1)
    share_groups = share_entitlements.get("com.apple.security.application-groups") or []
    if "group.io.cortexkit.alfonso" not in share_groups:
        print(f"    SHARE EXTENSION MISSING group.io.cortexkit.alfonso: found {share_groups!r}")
        raise SystemExit(1)
    share_keychain = share_entitlements.get("keychain-access-groups") or []
    if consent_group in share_keychain:
        print(f"    SHARE EXTENSION HOLDS {consent_group!r}: only the app may")
        raise SystemExit(1)
    if not share_keychain or share_keychain[0] != required_first_group:
        print(f"    SHARE EXTENSION KEYCHAIN: expected {required_first_group!r} first, found {share_keychain!r}")
        raise SystemExit(1)
    if share_keychain != required_share_groups:
        print(f"    SHARE EXTENSION KEYCHAIN: expected exactly {required_share_groups!r}, found {share_keychain!r}")
        raise SystemExit(1)
    for key in app_only_entitlements:
        if key in share_entitlements:
            print(f"    SHARE EXTENSION HOLDS {key}: only the app may")
            raise SystemExit(1)
    print(f"    share extension groups: {share_groups}, keychain {share_keychain[0]}")
    print(hashlib.sha256(signed_bytes).hexdigest(), file=result)
PY
)

echo "==> uploading"
"$ASC_RELEASE" submit "$APP_ID" "$ARCHIVED_MARKETING" "$BUILD_NUMBER" \
  "$PENDING_IPA" "$APP_COMMIT" "$SDK_COMMIT" "$VERIFIED_DIGEST"

cat <<UPLOADED

==> uploaded. Apple processes the build in a few minutes.
    build $BUILD_NUMBER = app ${APP_COMMIT:0:12} + sdk ${SDK_COMMIT:0:12}
    recorded in $HOME/.appstoreconnect/alfonso-builds.tsv

UPLOADED

finish_release
