# Sourced by the build and test scripts to pick the Xcode they run with.
#
# Order: an explicit DEVELOPER_DIR, then the Xcode that xcode-select names, then
# /Applications/Xcode.app. The middle step matters on CI: the workflow selects
# the release Xcode with xcode-select, but the mutation runner starts these
# scripts without passing DEVELOPER_DIR through, and on the CI image
# /Applications/Xcode.app is an older Xcode whose compiler crashes on this app.
# xcode-select is skipped when it names the Command Line Tools, which have no
# simulators.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  selected="$(xcode-select -p 2>/dev/null || true)"
  case "$selected" in
    *.app/Contents/Developer) DEVELOPER_DIR="$selected" ;;
    *) DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ;;
  esac
  unset selected
fi
export DEVELOPER_DIR
