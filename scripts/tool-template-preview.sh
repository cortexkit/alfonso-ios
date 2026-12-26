#!/bin/bash
# Draw Occipital's template evaluation vectors or checker samples with the phone's renderers.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: scripts/tool-template-preview.sh <ffi-vector-dir|checker-dir|checker-file> <out-dir>" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INPUT="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
mkdir -p "$2"
OUTPUT="$(cd "$2" && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
source scripts/build-env.sh

OWNER="tool-template-preview-$(basename "$ROOT")-$$"
finished=0
cleanup() {
  local status=$?
  if [ -n "${SIM_UDID:-}" ]; then
    xcrun simctl shutdown "$SIM_UDID" >/dev/null 2>&1 || true
    scripts/claim-simulator.sh release "$OWNER" >&2 || status=1
  fi
  if [ "$status" -eq 0 ] && [ "$finished" != 1 ]; then
    echo "error: the preview stopped before it finished" >&2
    status=1
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
SIM_UDID="$(scripts/claim-simulator.sh claim "$OWNER" "$$")"
export SIM_UDID
export TEST_RUNNER_TOOL_PREVIEW_INPUT="$INPUT"
export TEST_RUNNER_TOOL_PREVIEW_OUT="$OUTPUT"
export DERIVED_DATA="${DERIVED_DATA:-$ROOT/target/ToolTemplatePreviewDerivedData}"
TEST_LOG="$(mktemp "$OUTPUT/tool-preview.log.XXXXXX")"
export TEST_LOG

scripts/run-suite.sh '-only-testing:AlfonsoTests/ToolTemplatePreviewTests/exportToolTemplatePNGs()'

# A green opt-in test is not sufficient unless it actually exported images.
python3 - "$TEST_LOG" <<'PY'
import pathlib
import sys

lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
paths = [line.split("TOOL_PREVIEW_PNG ", 1)[1] for line in lines if "TOOL_PREVIEW_PNG " in line]
if not paths or not all(pathlib.Path(path).is_file() for path in paths):
    sys.exit("error: preview test did not write its PNGs; inspect " + sys.argv[1])
for line in lines:
    if "TOOL_PREVIEW_NOTE " in line:
        print(line.split("TOOL_PREVIEW_NOTE ", 1)[1])
print("\n".join(paths))
print(f"Tool template preview: {len(paths)} PNGs written")
PY
finished=1
