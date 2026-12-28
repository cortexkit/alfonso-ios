#!/usr/bin/env python3
"""Spread the test suites over several simulators.

    test-shards.py plan <shards> <folder> [suite...]
        Writes one file of xcodebuild filters for each simulator, 0.args and so on.
        Suites may be bare names (`MentionRenderTests`); each filter is prefixed
        with the bundle target that declares that suite. Without suites it covers
        every test: the last file runs whatever the others don't name, so a suite
        that nobody listed can't be left out.
    test-shards.py learn <tests.json> <suite log>
        Rewrites scripts/suite-seconds.json from a full run: the output of
        `xcresulttool get test-results tests`, and the run's log. Old numbers
        only make the parts uneven, so it's enough to do this now and then.
"""

import importlib.util
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
SECONDS = ROOT / "scripts/suite-seconds.json"
TARGET = "AlfonsoTests"
sys.dont_write_bytecode = True
# Faster suites aren't worth a filter of their own: together they take about a minute.
WORTH_NAMING = 0.5
TOOK = re.compile(r"[✔✘] Suite (.+?) (?:passed|failed) after ([\d.]+) seconds")


def _load_test_bundles():
    spec = importlib.util.spec_from_file_location("test_bundles", Path(__file__).resolve().parent / "test_bundles.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


test_bundles = _load_test_bundles()


def test_targets():
    return test_bundles.test_targets(ROOT)


def default_target():
    return test_bundles.default_target(test_targets())


def spread(weights, shards):
    """The heaviest suite first, each to the part with the least work so far."""
    parts = [[0.0, []] for _ in range(shards)]
    for suite, seconds in sorted(weights.items(), key=lambda item: (-item[1], item[0])):
        lightest = min(parts, key=lambda part: part[0])
        lightest[0] += seconds
        lightest[1].append(suite)
    return parts


def plan(seconds, known, shards, asked=(), suite_targets=None):
    """The filters of each part. Each suite's filter names its own bundle target."""
    if suite_targets is None:
        suite_targets = {name: target for name, target in _suite_target_map().items()}

    def bundle_of(suite):
        return suite_targets.get(suite, default_target())

    if asked:
        unknown = [suite for suite in asked if suite not in known]
        if unknown:
            sys.exit("error: no test suite is named " + ", ".join(unknown))
        parts = spread({suite: seconds.get(suite, 1.0) for suite in asked}, min(shards, len(asked)))
        return [[f"-only-testing:{bundle_of(suite)}/{suite}" for suite in suites] for _, suites in parts]
    # A suite that was renamed or removed since the times were taken would be a filter that matches nothing.
    parts = spread({suite: time for suite, time in seconds.items() if suite in known and time >= WORTH_NAMING}, shards)
    named = [suite for _, suites in parts[:-1] for suite in suites]
    filters = [[f"-only-testing:{bundle_of(suite)}/{suite}" for suite in suites] for _, suites in parts[:-1]]
    # A part without a filter would run everything.
    filters = [part for part in filters if part]
    # The last part runs every bundle's remaining tests, skipping the suites named above.
    all_target_filters = [f"-only-testing:{t}" for t in sorted(test_targets())]
    skip_filters = [f"-skip-testing:{bundle_of(suite)}/{suite}" for suite in named]
    return filters + [all_target_filters + skip_filters]


def _suite_target_map():
    targets = test_bundles.test_targets(ROOT)
    index = test_bundles.suite_index(ROOT, targets)
    default = test_bundles.default_target(targets)
    return {name: (ts[0] if ts else default) for name, ts in index.items()}


def known_suites():
    return set(_suite_target_map().keys())


def expand_target_arguments(asked, known, suite_targets):
    """Allow asked items to name a whole test target as well as a bare suite."""
    targets = test_targets()
    expanded = []
    for item in asked:
        if item in targets:
            names = sorted(s for s, t in suite_targets.items() if t == item)
            expanded.extend(names)
        else:
            # Accept `AlfonsoTests/Suite` or `-only-testing:Target/Suite` and reduce to the suite part.
            s = item[len("-only-testing:"):] if item.startswith("-only-testing:") else item
            if "/" in s:
                head, tail = s.split("/", 1)
                s = tail if head in targets or head == TARGET else s
                s = s.split("/", 1)[0]
            expanded.append(s)
    return expanded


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
            ident_parts = node["nodeIdentifier"].split("/")
            # nodeIdentifier is `Suite/test()` or, with multiple bundles, `Bundle/Suite/test()`.
            suite = ident_parts[-2]
            parent_name = parent["name"] if parent else suite
            test_name = node.get("name", "")
            seconds[suite] = seconds.get(suite, 0) + node.get("durationInSeconds", 0)
            if "/" not in test_name.partition("(")[0] and parent:
                names[suite] = parent_name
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
        suite_targets = _suite_target_map()
        known = set(suite_targets.keys())
        asked = expand_target_arguments(arguments[3:], known, suite_targets)
        parts = plan(json.loads(SECONDS.read_text()), known, int(arguments[1]), asked, suite_targets=suite_targets)
        for index, filters in enumerate(parts):
            (folder / f"{index}.args").write_text("\n".join(filters) + "\n")
        print(len(parts))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
