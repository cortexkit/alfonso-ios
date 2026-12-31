#!/usr/bin/env python3
"""Move Swift copy into area catalogs without changing its English."""

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
ANDROID_WORDS = ROOT.parent / "alfonso-android/words/from-the-iphone.json"
KEY = re.compile(r"[a-z][a-z0-9]*(?:_{1,2}[a-z0-9]+)*\Z")
PLACE = re.compile(r"%\(([a-z][a-z0-9]*(?:_[a-z0-9]+)*)\)(@|lld)|%%")
SIMPLE_EXPRESSION = re.compile(r"(?:\$\d+|[A-Za-z_]\w*)(?:\.[A-Za-z_]\w*)*\Z")
LITERAL_START = re.compile(r'#+"|"')
# The catalog of the lowest part of the app, whose files import no page.
SHARED = "Shared"
LOWEST = ROOT / "Alfonso" / "Base"
# The folders of the app and of its two extensions.
TARGETS = ("Alfonso", "AlfonsoShare", "AlfonsoNotificationService")
# The languages that iOS offers for the app. A new one comes when all of its sentences are there.
APP_LANGUAGES = {"en", "tr"}
# The catalogs of the texts in an Info.plist, which iOS reads by itself.
INFO_PLISTS = {"Alfonso": "Alfonso/Resources/InfoPlist.xcstrings", "AlfonsoShare": "AlfonsoShare/InfoPlist.xcstrings"}
PRODUCTS = {"Alfonso", "CortexKit", "Fonso", "GitHub", "iPhone", "iPad"}


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def swift_name(key):
    first, *rest = key.split("_")
    return first + "".join(piece[:1].upper() + piece[1:] for piece in rest if piece)


@dataclass
class Literal:
    start: int
    end: int
    raw: str
    parts: list
    arguments: list
    argument_ranges: list
    nested: list
    simple: bool

    def format(self, places):
        value = self.parts[0].replace("%", "%%")
        for (name, specifier), part in zip(places, self.parts[1:]):
            value += f"%({name}){specifier}" + part.replace("%", "%%")
        return value if self.arguments else self.parts[0]

    @property
    def text(self):
        return "".join(self.parts)


class SwiftStrings:
    """Scan Swift strings, including strings nested inside interpolations."""

    def __init__(self, source):
        self.source = source

    def comment_end(self, i):
        source = self.source
        if source.startswith("//", i):
            newline = source.find("\n", i)
            return len(source) if newline == -1 else newline
        if source.startswith("/*", i):
            depth = 1
            for match in re.finditer(r"/\*|\*/", source[i + 2:]):
                depth += 1 if match[0] == "/*" else -1
                if not depth:
                    return i + 2 + match.end()
            return len(source)
        return None

    def expression(self, start):
        source = self.source
        depth, i, strings = 1, start, []
        while i < len(source):
            comment = self.comment_end(i)
            if comment is not None:
                i = comment
                continue
            literal = self.literal(i)
            if literal:
                strings.append(literal)
                i = literal.end
                continue
            if source[i] == "(":
                depth += 1
            elif source[i] == ")":
                depth -= 1
                if not depth:
                    return i, strings
            i += 1
        raise ValueError("unclosed Swift interpolation")

    def literal(self, start):
        source = self.source
        match = LITERAL_START.match(source, start)
        if not match:
            return None
        hashes = match[0][:-1]
        multiline = source.startswith('""', match.end())
        i = match.end() + 2 * multiline
        closing = ('"""' if multiline else '"') + hashes
        escape = "\\" + hashes
        parts, arguments, ranges, nested = [""], [], [], []
        simple = not multiline and not hashes
        while i < len(source):
            if source.startswith(closing, i):
                end = i + len(closing)
                return Literal(start, end, source[start:end], parts, arguments, ranges, nested, simple)
            if source.startswith(escape, i):
                i += len(escape)
                marker = source[i:i + 1]
                if marker == "(":
                    end, children = self.expression(i + 1)
                    arguments.append(source[i + 1:end].strip())
                    ranges.append((i + 1, end))
                    nested.extend(children)
                    parts.append("")
                    i = end + 1
                    continue
                if marker == "u" and (code := re.match(r"u\{([0-9a-fA-F]+)\}", source[i:])):
                    parts[-1] += chr(int(code[1], 16))
                    i += len(code[0])
                    continue
                replacements = {"0": "\0", "n": "\n", "r": "\r", "t": "\t", '"': '"', "'": "'", "\\": "\\"}
                if marker not in replacements:
                    simple = False
                parts[-1] += replacements.get(marker, marker)
            else:
                parts[-1] += source[i]
            i += 1
        raise ValueError("unclosed Swift string literal")

    def strings(self, nested=True):
        def all_strings(literal):
            yield literal
            if nested:
                for child in literal.nested:
                    yield from all_strings(child)

        i = 0
        while i < len(self.source):
            comment = self.comment_end(i)
            if comment is not None:
                i = comment
            elif literal := self.literal(i):
                yield from all_strings(literal)
                i = literal.end
            else:
                i += 1


