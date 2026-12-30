#!/usr/bin/env python3
"""Hands the app's sentences to translators and takes the translations back.

  translations.py export <folder>              writes <folder>/en/iphone-<area>.json, one for each string catalog
  translations.py import <folder> <language>   puts the translations of a language into the catalogs
  translations.py return <folder> <language>   gives the folder what only the catalogs have, such as a translation corrected here

The folder is shared with the Android app. A file has {key: {"en": text, "note": what it is and where}}, and a translation has
{key: {"en": the English that was translated, "is": text}}. A text is a string, or {"one": …, "other": …} where a number decides, and a
place for a value is {name}. A translation is only taken where its key and its English are the same as in the catalog, no matter in which
file it stands: both apps have many sentences in common. `check.py` in that folder says whether a translation is right; run it first.

A sentence that both apps have is left out of the export, because the Android app hands it out: it stands in en/ already then.
"""
import json
from pathlib import Path
import re
import sys

import words

LANGUAGES = {"tr": ["one", "other"], "de": ["one", "other"], "es": ["one", "many", "other"], "fr": ["one", "many", "other"], "zh-Hans": ["other"]}


def readable(value):
    """`%(name)@` and `%(count)lld` as `{name}` and `{count}`, and a printed percent sign as it is."""
    return words.PLACE.sub(lambda m: "%" if m[1] is None else "{" + m[1] + "}", value)


def written(text, kinds):
    """The way back. `kinds` says for each place whether it takes a text or a number."""
    parts = re.split(r"\{([a-z][a-z0-9_]*)\}", text)
    if any(name not in kinds for name in parts[1::2]):
        raise ValueError(f"a value that the English doesn't have: {text}")
    percent = "%%" if kinds else "%"
    return "".join(f"%({part}){kinds[part]}" if i % 2 else part.replace("%", percent) for i, part in enumerate(parts))


def english(key, item):
    """The English as a translator reads it: one text, or a text for each form."""
    forms = [readable(value) for value in words.english_values(key, item)]
    return forms[0] if len(forms) == 1 else dict(zip(("one", "other"), forms))


def kinds(key, item):
    result = {}
    for value in words.english_values(key, item):
        result.update(words.places(value))
    return result


def around(forms):
    """What the forms have in common at both ends, in whole words, and what is different between them."""
    split = {form: re.findall(r"\s*\S+", text) for form, text in forms.items()}
    rows = list(split.values())
    if len({"".join(row) for row in rows}) == 1:
        # Nothing differs, but there has to be something to choose. Any word does that isn't a value.
        row = rows[0]
        place = max((i for i, word in enumerate(row) if "{" not in word), default=0)
        gap = row[place][:len(row[place]) - len(row[place].lstrip())]
        return "".join(row[:place]) + gap, {form: row[place].strip() for form in forms}, "".join(row[place + 1:])
    shortest = min(map(len, rows))
    start = 0
    while start < shortest and len({row[start] for row in rows}) == 1:
        start += 1
    end = 0
    while end < shortest - start and len({row[len(row) - 1 - end] for row in rows}) == 1:
        end += 1
    # One form may lack nothing but still needs a word of its own, because an empty one isn't allowed.
    if any(len(row) == start + end for row in rows):
        start, end = (start - 1, end) if start else (start, end - 1)
    first = rows[0]
    middles = {form: "".join(row[start:len(row) - end]) for form, row in split.items()}
    lead = " " if all(middle.startswith(" ") for middle in middles.values()) else ""
    return "".join(first[:start]) + lead, {form: middle.strip() for form, middle in middles.items()}, "".join(first[len(first) - end:]) if end else ""


def translation(key, item, text, language):
    """A catalog's entry for one language, from the text of a translator."""
    of = kinds(key, item)
    source = item["localizations"]["en"]
    if "substitutions" not in source:
        if isinstance(text, str):
            return words.unit(written(text, of))
        return {"variations": {"plural": {form: words.unit(written(text[form], of)) for form in LANGUAGES[language]}}}
    if isinstance(text, str):
        text = {form: text for form in LANGUAGES[language]}
    # The number decides here without being shown. Xcode allows no names inside of such forms, so they have to stand outside.
    name, marker, _ = words.hidden_plural(key, source)
    before, middles, after = around({form: text[form] for form in LANGUAGES[language]})
    if any("{" in middle for middle in middles.values()):
        raise ValueError("a value stands inside of what differs between the forms")
    order = list(words.places(source["stringUnit"]["value"]))
    if [m for m in re.findall(r"\{([a-z0-9_]+)\}", before + after)] != order:
        raise ValueError("the values of a sentence with a number that isn't shown have to stay in the order of the English")
    return {**words.unit(written(before, of) + marker + written(after, of)),
            "substitutions": {name: {"argNum": len(order) + 1, "formatSpecifier": "lld",
                                     "variations": {"plural": {form: words.unit(middle.replace("%", "%%")) for form, middle in middles.items()}}}}}


