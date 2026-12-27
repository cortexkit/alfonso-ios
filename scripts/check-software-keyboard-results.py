"""Require exactly the listed functions to have passed in the Swift Testing log."""

import sys
from collections import Counter
from pathlib import Path

from swift_results import PASSED, SKIPPED, readable


def main(log, filters):
    # Swift Testing prints the signature, including argument labels, but not
    # its suite path. Two selectors with the same signature would make it
    # impossible to tell which one ran, so refuse that list.
    expected = Counter(arg.rsplit("/", 1)[-1] for arg in filters)
    text = readable(Path(log).read_text(errors="replace"))
    passed = Counter(PASSED.findall(text))
    skipped = set(SKIPPED.findall(text))
    errors = []
    for signature, count in expected.items():
        if count != 1:
            errors.append(f"duplicate function signature in the list: {signature}")
        if passed[signature] != 1:
            errors.append(f"expected {signature} to pass once; found {passed[signature]} passes")
    errors.extend(f"skipped {signature}" for signature in sorted(skipped))
    errors.extend(f"unexpected pass: {signature}" for signature in sorted(passed.keys() - expected.keys()))
    for error in errors:
        print(f"error: software keyboard phase: {error}", file=sys.stderr)
    if errors:
        print(f"       full log: {log}", file=sys.stderr)
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2:]))
