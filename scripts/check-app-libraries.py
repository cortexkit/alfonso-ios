#!/usr/bin/env python3
"""Whether a built app carries every library that it loads when it starts.

    check-app-libraries.py <Alfonso.app>

Xcode builds and signs an app that lacks one, and it even runs where Xcode installed it, because the library is still found in the build
folder. On a phone from TestFlight it would end before it draws anything.
"""
from pathlib import Path
import re
import subprocess
import sys


def loaded(binary):
    """What the binary can't start without, of the libraries that don't come with iOS."""
    lines = subprocess.run(["/usr/bin/xcrun", "otool", "-L", str(binary)], check=True, capture_output=True, text=True).stdout.splitlines()
    return [match[1] for line in lines if (match := re.match(r"\s+@rpath/(\S+)", line)) and ", weak" not in line]


def binary(bundle):
    return bundle / bundle.stem


def missing(app):
    carried = app / "Frameworks"
    bundles = [app, *sorted(carried.glob("*.framework")), *sorted((app / "PlugIns").glob("*.appex"))]
    return [f"{bundle.name} needs {name}" for bundle in bundles for name in loaded(binary(bundle))
            if not any((folder / name).exists() for folder in {carried, bundle / "Frameworks"})]


if __name__ == "__main__":
    if len(sys.argv) != 2 or not binary(Path(sys.argv[1])).exists():
        sys.exit(__doc__)
    if lacks := missing(Path(sys.argv[1])):
        sys.exit("The app doesn't carry a library that it loads:\n  " + "\n  ".join(lacks))
    print("The app carries every library that it loads")
