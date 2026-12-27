#!/usr/bin/env python3
"""Finds checks of Swift Testing that the compiler refuses: a #require inside another one, and a rethrowing call that takes a key path.

The compiler refuses a macro whose expansion contains the same macro, but only after a build of many minutes, and its message doesn't name the
line. This finds it in a second. Take the inner check out into a line of its own.

`#expect(list.contains(where: \\.isOpen))` is refused, too, if that call is all that's checked, because the expansion calls it without `try`.
With a closure it compiles: `#expect(list.contains { $0.isOpen })`.
"""
import re
import subprocess
import sys

COMMENT = re.compile(r"//[^\n]*|/\*.*?\*/", re.S)
OPENING = re.compile(r'(#*)("""|")')
CHECK = re.compile(r"#(require|expect)\s*\(")
RETHROWING = re.compile(r"#(?:require|expect)\((?:try )?!?[\w.!?]+\.(?:contains|allSatisfy|firstIndex|first)\((?:where: )?\\\.[\w.]+\)[,)]")
OF_INTEREST = re.compile(r'["/#\\()]')


def nested(source):
    """The line numbers where an outer check begins."""
    found, open_parens, at = set(), [], 0
    # A text can hold code, and that code a text again: each entry is the end of a text and how deep its code has to close.
    texts = []

    def text(at, hashes, quotes):
        """Goes on from `at` to the text's end, or into the code inside it."""
        while at < len(source):
            if source.startswith(quotes + hashes, at):
                return at + len(quotes + hashes)
            if source.startswith("\\" + hashes + "(", at):
                texts.append((hashes, quotes, len(open_parens)))
                open_parens.append(None)
                return at + len(hashes) + 2
            at += 2 if source[at] == "\\" and not hashes else 1
        return at

    while next_one := OF_INTEREST.search(source, at):
        at = next_one.start()
        if comment := COMMENT.match(source, at):
            at = comment.end()
        elif opening := OPENING.match(source, at):
            at = text(opening.end(), *opening.groups())
        elif check := CHECK.match(source, at):
            outer = next((start for name, start in filter(None, open_parens) if name == check.group(1)), None)
            if outer is not None:
                found.add(source.count("\n", 0, outer) + 1)
            open_parens.append((check.group(1), at))
            at = check.end()
        elif source[at] == "\\":
            # Outside a text this is a key path or a character of a regular expression.
            at += 2 if source[at + 1:at + 2] in ("(", ")", '"') else 1
        elif source[at] == "(":
            open_parens.append(None)
            at += 1
        elif source[at] == ")":
            if open_parens:
                open_parens.pop()
            at += 1
            if texts and texts[-1][2] == len(open_parens):
                hashes, quotes, _ = texts.pop()
                at = text(at, hashes, quotes)
        else:
            at += 1
    return sorted(found)


def rethrowing(source):
    """The line numbers of checks that only call something with a key path."""
    return [source.count("\n", 0, found.start()) + 1 for found in RETHROWING.finditer(source)]


def main():
    files = subprocess.run(["git", "ls-files", "AlfonsoTests/*.swift"], check=True, capture_output=True, text=True).stdout.split("\n")
    sources = {name: open(name, encoding="utf-8").read() for name in filter(None, files)}
    bad = [f"{name}:{line}" for name, source in sources.items() for line in nested(source)]
    if bad:
        print("A check contains the same check, which doesn't compile. Give the inner one a line of its own:", *bad, sep="\n  ")
    with_paths = [f"{name}:{line}" for name, source in sources.items() for line in rethrowing(source)]
    if with_paths:
        print("A check of nothing but a call with a key path doesn't compile. Write a closure:", *with_paths, sep="\n  ")
    return bool(bad or with_paths)


if __name__ == "__main__":
    sys.exit(main())