def is_candidate(literal):
    text = literal.text.strip()
    if not any(char.isalpha() for char in text) or text in PRODUCTS:
        return False
    if any(char.isspace() for char in literal.text):
        return True
    return bool(re.fullmatch(r"[A-Z][A-Za-z’']*(?:[.?!…]+)?", text))


def candidates(source):
    return (literal for literal in SwiftStrings(source).strings() if is_candidate(literal))


def literal_line(source, literal):
    return source.count("\n", 0, literal.start) + 1


def catalog_path(folder):
    catalogs = sorted(path for path in folder.glob("*.xcstrings") if path.stem != "InfoPlist")
    if len(catalogs) > 1:
        raise ValueError(f"{folder}: expected one catalog")
    return catalogs[0] if catalogs else folder / f"{folder.name}.xcstrings"


def swift_files(folder):
    return sorted(folder.rglob("*.swift"))


def lookup_android(path):
    index = defaultdict(list)
    for row in load(path):
        if row.get("same") is True and row.get("iphone"):
            text = row["iphone"]
            names = tuple(re.findall(r"\{(\w+)\}", text))
            shape = re.sub(r"\{\w+\}", "{}", text)
            index[shape].append((row["key"], row.get("file"), names))
    return index


def propose(folder, android_path):
    index = lookup_android(android_path)
    rows = []
    for path in swift_files(folder):
        source = path.read_text(encoding="utf-8")
        file = path.relative_to(ROOT).as_posix()
        for literal in candidates(source):
            options = index["{}".join(literal.parts)]
            exact = [entry for entry in options if entry[1] == file]
            options = exact or options
            key, _, names = options[0] if len(options) == 1 else (None, None, ())
            if literal.arguments and not names:
                names = [f"place_{i}" for i in range(1, len(literal.arguments) + 1)]
            rows.append({"file": file, "line": literal_line(source, literal), "literal": literal.raw,
                         "key": key, "places": [{"name": name, "format": "@"} for name in names],
                         "comment": "", "androidCandidates": [option[0] for option in options],
                         "apply": False})
    return rows


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def entry(value, comment):
    return {"comment": comment, "extractionState": "manual", "localizations": {"en": unit(value)}}


def english_values(key, item):
    english = item.get("localizations", {}).get("en", {})
    if "substitutions" in english:
        name, marker, variants = hidden_plural(key, english)
        forms = [english["stringUnit"]["value"].replace(marker, variants[form]["stringUnit"]["value"])
                 for form in ("one", "other")]
    elif "stringUnit" in english and "variations" not in english:
        forms = [english["stringUnit"]["value"]]
    elif "variations" in english and "stringUnit" not in english:
        variants = english["variations"]["plural"]
        if set(variants) != {"one", "other"}:
            raise ValueError(f"{key}: English plurals need one and other")
        forms = [variants[form]["stringUnit"]["value"] for form in ("one", "other")]
    else:
        raise ValueError(f"{key}: missing English string or plural")
    if not all(isinstance(value, str) for value in forms):
        raise ValueError(f"{key}: English values must be strings")
    return forms


