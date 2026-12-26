#!/usr/bin/env python3
"""Refuse a bash script whose EXIT trap can turn a crash into a pass.

macOS's /bin/bash 3.2 exits with status 0, even inside the EXIT trap, when
`set -u` meets an unbound variable while an EXIT trap is set. A gate, suite or
release script written that way reports success having run nothing. Each such
script must set `finished=0` before its trap, set `finished=1` just before every
exit that means success, and have the trap treat a zero status without the flag
as a failure.
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# The exempt scripts are copied byte for byte from the cortexkit/aft repository
# and never edited here; make fixes in that source repository.
EXEMPT = {"scripts/train-push.sh", "scripts/watch-ci.sh"}

NOUNSET = re.compile(r"^\s*set\s+(-[a-zA-Z]*u[a-zA-Z]*|-o\s+nounset)\b", re.M)
EXIT_TRAP = re.compile(r"^\s*trap\s+(?!-\s)\S.*\bEXIT\b", re.M)
FLAG_TEST = re.compile(r"\$finished\"?\s*!=\s*1")


def problems(path: str, text: str) -> list[str]:
    """What a script with `set -u` and an EXIT trap is missing, if anything."""
    first = text.splitlines()[0] if text else ""
    if "bash" not in first or not NOUNSET.search(text) or not EXIT_TRAP.search(text):
        return []
    missing = []
    if "finished=0" not in text:
        missing.append("set finished=0 before the EXIT trap")
    if "finished=1" not in text:
        missing.append("set finished=1 before each successful exit")
    if not FLAG_TEST.search(text):
        missing.append("make the EXIT trap fail a zero status when $finished != 1")
    return [f"{path}: {item}" for item in missing]


def main() -> int:
    tracked = subprocess.check_output(["git", "ls-files", "scripts"], cwd=ROOT, text=True).split()
    found = []
    for path in tracked:
        if path in EXEMPT:
            continue
        file = ROOT / path
        try:
            text = file.read_text()
        except (UnicodeDecodeError, FileNotFoundError):
            continue
        found += problems(path, text)
    if found:
        print("error: scripts whose EXIT trap can report a crash as a pass:", file=sys.stderr)
        for line in found:
            print(f"  {line}", file=sys.stderr)
        return 1
    print("fail-closed traps: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
