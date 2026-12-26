#!/usr/bin/env bash
# Writes or checks the license texts that the app shows and carries,
# Alfonso/Resources/THIRD-PARTY-NOTICES.md. licenses/README.md explains the
# parts. The work is in licenses.py; this finds a Python that can run it.
#
# Usage: scripts/licenses.sh write | check | pins
#   write  make the file and licenses/written-for.json
#   check  make both again in a scratch folder and compare every byte
#   pins   fast: were they written for today's Package.resolved and texts?
set -euo pipefail
cd "$(dirname "$0")/.."

# `pins` reads only JSON and checksums, so the system's Python can run it.
if [ "${1:-}" = pins ]; then
    exec python3 scripts/licenses.py "$@"
fi
# The shared notices program reads TOML with a module that Python has only
# since 3.11, and macOS's own python3 is older.
for python in python3 python3.14 python3.13 python3.12 python3.11; do
    if "$python" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        exec "$python" scripts/licenses.py "$@"
    fi
done
echo 'licenses: Python 3.11 or later is needed and none is on PATH (brew install python)' >&2
exit 1