def hidden_plural(key, english):
    """An integer can select the words of a plural without being printed."""
    substitutions = english["substitutions"]
    if len(substitutions) != 1 or "variations" in english:
        raise ValueError(f"{key}: expected one plural substitution")
    name, spec = next(iter(substitutions.items()))
    marker = f"%#@{name}@"
    variants = spec["variations"]["plural"]
    pattern = english["stringUnit"]["value"]
    names = places(pattern)
    # The generated symbol takes the names in their order in the sentence, and the unprinted count after them.
    if (not KEY.fullmatch(name) or name in names or spec.get("argNum") != len(names) + 1
            or spec.get("formatSpecifier") != "lld" or set(variants) != {"one", "other"}
            or pattern.count(marker) != 1 or any(kind != "@" for kind in names.values())):
        raise ValueError(f"{key}: expected an unprinted plural count after any named text places")
    return name, marker, variants


def places(value):
    result = {}
    for match in PLACE.finditer(value):
        if match[1] is None:
            continue
        name, kind = match.groups()
        if name in result:
            # Xcode makes no symbol for a sentence that names a place twice.
            raise ValueError(f"{name}: give the second place in {value!r} a name of its own, such as again")
        result[name] = kind
    return result


def typed_places(values):
    result = {}
    for value in values:
        for name, kind in places(value).items():
            if name in result and result[name] != kind:
                raise ValueError(f"{name}: inconsistent place formats across forms")
            result[name] = kind
        unmarked = PLACE.sub("", value)
        if re.search(r"%(?:\(|\d+\$|@|(?:ll)?[difus])", unmarked):
            raise ValueError(f"use named places in {value!r}")
    if len(values) > 1:
        other = places(values[-1])
        if result != other or not any(kind == "lld" for kind in other.values()):
            raise ValueError("a plural needs a named integer in 'other' and no extra places in 'one'")
        return other
    return result


def apply(folder, proposals):
    catalog = catalog_path(folder)
    data = load(catalog) if catalog.exists() else {"sourceLanguage": "en", "strings": {}, "version": "1.0"}
    strings = data["strings"]
    selected = defaultdict(list)
    for row in proposals:
        if row.get("apply"):
            path = (ROOT / row["file"]).resolve()
            if not path.is_relative_to(folder) or path.suffix != ".swift":
                raise ValueError(f"{row['file']}: not a Swift file in {folder}")
            selected[path].append(row)
    skipped = []
    changed = False
    for path, rows in selected.items():
        source = path.read_text(encoding="utf-8")
        matches = defaultdict(list)
        for literal in SwiftStrings(source).strings(nested=False):
            matches[literal_line(source, literal), literal.raw].append(literal)
        edits = {}
        for row in rows:
            location = f"{row['file']}:{row['line']}"
            found = matches[row["line"], row["literal"]]
            key = row.get("key")
            comment = row.get("comment")
            if len(found) != 1 or found[0].start in edits:
                skipped.append(f"{location}: literal is stale, nested, or not unique on this line")
                continue
            literal = found[0]
            if not literal.simple or not all(SIMPLE_EXPRESSION.fullmatch(arg) for arg in literal.arguments):
                skipped.append(f"{location}: write the complex literal by hand")
                continue
            if not key or not KEY.fullmatch(key) or not comment or not comment.strip():
                skipped.append(f"{location}: give the entry a key and a translator comment")
                continue
            parameters = [(value["name"], value["format"]) for value in row["places"]]
            value = literal.format(parameters)
            if (len(parameters) != len(literal.arguments) or len(dict(parameters)) != len(parameters)
                    or places(value) != dict(parameters)):
                skipped.append(f"{location}: give each interpolation a unique named place and format")
                continue
            if key in strings and english_values(key, strings[key]) != [value]:
                skipped.append(f"{location}: {key} already has different English")
                continue
            strings.setdefault(key, entry(value, comment))
            arguments = ", ".join(f"{swift_name(name)}: {arg}" for (name, _), arg in zip(parameters, literal.arguments))
            call = f".{catalog.stem}.{swift_name(key)}" + (f"({arguments})" if arguments else "")
            edits[literal.start] = (literal.end, f"String(localized: {call})")
        for start, (end, replacement) in sorted(edits.items(), reverse=True):
            source = source[:start] + replacement + source[end:]
        if edits:
            changed = True
            path.write_text(source, encoding="utf-8")
    if changed:
        data["strings"] = dict(sorted(strings.items()))
        save(catalog, data)
    return skipped


