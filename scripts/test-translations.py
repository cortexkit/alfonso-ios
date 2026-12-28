#!/usr/bin/env python3
"""The way of a sentence out to a translator and back into a catalog."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
import translations as tr
import words


def text(value, comment="Where it stands."):
    return {"comment": comment, "extractionState": "manual", "localizations": {"en": words.unit(value)}}


def plural(one, other):
    return {**text(""), "localizations": {"en": {"variations": {"plural": {"one": words.unit(one), "other": words.unit(other)}}}}}


def hidden(value, one, other, number=1):
    return {**text(""), "localizations": {"en": {**words.unit(value), "substitutions": {"count": {
        "argNum": number, "formatSpecifier": "lld", "variations": {"plural": {"one": words.unit(one), "other": words.unit(other)}}}}}}}


ITEMS = {
    "waits_for": text("Waiting for %(computer)@"),
    "full": text("%(share)@%% full"),
    "sure": text("100% sure"),
    "files": plural("%(count)lld file", "%(count)lld files"),
    "pair_again": hidden("To see your Fonsos here again, pair %#@count@ again.", "it", "them"),
    "added": hidden("%(number)@ %#@count@ added", "line", "lines", 2),
}


class Translations(unittest.TestCase):
    def test_a_translator_reads_plain_sentences(self):
        said = {key: tr.english(key, item) for key, item in ITEMS.items()}
        self.assertEqual(said, {
            "waits_for": "Waiting for {computer}", "full": "{share}% full", "sure": "100% sure",
            "files": {"one": "{count} file", "other": "{count} files"},
            "pair_again": {"one": "To see your Fonsos here again, pair it again.", "other": "To see your Fonsos here again, pair them again."},
            "added": {"one": "{number} line added", "other": "{number} lines added"}})

    def test_the_english_comes_back_as_it_was(self):
        for key, item in ITEMS.items():
            made = tr.translation(key, item, tr.english(key, item), "de")
            again = {**item, "localizations": {"en": made}}
            self.assertEqual(tr.english(key, again), tr.english(key, item), key)
            self.assertEqual(tr.kinds(key, again), tr.kinds(key, item), key)

    def test_a_language_gets_all_of_its_forms(self):
        made = tr.translation("files", ITEMS["files"], {"one": "Un fichier", "many": "{count} de fichiers", "other": "{count} fichiers"}, "fr")
        self.assertEqual({form: unit["stringUnit"]["value"] for form, unit in made["variations"]["plural"].items()},
                         {"one": "Un fichier", "many": "%(count)lld de fichiers", "other": "%(count)lld fichiers"})
        with self.assertRaises(KeyError):
            tr.translation("files", ITEMS["files"], {"one": "Un fichier", "other": "{count} fichiers"}, "fr")

    def test_a_number_that_is_not_shown_decides_only_about_what_differs(self):
        made = tr.translation("pair_again", ITEMS["pair_again"],
                              {"one": "Kopple ihn wieder, um deine Fonsos zu sehen.", "other": "Kopple sie wieder, um deine Fonsos zu sehen."}, "de")
        self.assertEqual(made["stringUnit"]["value"], "Kopple %#@count@ wieder, um deine Fonsos zu sehen.")
        forms = made["substitutions"]["count"]["variations"]["plural"]
        self.assertEqual({form: unit["stringUnit"]["value"] for form, unit in forms.items()}, {"one": "ihn", "other": "sie"})

    def test_equal_forms_still_have_something_to_choose(self):
        made = tr.translation("added", ITEMS["added"], {"other": "添加了 {number} 行"}, "zh-Hans")
        self.assertIn("%#@count@", made["stringUnit"]["value"])
        self.assertEqual(made["substitutions"]["count"]["variations"]["plural"]["other"]["stringUnit"]["value"], "行")
        made = tr.translation("added", ITEMS["added"], {"other": "添加的行数 {number}"}, "zh-Hans")
        self.assertEqual(made["stringUnit"]["value"], "%#@count@ %(number)@")

    def test_a_name_never_ends_up_where_xcode_allows_none(self):
        with self.assertRaises(ValueError):
            tr.translation("added", ITEMS["added"], {"one": "{number} satır eklendi", "other": "eklenen satır: {number}"}, "tr")

    def test_a_translation_goes_back_as_it_was_written(self):
        for key, text in {"waits_for": "Warten auf {computer}", "full": "{share}% voll", "files": {"one": "{count} Datei", "other": "{count} Dateien"},
                          "pair_again": {"one": "Kopple ihn wieder.", "other": "Kopple sie wieder."}}.items():
            item = json.loads(json.dumps(ITEMS[key]))
            self.assertIsNone(tr.handed(key, item, "de"))
            item["localizations"]["de"] = tr.translation(key, item, text, "de")
            self.assertEqual(tr.handed(key, item, "de"), text)

    def test_two_catalogs_of_one_name_have_a_file_each(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            files = [root / "Alfonso" / "Shared" / "Shared.xcstrings", root / "Alfonso" / "Base" / "Shared" / "Shared.xcstrings",
                     root / "Alfonso" / "Base" / "Mentions" / "Mentions.xcstrings"]
            with mock.patch.object(tr.words, "ROOT", root), mock.patch.object(tr.words, "catalog_files", return_value=files):
                self.assertEqual([tr.area(path) for path in files], ["iphone-shared", "iphone-shared-base", "iphone-mentions"])

    def test_the_way_out_and_back(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            catalog = root / "Alfonso" / "Home" / "Home.xcstrings"
            catalog.parent.mkdir(parents=True)
            words.save(catalog, {"sourceLanguage": "en", "strings": ITEMS, "version": "1.0"})
            shared = root / "app-texts"
            (shared / "en").mkdir(parents=True)
            words.save(shared / "en" / "chat.json", {"waits_for": {"en": "Waiting for {computer}", "note": "a state"}, "sure": {"en": "Sure", "note": "a button"}})
            with mock.patch.object(tr.words, "ROOT", root), mock.patch("builtins.print"):
                tr.export(shared)
                handed_out = json.loads((shared / "en" / "iphone-home.json").read_text())
                self.assertNotIn("waits_for", handed_out, "the Android app hands it out")
                self.assertIn("sure", handed_out, "the same key with other words is another sentence")
                (shared / "de").mkdir()
                words.save(shared / "de" / "chat.json", {"waits_for": {"en": "Waiting for {computer}", "is": "Warten auf {computer}"}, "sure": {"en": "Sure", "is": "Sicher"}})
                words.save(shared / "de" / "iphone-home.json", {"full": {"en": "It was other English", "is": "{share}% voll"}})
                self.assertFalse(tr.take(shared, "de"))
            taken = {key: item["localizations"].get("de") for key, item in json.loads(catalog.read_text())["strings"].items()}
            self.assertEqual(taken["waits_for"], words.unit("Warten auf %(computer)@"))
            self.assertIsNone(taken["sure"])
            self.assertIsNone(taken["full"], "its English has changed since")
            # What was translated only here goes back to the others, and nothing that they already have.
            item = json.loads(catalog.read_text())
            item["strings"]["added"]["localizations"]["de"] = tr.translation("added", ITEMS["added"], {"one": "{number} Zeile dazu", "other": "{number} Zeilen dazu"}, "de")
            words.save(catalog, item)
            with mock.patch.object(tr.words, "ROOT", root), mock.patch("builtins.print"):
                tr.give_back(shared, "de")
            held = json.loads((shared / "de" / "iphone-home.json").read_text())
            self.assertEqual(sorted(held), ["added", "full"])
            self.assertEqual(held["added"]["is"], {"one": "{number} Zeile dazu", "other": "{number} Zeilen dazu"})


if __name__ == "__main__":
    unittest.main()
