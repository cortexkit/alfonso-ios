#!/usr/bin/env python3
"""Prints the scheme that a test run should use: narrow-scheme.py <the arguments for xcodebuild>

Xcode builds every test bundle of a scheme, also when filters name only one. After a change that all of them see, such as a new
member of a type in the app, that is most of the wait. So a run of named suites gets a scheme of its own with only the bundles
that it names. It stands with the user's own schemes, which git ignores. Without such filters it's the project's scheme.
"""
import getpass, os, sys
import xml.etree.ElementTree as ET

PROJECT, SCHEME = "Alfonso.xcodeproj", "Alfonso"


def bundles(arguments):
    """The bundles that the filters name. None when any test may run."""
    if any(a.startswith("-skip-testing:") for a in arguments): return None
    named = {a.partition(":")[2].split("/")[0] for a in arguments if a.startswith("-only-testing:")}
    return named or None


def narrowed(source, wanted):
    tree = ET.parse(source); root = tree.getroot(); kept = set()
    for parent, tag in ((root.find("BuildAction/BuildActionEntries"), "BuildActionEntry"), (root.find("TestAction/Testables"), "TestableReference")):
        for entry in parent.findall(tag):
            name = entry.find("BuildableReference").get("BlueprintName")
            is_test = entry.find("BuildableReference").get("BuildableName", "").endswith(".xctest")
            if is_test and name not in wanted: parent.remove(entry)
            elif is_test and tag == "TestableReference": kept.add(name)
    return tree, kept


def main(arguments):
    wanted = bundles(arguments)
    if wanted is None: return SCHEME
    tree, kept = narrowed(f"{PROJECT}/xcshareddata/xcschemes/{SCHEME}.xcscheme", wanted)
    # A name that no bundle has: xcodebuild itself says so best.
    if kept != wanted: return SCHEME
    folder = f"{PROJECT}/xcuserdata/{getpass.getuser()}.xcuserdatad/xcschemes"; os.makedirs(folder, exist_ok=True)
    name = "-".join([SCHEME, "only"] + sorted(b.removeprefix(SCHEME).removesuffix("Tests") for b in wanted))
    # Long names, for a run of nearly all of them, don't fit a file name.
    if len(name) > 120: return SCHEME
    tree.write(f"{folder}/{name}.xcscheme", encoding="UTF-8", xml_declaration=True)
    return name


if __name__ == "__main__": print(main(sys.argv[1:]))