def catalog_files():
    return sorted(path for root in TARGETS
                  for path in (ROOT / root).rglob("*.xcstrings") if path.stem != "InfoPlist")


def translator_comment_error(key, comment):
    if not isinstance(comment, str) or not comment.strip():
        return "missing translator comment"
    words = " ".join(key.replace("_", " ").split())
    # A list of bare place names adds no meaning beyond the catalog's placeholders.
    note = re.sub(r"\s+places:\s*\w+(?:\s*,\s*\w+)*\.?$", "", comment.strip(), flags=re.IGNORECASE)
    normalized = " ".join(re.findall(r"[^\W_]+", note.casefold()))
    if normalized == words:
        return "translator comment only repeats the key; explain where the text is used"
    location = re.match(re.escape(words) + r" on (?:a |an |the )?(.+)", normalized)
    if (location and re.fullmatch(r"[^.?!;,:\n]+[.?!]?", note)
            and not re.search(r"\b(after|before|because|if|once|unless|until|when|while)\b", location[1])):
        return "translator comment only repeats the key and a location; explain what it means there"
    return None


def unfinished_languages(catalog):
    """A single translated sentence is enough for iOS to offer the whole app in that language."""
    found = {language for item in load(catalog)["strings"].values() for language in item["localizations"]} - APP_LANGUAGES
    return [f"{catalog.relative_to(ROOT)}: the app isn't offered in {language}, but a sentence has it" for language in sorted(found)]


def catalog_entries(catalog):
    data = load(catalog)
    if data["sourceLanguage"] != "en":
        raise ValueError("expected English sourceLanguage")
    entries = {}
    symbols = set()
    for key, item in data["strings"].items():
        symbol = swift_name(key)
        if not KEY.fullmatch(key) or symbol in symbols:
            raise ValueError(f"{key}: invalid or colliding Swift key")
        if item.get("extractionState") != "manual":
            raise ValueError(f"{key}: expected a manual entry")
        if error := translator_comment_error(key, item.get("comment")):
            raise ValueError(f"{key}: {error}")
        values = english_values(key, item)
        english = item["localizations"]["en"]
        if "substitutions" in english:
            name, _, variants = hidden_plural(key, english)
            if any(places(variant["stringUnit"]["value"]) for variant in variants.values()):
                raise ValueError(f"{key}: the forms of an unprinted count cannot have places")
            parameters = {**places(english["stringUnit"]["value"]), name: "lld"}
            # Xcode numbers the places of such a sentence as they stand in it, in every language by itself. In another order the values swap.
            order = list(parameters)[:-1]
            for language, entry in item["localizations"].items():
                if "substitutions" in entry and list(places(entry["stringUnit"]["value"])) != order:
                    raise ValueError(f"{key}: in {language} the values have to stay in the order of the English")
        else:
            parameters = typed_places(values)
        entries[key] = (values, parameters)
        symbols.add(symbol)
    return entries