def handed(key, item, language):
    """The way back from `translation`: the text as a translator would have written it, or None."""
    entry = item["localizations"].get(language)
    if entry is None:
        return None
    if "substitutions" in entry:
        name, marker, _ = words.hidden_plural(key, item["localizations"]["en"])
        forms = entry["substitutions"][name]["variations"]["plural"]
        return {form: readable(entry["stringUnit"]["value"].replace(marker, unit["stringUnit"]["value"])) for form, unit in forms.items()}
    if "variations" in entry:
        return {form: readable(unit["stringUnit"]["value"]) for form, unit in entry["variations"]["plural"].items()}
    return readable(entry["stringUnit"]["value"])


def catalogs():
    """The catalogs of the pages, and those of the texts that iOS itself shows."""
    return words.catalog_files() + [path for name in words.INFO_PLISTS.values() if (path := words.ROOT / name).exists()]


def area(path):
    # Both of the InfoPlist catalogs have the same file name, and a catalog in Alfonso/Base can have that of one in Alfonso.
    if path.stem == "InfoPlist":
        return "iphone-system" if path.parent.name == "Resources" else "iphone-system-share"
    has_twin = sum(other.stem == path.stem for other in words.catalog_files()) > 1
    return "iphone-" + path.stem.lower() + ("-base" if has_twin and "Base" in path.relative_to(words.ROOT).parts else "")


def read_all(folder, language):
    found = {}
    for path in sorted((folder / language).glob("*.json")):
        for key, entry in words.load(path).items():
            found.setdefault(key, []).append((path.stem, entry))
    return found


def export(folder):
    others = {key: [e["en"] for name, e in entries if not name.startswith("iphone-")] for key, entries in read_all(folder, "en").items()}
    (folder / "en").mkdir(parents=True, exist_ok=True)
    total = shared = 0
    for path in catalogs():
        out = {}
        for key, item in sorted(words.load(path)["strings"].items()):
            text = english(key, item)
            total += 1
            if text in others.get(key, []):
                shared += 1
                continue
            out[key] = {"en": text, "note": item["comment"]}
        target = folder / "en" / f"{area(path)}.json"
        if out:
            words.save(target, out)
        elif target.exists():
            target.unlink()
    print(f"{total} sentences, {shared} of them handed out by the Android app")


def take(folder, language):
    memory = read_all(folder, language)
    taken, missing, problems = 0, 0, []
    for path in catalogs():
        data, own = words.load(path), area(path)
        for key, item in data["strings"].items():
            source = english(key, item)
            fitting = [entry["is"] for _, entry in sorted(memory.get(key, []), key=lambda x: x[0] != own) if entry.get("en") == source and entry.get("is")]
            item["localizations"].pop(language, None)
            if not fitting:
                missing += 1
                continue
            try:
                item["localizations"][language] = translation(key, item, fitting[0], language)
                taken += 1
            except (KeyError, ValueError) as problem:
                problems.append(f"{path.stem} {key}: {problem}")
        words.save(path, data)
    print(f"{language}: {taken} taken, {missing} missing")
    if problems:
        print("\n".join(problems), file=sys.stderr)
    return bool(problems)


def give_back(folder, language):
    memory, sources = read_all(folder, language), read_all(folder, "en")
    given = {}
    for path in catalogs():
        for key, item in words.load(path)["strings"].items():
            source, text = english(key, item), handed(key, item, language)
            if text is None or any(entry.get("en") == source and entry.get("is") for _, entry in memory.get(key, [])):
                continue
            # A translation stands in the file that its English is in.
            name = next((name for name, entry in sources.get(key, []) if entry["en"] == source), None)
            if name:
                given.setdefault(name, {})[key] = {"en": source, "is": text}
    for name, texts in given.items():
        target = folder / language / f"{name}.json"
        held = words.load(target) if target.exists() else {}
        words.save(target, dict(sorted({**held, **texts}.items())))
    print(f"{language}: {sum(map(len, given.values()))} given back")


def main(arguments):
    if len(arguments) == 2 and arguments[0] == "export":
        return export(Path(arguments[1]))
    if len(arguments) == 3 and arguments[0] == "import" and arguments[2] in LANGUAGES:
        return take(Path(arguments[1]), arguments[2])
    if len(arguments) == 3 and arguments[0] == "return" and arguments[2] in LANGUAGES:
        return give_back(Path(arguments[1]), arguments[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
