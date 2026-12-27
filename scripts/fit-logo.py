#!/usr/bin/env python3
"""Declares a logo's SVG as small as the app draws it: fit-logo.py < logo.svg > fitted.svg

Xcode draws every SVG of the asset catalog as three bitmaps of its declared size, also when the vector is kept. A logo
that says "12540 by 12540" took the build four minutes and 26 GB of memory. The drawing itself stays as it is: the
viewBox keeps its coordinates, and the app scales the vector to any size.
"""
import re
import sys

SIDE = 48  # points, of the longer side


def fitted(text: str) -> str:
    root = re.search(r"<svg\b[^>]*>", text)
    if not root:
        raise SystemExit("no <svg> in this file")
    tag = root[0]

    def value(name: str) -> "str | None":
        found = re.search(rf"\s{name}\s*=\s*(\"[^\"]*\"|'[^']*')", tag)
        return found[1][1:-1] if found else None

    def number(length: "str | None") -> float:
        found = re.fullmatch(r"\s*([0-9.]+)(?:px|pt)?\s*", length or "")
        return float(found[1]) if found else 0

    box = value("viewBox")
    width, height = number(value("width")), number(value("height"))
    if box is None:
        if not width or not height:
            raise SystemExit("this file says no size")
        box = f"0 0 {width:g} {height:g}"
    if not width or not height:
        width, height = (float(part) for part in re.split(r"[\s,]+", box.strip())[2:])
    scale = SIDE / max(width, height)
    tag = re.sub(r"\s(?:width|height|viewBox)\s*=\s*(?:\"[^\"]*\"|'[^']*')", "", tag)
    size = f' width="{round(width * scale, 3):g}" height="{round(height * scale, 3):g}" viewBox="{box}"'
    return text[: root.start()] + "<svg" + size + tag[len("<svg"):] + text[root.end():]


if __name__ == "__main__":
    sys.stdout.write(fitted(sys.stdin.read()))