def sister_source(catalog, entries):
    groups = defaultdict(list)
    for key in entries:
        if "__" in key:
            base, _ = key.split("__", 1)
            if base not in entries:
                raise ValueError(f"{key}: missing base entry {base}")
            groups[base].append(key)
    functions = []
    for base, sisters in sorted(groups.items()):
        if len(sisters) != 1:
            continue
        sister = sisters[0]
        _, parameters = entries[base]
        _, standin_parameters = entries[sister]
        if any(parameters.get(name) != kind for name, kind in standin_parameters.items()):
            # A different name (such as the worker's lead) is a hand-written form.
            continue
        removed = parameters.keys() - standin_parameters.keys()
        if len(removed) != 1 or parameters[next(iter(removed))] != "@":
            continue
        optional = next(iter(removed))
        types = {"@": "String", "lld": "Int"}
        params = ", ".join(f"{swift_name(name)}: {types[kind]}{'?' if name == optional else ''}"
                           for name, kind in parameters.items())
        base_args = ", ".join(f"{swift_name(name)}: {swift_name(name)}" for name in parameters)
        sister_args = ", ".join(f"{swift_name(name)}: {swift_name(name)}" for name in standin_parameters)
        fallback = f"{swift_name(sister)}" + (f"({sister_args})" if sister_args else "")
        name = swift_name(optional)
        functions.extend([
            f"    static func {swift_name(base)}({params}) -> LocalizedStringResource {{",
            f"        guard let {name} else {{ return {fallback} }}",
            f"        return {swift_name(base)}({base_args})",
            "    }", "",
        ])
    if not functions:
        return ""
    return "\n".join(["// Generated by scripts/words.py sisters. Do not edit.", "import Foundation", "",
                      f"nonisolated extension LocalizedStringResource.{catalog.stem} {{", *functions[:-1], "}", ""])


def sisters(catalogs):
    for catalog in catalogs:
        expected = sister_source(catalog, catalog_entries(catalog))
        path = catalog.with_name(f"{catalog.stem}+Sisters.swift")
        if expected:
            path.write_text(expected, encoding="utf-8")
        elif path.exists():
            if not path.read_text(encoding="utf-8").startswith("// Generated by scripts/words.py sisters."):
                raise ValueError(f"will not delete non-generated file {path}")
            path.unlink()


def swift_code(source):
    scanner = SwiftStrings(source)
    i, start, parts = 0, 0, []
    while i < len(source):
        end = scanner.comment_end(i)
        if end is None:
            literal = scanner.literal(i)
            if literal is None:
                i += 1
                continue
            parts.append(source[start:i])
            for begin, end in literal.argument_ranges:
                parts.extend([" " * (begin - i), swift_code(source[begin:end])])
                i = end
            parts.append(" " * (literal.end - i))
            i = start = literal.end
        else:
            parts += [source[start:i], " " * (end - i)]
            i = start = end
    return "".join(parts) + source[start:]


def before(source, ref):
    return subprocess.check_output(["git", "show", f"{ref}:{source}"], cwd=ROOT, text=True)


def files_at(folder, ref):
    return subprocess.check_output(
        ["git", "ls-tree", "-r", "-z", "--name-only", ref, "--", str(folder.relative_to(ROOT))], cwd=ROOT, text=True
    ).split("\0")


def repo_swift_files():
    return [path for folder in TARGETS for path in swift_files(ROOT / folder)]


def same_part(one, other):
    """Whether two files belong to the same part of the app. Code reaches only its own part's catalogs, and two parts may each
    have one of the same name."""
    return (LOWEST in one.parents) == (LOWEST in other.parents)


def area(path):
    """The folder a file belongs to: one of Alfonso, Alfonso itself, or an extension."""
    parts = path.relative_to(ROOT).parts
    return "/".join(parts[:2] if parts[0] == TARGETS[0] and len(parts) > 2 else parts[:1])


def areas_without_catalog(catalogs, sources, base):
    """The Swift files that stand below no catalog, by their area, and which of them the base commit has."""
    folders = [catalog.parent for catalog in catalogs]

    def outside(paths):
        return {path for path in paths if path.suffix == ".swift" and not any(path.is_relative_to(at) for at in folders)}

    old = outside(ROOT / name for target in TARGETS for name in files_at(ROOT / target, base)) if base else set()
    groups = defaultdict(set)
    for path in outside(sources) | old:
        groups[area(path)].add(path)
    return dict(sorted(groups.items())), {path.relative_to(ROOT).as_posix() for path in old}


