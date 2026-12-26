#!/usr/bin/env python3
"""Spread the test suites over several simulators.

    test-shards.py plan <shards> <folder> [suite...]
        Writes one file of xcodebuild filters for each simulator, 0.args and so on.
        Without suites it covers every test: the last file runs whatever the
        others don't name, so a suite that nobody listed can't be left out.
    test-shards.py learn <tests.json> <suite log>
        Rewrites scripts/suite-seconds.json from a full run: the output of
        `xcresulttool get test-results tests`, and the run's log. Old numbers
        only make the parts uneven, so it's enough to do this now and then.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SECONDS = ROOT / "scripts/suite-seconds.json"
TARGET = "AlfonsoTests"
# Faster suites aren't worth a filter of their own: together they take about a minute.
WORTH_NAMING = 0.5
TOOK = re.compile(r"[✔✘] Suite (.+?) (?:passed|failed) after ([\d.]+) seconds")
SUITE = re.compile(r"^(?:@\w+(?:\([^)]*\))? *)*(?:private |fileprivate |final |public )*(?:struct|class|enum|actor) (\w+)", re.M)


def spread(weights, shards):
    """The heaviest suite first, each to the part with the least work so far."""
    parts = [[0.0, []] for _ in range(shards)]
    for suite, seconds in sorted(weights.items(), key=lambda item: (-item[1], item[0])):
        lightest = min(parts, key=lambda part: part[0])
        lightest[0] += seconds
        lightest[1].append(suite)
    return parts


def plan(seconds, known, shards, asked=()):
    """The filters of each part."""
    if asked:
        unknown = [suite for suite in asked if suite not in known]
        if unknown:
            sys.exit("error: no suite in AlfonsoTests is named " + ", ".join(unknown))
        parts = spread({suite: seconds.get(suite, 1.0) for suite in asked}, min(shards, len(asked)))
        return [[f"-only-testing:{TARGET}/{suite}" for suite in suites] for _, suites in parts]
    # A suite that was renamed or removed since the times were taken would be a filter that matches nothing.
    parts = spread({suite: time for suite, time in seconds.items() if suite in known and time >= WORTH_NAMING}, shards)
    named = [suite for _, suites in parts[:-1] for suite in suites]
    filters = [[f"-only-testing:{TARGET}/{suite}" for suite in suites] for _, suites in parts[:-1]]
    # A part without a filter would run everything.
    filters = [part for part in filters if part]
    return filters + [[f"-only-testing:{TARGET}"] + [f"-skip-testing:{TARGET}/{suite}" for suite in named]]


def known_suites():
    files = subprocess.check_output(["git", "-C", str(ROOT), "ls-files", f"{TARGET}/*.swift"], text=True).split("\n")
    return {name for path in files if path and (ROOT / path).is_file() for name in SUITE.findall((ROOT / path).read_text())}


def learn(tree, log):
    """Xcode names the suites, and Swift Testing's log has the time that each took. Xcode's own times leave out most of a
    parameterized test."""
    printed = {name.strip('"'): float(time) for name, time in TOOK.findall(log)}
    names, seconds = {}, {}
    pending = [(node, None) for node in tree["testNodes"]]
    while pending:
        node, parent = pending.pop()
        pending.extend((child, node) for child in node.get("children", []))
        if node.get("nodeType") == "Test Case" and "/" in node.get("nodeIdentifier", ""):
            suite, _, rest = node["nodeIdentifier"].partition("/")
            seconds[suite] = seconds.get(suite, 0) + node.get("durationInSeconds", 0)
            if "/" not in rest.partition("(")[0] and parent:
                names[suite] = parent["name"]
    seconds = {suite: max(time, printed.get(names.get(suite, suite), 0)) for suite, time in seconds.items()}
    return {suite: round(time, 1) for suite, time in sorted(seconds.items()) if time >= WORTH_NAMING}


def main(arguments):
    if arguments[:1] == ["learn"] and len(arguments) == 3:
        found = learn(json.loads(Path(arguments[1]).read_text()), Path(arguments[2]).read_text(errors="replace"))
        SECONDS.write_text(json.dumps(found, indent=0) + "\n")
        print(f"{len(found)} suites, {sum(found.values()) / 60:.0f} minutes")
    elif arguments[:1] == ["plan"] and len(arguments) > 2:
        folder = Path(arguments[2])
        folder.mkdir(parents=True, exist_ok=True)
        parts = plan(json.loads(SECONDS.read_text()), known_suites(), int(arguments[1]), arguments[3:])
        for index, filters in enumerate(parts):
            (folder / f"{index}.args").write_text("\n".join(filters) + "\n")
        print(len(parts))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