def shape(value):
    return PLACE.sub(lambda match: "{}" if match[1] else "%", value)


def check_copy(place, paths, old_paths, sources, tables, known, kept, hand, base):
    """Check what stands in the code of one area, and that what left it stands in a catalog.

    tables: the entries and uses of each catalog that may hold the area's words; known: the entries that
    a record of a hand rewrite may name; place: what an error calls these catalogs.
    """
    errors = []
    values = defaultdict(list)
    for entries_there, uses_there in tables:
        for key, (forms, _) in entries_there.items():
            for value in forms:
                values[shape(value)].append((uses_there[key], value))
    # A literal that stays in Swift may move with its code into a file of the area that is new since the base.
    moved = Counter()
    for (name, raw), row in kept.items():
        if ROOT / name in paths and name not in old_paths:
            moved[raw] += row.get("count", 1)
    for path in sorted(paths):
        rel = path.relative_to(ROOT).as_posix()
        if (rel, None) in kept:
            continue
        source = sources.get(path, "")
        remaining = list(candidates(source))
        kept_count = Counter()
        for literal in remaining:
            identity = (rel, literal.raw)
            kept_count[identity] += 1
            if identity not in kept or kept_count[identity] > kept[identity].get("count", 1):
                errors.append(f"{rel}:{literal_line(source, literal)}: literal left behind: {literal.raw!r}")
        for identity in kept:
            if identity[0] == rel and kept_count[identity] < kept[identity].get("count", 1):
                errors.append(f"{rel}: stale kept rule for {identity[1]!r}")
        if base is None or rel not in old_paths:
            continue
        existing = Counter(literal.raw for literal in SwiftStrings(source).strings())
        original = before(rel, base)
        for literal in candidates(original):
            identity = (rel, literal.raw)
            if identity in kept:
                continue
            if existing[literal.raw]:
                existing[literal.raw] -= 1
                continue
            if moved[literal.raw]:
                moved[literal.raw] -= 1
                continue
            options = values["{}".join(literal.parts)]
            if not literal.arguments and options:
                continue
            if literal.arguments and any(matches_call(literal, calls, value) for calls, value in options):
                continue
            if identity in hand and any(matches_hand(literal, hand[identity], entries) for entries in known):
                continue
            line = literal_line(original, literal)
            errors.append(f"{rel}:{line} at {base}: removed English or its places missing from {place}: {literal.raw!r}")
    return errors


def matches_call(literal, calls, value):
    order = [swift_name(match[1]) for match in PLACE.finditer(value) if match[1]]
    for call in calls:
        # String(count) prints the same digits as the old interpolation, without the
        # separators that a catalog puts into a large integer.
        expected = [r"\b" + name + r"\s*:\s*(?:" + re.escape(arg) + r"|String\(" + re.escape(arg) + r"\))\s*(?=,|$)"
                    for name, arg in zip(order, literal.arguments)]
        if len(order) == len(literal.arguments) and all(re.search(arg, call) for arg in expected):
            return True
    return False


def matches_hand(literal, proof, entries):
    # A hand-written branch may expand an old interpolation into words. Its
    # fixed words still have to appear in order (including punctuation).
    for form, replacements in proof["forms"].items():
        if len(literal.arguments) != len(replacements):
            return False
        old = literal.parts[0]
        for replacement, tail in zip(replacements, literal.parts[1:]):
            old += replacement + tail
        values = [""]
        # Two keys stand for two sentences that Swift joins with a space.
        for part in form.split():
            key, _, category = part.partition("#")
            if key not in entries:
                return False
            choices = entries[key][0]
            if category:
                if category not in ("one", "other") or len(choices) != 2:
                    return False
                choices = [choices[int(category == "other")]]
            values = [f"{value} {choice}" if value else choice for value in values for choice in choices]
        # What a place holds where the old literal had the same words written out, such as {"count": "1"}.
        filled = proof.get("filled", {})
        values = [PLACE.sub(lambda place: filled.get(place[1], place[0]), value) for value in values]
        # What Swift joins into one place, such as {"%(list)@": "a, b"}.
        for place, text in proof.get("fills", {}).items():
            if not all(place in value for value in values):
                return False
            values = [value.replace(place, text) for value in values]
        values = [proof.get("prefix", "") + value + proof.get("suffix", "") for value in values]
        if not any((old in value if proof.get("fragment") else old == value) for value in values):
            return False
    return bool(proof["forms"])


def rules(path):
    data = load(path) if path.exists() else {}
    parsed = []
    for kind in ("kept", "composed"):
        group = {}
        for row in data.get(kind, []):
            # A generated file may be kept as a whole: the next import changes its literals.
            whole = kind == "kept" and "literal" not in row and row["file"].endswith(".generated.swift")
            identity = (row["file"], None if whole else row["literal"])
            if identity in group or not row["reason"].strip():
                raise ValueError(f"{identity}: duplicate rule or missing reason")
            group[identity] = row
        parsed.append(group)
    return parsed


def unchecked_folders(path):
    """Areas without a catalog that the check leaves out for now, each with its reason."""
    rows = (load(path) if path.exists() else {}).get("unchecked", [])
    if not all(row["reason"].strip() for row in rows):
        raise ValueError("unchecked: missing reason")
    return {row["folder"]: row["reason"] for row in rows}


def check_info_plists():
    """iOS shows these texts itself. The Info.plist, which Apple reads, and the catalog hold the same English."""
    errors = []
    for target, name in INFO_PLISTS.items():
        catalog = ROOT / name
        if not (ROOT / target / "Info.plist").exists():
            continue
        plist = plistlib.loads((ROOT / target / "Info.plist").read_bytes())
        shown = {key: text for key, text in plist.items() if key.endswith("UsageDescription") or key == "CFBundleDisplayName"}
        strings = load(catalog)["strings"] if catalog.exists() else {}
        for key in sorted(shown.keys() | strings.keys()):
            if key not in strings:
                errors.append(f"{name}: {key} of {target}/Info.plist has no entry")
            elif key not in shown:
                errors.append(f"{name}: {target}/Info.plist has no {key}")
            elif english_values(key, strings[key]) != [shown[key]]:
                errors.append(f"{name}: {key} has other English than project.yml and {target}/Info.plist")
            elif error := translator_comment_error(key, strings[key].get("comment")):
                errors.append(f"{name}: {key}: {error}")
    return errors


def check(catalogs, base, rules_path, unchecked=None):
    """unchecked: takes the areas that the check left out, with the number of their literals."""
    errors = check_info_plists()
    if base is not None:
        subprocess.run(["git", "rev-parse", "--verify", f"{base}^{{commit}}"], cwd=ROOT,
                       check=True, stdout=subprocess.DEVNULL)
    kept, hand = rules(rules_path)
    sources = {path: path.read_text(encoding="utf-8") for path in repo_swift_files()}
    checked = []
    shared = ({}, {})
    codes = {}  # Each file without its comments and texts, which most catalogs need.
    for catalog in catalogs:
        entries = catalog_entries(catalog)
        errors += unfinished_languages(catalog)
        generated = catalog.with_name(f"{catalog.stem}+Sisters.swift")
        expected = sister_source(catalog, entries)
        symbols = {swift_name(key): key for key in entries}
        # A type can have the area's name, as in HiringWire.Fleet.self. Only the catalog's own
        # namespace follows no other name.
        pattern = re.compile(r"(?:(?<!\w)|(?<=\bLocalizedStringResource))\.\s*" + re.escape(catalog.stem) + r"\s*\.\s*(\w+)")
        uses = defaultdict(list)
        for path, source in sources.items():
            if path == generated or catalog.stem not in source or not same_part(path, catalog):
                continue
            if path not in codes:
                codes[path] = swift_code(source)
            code = codes[path]
            for match in pattern.finditer(code):
                symbol = match[1]
                if symbol not in symbols:
                    errors.append(f"{path.relative_to(ROOT)}: unknown {catalog.stem} symbol {symbol}")
                    continue
                tail = match.end()
                while tail < len(code) and code[tail].isspace():
                    tail += 1
                call = ""
                if code[tail:tail + 1] == "(":
                    end, _ = SwiftStrings(source).expression(tail + 1)
                    call = source[tail + 1:end]
                uses[symbols[symbol]].append(call)
        contents = generated.read_text(encoding="utf-8") if generated.exists() else ""
        if contents != expected:
            errors.append(f"{generated.relative_to(ROOT)}: run scripts/words.py sisters")
        for key in entries:
            if uses[key]:
                continue
            if ("__" in key and re.search(r"\breturn " + swift_name(key) + r"\b", expected)
                    and uses[key.split("__", 1)[0]]):
                continue
            errors.append(f"{catalog.relative_to(ROOT)}: unused key {key}")
        checked.append((catalog, entries, uses))
        if catalog.stem == SHARED:
            shared = ({**shared[0], **entries}, {key: shared[1].get(key, []) + uses[key] for key in {**shared[0], **entries}})
    for catalog, entries, uses in checked:
        old = {name for name in files_at(catalog.parent, base) if name.endswith(".swift")} if base else set()
        paths = set(swift_files(catalog.parent)) | {ROOT / name for name in old}
        # The lowest part of the app has one catalog for its files in every folder, so a sentence
        # that left this folder's code may stand there.
        tables = [(entries, uses)] + ([] if catalog.stem == SHARED else [shared])
        errors += check_copy(catalog.name, paths, old, sources, tables, [{**shared[0], **entries}], kept, hand, base)
    groups, old = areas_without_catalog(catalogs, sources, base)
    left_out = unchecked_folders(rules_path)
    tables = [(entries, uses) for _, entries, uses in checked]
    for name, paths in groups.items():
        if name in left_out:
            if unchecked is not None:
                unchecked[name] = sum(1 for path in paths for _ in candidates(sources.get(path, "")))
            continue
        found = check_copy("every catalog", paths, old, sources, tables, [entries for entries, _ in tables], kept, hand, base)
        if found:
            errors += [f"{name}: this folder has no catalog, and words stand in its code"] + found
    return errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    propose_parser = commands.add_parser("propose")
    propose_parser.add_argument("folder", type=Path)
    propose_parser.add_argument("--android", type=Path,
                                default=Path(os.environ.get("ALFONSO_ANDROID_WORDS", str(ANDROID_WORDS))))
    apply_parser = commands.add_parser("apply")
    apply_parser.add_argument("folder", type=Path)
    apply_parser.add_argument("proposals", type=Path)
    commands.add_parser("sisters")
    check_parser = commands.add_parser("check")
    check_parser.add_argument("base", nargs="?")
    args = parser.parse_args(argv)
    try:
        if args.command in ("propose", "apply"):
            folder = args.folder.resolve()
            if not folder.is_relative_to(ROOT) or not folder.is_dir():
                raise ValueError("choose an existing folder in this checkout")
            if args.command == "propose":
                print(json.dumps(propose(folder, args.android), ensure_ascii=False, indent=2))
                return 0
            skipped = apply(folder, load(args.proposals))
            for warning in skipped:
                print(warning, file=sys.stderr)
            return int(bool(skipped))
        elif args.command == "sisters":
            sisters(catalog_files())
        else:
            catalogs = catalog_files()
            unchecked = {}
            errors = check(catalogs, args.base, ROOT / "scripts/words-kept.json", unchecked)
            for name, count in unchecked.items():
                print(f"Words: {name} has no catalog and is not checked; {count} literals look like words")
            if errors:
                print("\n".join(errors), file=sys.stderr)
                return 1
            print(f"Words: checked {len(catalogs)} area catalog(s)")
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f"words: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
