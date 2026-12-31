#!/usr/bin/env python3
"""Exercise the wording gate without Xcode or a sibling checkout."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
import words


class WordsTests(unittest.TestCase):
    def setUp(self):
        scratch = words.ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        workspace = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(workspace.cleanup)
        # `target` can be a link to another disk, and the script resolves the paths that it compares.
        self.root = Path(workspace.name).resolve()
        override = patch.object(words, "ROOT", self.root)
        override.start()
        self.addCleanup(override.stop)
        self.area = self.root / "Alfonso/Asks"
        self.area.mkdir(parents=True)
        self.swift = self.area / "Ask.swift"
        self.table = self.area / "Asks.xcstrings"
        self.rules = self.root / "words-kept.json"

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True)

    def baseline(self, source):
        self.swift.write_text(source, encoding="utf-8")
        self.git("init", "-q")
        self.git("add", "Alfonso")
        self.git("-c", "user.name=Words Tests", "-c", "user.email=words@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", "Baseline")
        return self.git("rev-parse", "HEAD").strip()

    def write_catalog(self, source, **entries):
        self.swift.write_text(source, encoding="utf-8")
        self.table.write_text(json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {
            key: value if isinstance(value, dict) else words.entry(value, "Test caption.")
            for key, value in entries.items()
        }}), encoding="utf-8")

    def check(self, base=None):
        return "\n".join(words.check([self.table], base, self.rules))

    def test_dropped_word(self):
        base = self.baseline('let x = "Try again now."\n')
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again.")
        self.assertIn("removed English or its places missing", self.check(base))
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again now.")
        self.assertEqual(self.check(base), "")

    def test_swapped_place(self):
        base = self.baseline(r'let x = "From \(start) to \(end)."')
        source = 'let x = String(localized: .Asks.route(origin: start, destination: end))'
        self.write_catalog(source, route="From %(destination)@ to %(origin)@.")
        self.assertIn("removed English or its places missing", self.check(base))
        self.write_catalog(source, route="From %(origin)@ to %(destination)@.")
        self.assertEqual(self.check(base), "")

    def test_a_sentence_may_move_to_the_catalog_of_the_lowest_part(self):
        base = self.baseline('let x = "Unnamed computer"; let y = "Key \\(key)"')
        self.write_catalog('let x = String(localized: .Shared.unnamed); let y = String(localized: .Shared.mark(key: key))\n'
                           'let z = String(localized: .Asks.retry)', retry="Try again.")
        shared = self.root / "Alfonso/Shared/Shared.xcstrings"
        shared.parent.mkdir()

        def check(**entries):
            words.save(shared, {"sourceLanguage": "en", "version": "1.0", "strings": {
                key: words.entry(value, "Test caption.") for key, value in entries.items()}})
            return "\n".join(words.check([self.table, shared], base, self.rules))

        self.assertEqual(check(unnamed="Unnamed computer", mark="Key %(key)@"), "")
        errors = check(unnamed="Computer", mark="Code %(key)@")
        self.assertEqual(errors.count("removed English or its places missing"), 2, errors)

    def test_missing_sister_and_stale_generated_overload(self):
        source = 'let x = String(localized: .Asks.waitsFor(computer: name))'
        self.write_catalog(source, waits_for="Waiting for %(computer)@", waits_for__the_computer="Waiting for the computer")
        self.assertIn("run scripts/words.py sisters", self.check())
        words.sisters([self.table])
        self.assertEqual(self.check(), "")
        self.write_catalog(source, waits_for="Waiting for %(computer)@")
        self.assertIn("run scripts/words.py sisters", self.check())

    def test_multiple_sisters_are_selected_by_hand(self):
        calls = 'let words = String(localized: unknown ? .Asks.waitsForTheFonso : .Asks.waitsFor(name: name))'
        entries = dict(waits_for="Waiting for %(name)@", waits_for__the_fonso="Waiting for the Fonso",
                       waits_for__the_worker="Waiting for the worker")
        self.write_catalog(calls, **entries)
        self.assertIn("unused key waits_for__the_worker", self.check())
        self.write_catalog(calls + '\nlet other = String(localized: .Asks.waitsForTheWorker)', **entries)
        self.assertEqual(self.check(), "")

    def test_unknown_and_unused_key(self):
        self.write_catalog('let x = String(localized: .Asks.retry)\n// .Asks.oldRetry', old_retry="Try again.")
        errors = self.check()
        self.assertIn("unknown Asks symbol retry", errors)
        self.assertIn("unused key old_retry", errors)

    def test_one_sentence_in_another_language_is_refused(self):
        self.write_catalog('let a = String(localized: .Asks.retry)', retry="Try again")
        catalog = words.load(self.table)
        catalog["strings"]["retry"]["localizations"]["fr"] = words.unit("Réessayer")
        words.save(self.table, catalog)
        self.assertIn("the app isn't offered in fr", self.check())

    def test_a_type_may_have_the_name_of_an_area(self):
        self.write_catalog('let a = Wire.Asks.self; let b = LocalizedStringResource.Asks.retry', retry="Try again")
        self.assertEqual(self.check(), "")
        self.write_catalog('let a = Wire.Asks.retry', retry="Try again")
        self.assertIn("unused key retry", self.check())

    def test_usage_inside_an_interpolation_is_code(self):
        source = r'let x = "[\(String(localized: .Asks.retry))]"'
        self.write_catalog(source, retry="Try again.")
        self.assertEqual(self.check(), "")

    def test_left_behind_and_kept_count(self):
        source = 'let x = String(localized: .Asks.retry)\nprint("Run failed.")\n'
        self.write_catalog(source, retry="Try again.")
        self.assertIn('literal left behind: \'"Run failed."\'', self.check())
        words.save(self.rules, {"kept": [{"file": "Alfonso/Asks/Ask.swift", "literal": '"Run failed."', "reason": "Log."}]})
        self.assertEqual(self.check(), "")
        self.swift.write_text(source + 'let title = "Run failed."\n', encoding="utf-8")
        self.assertIn("literal left behind", self.check())

    def test_plural_keeps_both_english_forms(self):
        base = self.baseline('let one = "1 note"\nlet many = "\\(count) notes"\n')
        source = 'let label = String(localized: .Asks.noteCount(count: count))'
        forms = {"one": words.unit("1 note"), "other": words.unit("%(count)lld notes")}
        item = {"comment": "Label beside a document; count: unsent notes, such as 3.", "extractionState": "manual",
                "localizations": {"en": {"variations": {"plural": forms}}}}
        self.write_catalog(source, note_count=item)
        self.assertEqual(self.check(base), "")
        forms["one"] = words.unit("1 entry")
        self.write_catalog(source, note_count=item)
        self.assertIn("removed English or its places missing", self.check(base))
        del forms["one"]
        self.write_catalog(source, note_count=item)
        with self.assertRaisesRegex(ValueError, "one and other"):
            self.check(base)

    def test_hidden_plural_is_still_counted_and_checks_each_form(self):
        base = self.baseline('let title = count == 1 ? "Question" : "Questions"')
        item = words.entry("%#@count@", "Question count, not printed.")
        item["localizations"]["en"]["substitutions"] = {"count": {"argNum": 1, "formatSpecifier": "lld",
            "variations": {"plural": {"one": words.unit("Question"), "other": words.unit("Questions")}}}}
        self.write_catalog('let title = String(localized: .Asks.questions(count: count))', questions=item)
        self.assertEqual(self.check(base), "")
        self.assertEqual(words.catalog_entries(self.table)["questions"][1], {"count": "lld"})

    def test_composed_suffix_only_covers_what_swift_still_appends(self):
        base = self.baseline(r'let x = "\(name) stayed.\n" + reason')
        self.write_catalog(r'let x = String(localized: .Asks.stayed(name: name)) + "\n" + reason', stayed="%(name)@ stayed.")
        self.assertIn("removed English or its places missing", self.check(base))
        row = {"file": "Alfonso/Asks/Ask.swift", "literal": r'"\(name) stayed.\n"', "reason": "Swift adds the line break.",
               "forms": {"stayed": ["%(name)@"]}, "suffix": "\n"}
        words.save(self.rules, {"composed": [row]})
        self.assertEqual(self.check(base), "")
        words.save(self.rules, {"composed": [{**row, "suffix": " "}]})
        self.assertIn("removed English or its places missing", self.check(base))

    def test_composed_fill_shows_what_swift_puts_into_one_place(self):
        base = self.baseline(r'let x = "\(a), \(b) and \(count) others"')
        self.write_catalog(r'let x = String(localized: .Asks.others(list: a + b, count: count))',
                           others="%(list)@ and %(count)lld others")
        row = {"file": "Alfonso/Asks/Ask.swift", "literal": r'"\(a), \(b) and \(count) others"', "reason": "One place takes the list.",
               "forms": {"others": ["a", "b", "%(count)lld"]}, "fills": {"%(list)@": "a, b"}}
        words.save(self.rules, {"composed": [row]})
        self.assertEqual(self.check(base), "")
        for fills in ({"%(list)@": "a b"}, {"%(list)@": "a, b", "%(other)@": "c"}):
            words.save(self.rules, {"composed": [{**row, "fills": fills}]})
            self.assertIn("removed English or its places missing", self.check(base))

    def test_a_kept_literal_may_move_into_a_new_file(self):
        base = self.baseline('let pattern = "Weekday pattern"\nlet x = "Paused."')
        self.write_catalog('let x = String(localized: .Asks.paused)', paused="Paused.")
        (self.root / "Alfonso/Asks/AskDates.swift").write_text('let pattern = "Weekday pattern"\n')
        self.assertIn("removed English or its places missing", self.check(base))
        words.save(self.rules, {"kept": [{"file": "Alfonso/Asks/AskDates.swift", "literal": '"Weekday pattern"', "reason": "Date pattern."}]})
        self.assertEqual(self.check(base), "")
        (self.root / "Alfonso/Asks/AskDates.swift").write_text('let pattern = "Another pattern"\n')
        self.assertIn("stale kept rule", self.check(base))

    def hidden_reason(self, **changes):
        item = words.entry("%(computer)@ asks for %(check)@ before %#@count@ there.", "Reason; count: permissions, not printed.")
        item["localizations"]["en"]["substitutions"] = {"count": {"argNum": 3, "formatSpecifier": "lld",
            "variations": {"plural": {"one": words.unit("it counts"), "other": words.unit("they count")}}, **changes}}
        return item

    def test_hidden_plural_beside_names(self):
        base = self.baseline(r'let x = "\(computer) asks for \(check) before \(count == 1 ? "it counts" : "they count") there."')
        source = 'let x = String(localized: .Asks.reason(computer: computer, check: check, count: count))'
        def rule(literal, **forms):
            return {"file": "Alfonso/Asks/Ask.swift", "literal": literal, "reason": "One plural sentence.", "fragment": True,
                    "forms": {f"reason#{form}": filled for form, filled in forms.items()}}
        whole = r'"\(computer) asks for \(check) before \(count == 1 ? "it counts" : "they count") there."'
        words.save(self.rules, {"composed": [
            rule(whole, one=["%(computer)@", "%(check)@", "it counts"], other=["%(computer)@", "%(check)@", "they count"]),
            rule('"it counts"', one=[]), rule('"they count"', other=[])]})
        self.write_catalog(source, reason=self.hidden_reason())
        self.assertEqual(self.check(base), "")
        self.assertEqual(words.catalog_entries(self.table)["reason"][1], {"computer": "@", "check": "@", "count": "lld"})
        turkish = self.hidden_reason()
        turkish["localizations"]["tr"] = {**turkish["localizations"]["en"], **words.unit("%(check)@: %(computer)@ %#@count@.")}
        self.write_catalog(source, reason=turkish)
        with self.assertRaisesRegex(ValueError, "in tr the values have to stay in the order"):
            self.check(base)
        self.write_catalog(source, reason=self.hidden_reason(argNum=1))
        with self.assertRaisesRegex(ValueError, "after any named text places"):
            self.check(base)

    def test_an_integer_may_be_passed_as_its_digits(self):
        base = self.baseline(r'let x = "Removed \(total)"')
        self.write_catalog('let x = String(localized: .Asks.removed(total: String(total)))', removed="Removed %(total)@")
        self.assertEqual(self.check(base), "")
        self.write_catalog('let x = String(localized: .Asks.removed(total: String(shown)))', removed="Removed %(total)@")
        self.assertIn("removed English or its places missing", self.check(base))

    def test_a_sentence_may_leave_its_trailing_space_in_swift(self):
        base = self.baseline('let x = "It was saved. " + reason')
        self.write_catalog('let x = String(localized: .Asks.saved) + " " + reason', saved="It was saved.")
        rule = {"file": "Alfonso/Asks/Ask.swift", "literal": '"It was saved. "', "reason": "Two sentences.", "forms": {"saved": []}}
        words.save(self.rules, {"composed": [rule]})
        self.assertIn("removed English or its places missing", self.check(base))
        words.save(self.rules, {"composed": [{**rule, "suffix": " "}]})
        self.assertEqual(self.check(base), "")

    def test_two_joined_sentences_prove_one_literal(self):
        base = self.baseline('let x = "Revoke on \\(computer). \\(name) will have to ask again."')
        self.write_catalog('let x = [String(localized: .Asks.revoke(computer: computer)), String(localized: .Asks.asks(name: name))]',
                           revoke="Revoke on %(computer)@.", asks="%(name)@ will have to ask again.")
        rule = {"file": "Alfonso/Asks/Ask.swift", "reason": "Two sentences.",
                "literal": '"Revoke on \\(computer). \\(name) will have to ask again."', "forms": {"revoke asks": ["%(computer)@", "%(name)@"]}}
        words.save(self.rules, {"composed": [rule]})
        self.assertEqual(self.check(base), "")
        words.save(self.rules, {"composed": [{**rule, "forms": {"asks revoke": rule["forms"]["revoke asks"]}}]})
        self.assertIn("removed English or its places missing", self.check(base))

    def test_a_filled_place_proves_words_that_were_written_out(self):
        base = self.baseline('let x = "1 paid call"')
        self.write_catalog('let x = String(localized: .Asks.calls(count: String(count)))', calls="%(count)@ paid call")
        rule = {"file": "Alfonso/Asks/Ask.swift", "literal": '"1 paid call"', "reason": "The number is a place now.", "forms": {"calls": []}}
        words.save(self.rules, {"composed": [rule]})
        self.assertIn("removed English or its places missing", self.check(base))
        words.save(self.rules, {"composed": [{**rule, "filled": {"count": "1"}}]})
        self.assertEqual(self.check(base), "")

    def test_a_place_is_named_once_in_a_sentence(self):
        self.write_catalog('let x = String(localized: .Asks.sync(computer: name))', sync="%(computer)@ stops until %(computer)@ syncs.")
        with self.assertRaisesRegex(ValueError, "a name of its own"):
            self.check()

    def test_a_folder_without_a_catalog_is_named(self):
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again.")
        files = {"Alfonso/Fed/Dial.swift": '"Dial failed."', "Alfonso/App.swift": '"Not connected."', "AlfonsoShare/Page.swift": '"Send to"'}
        for name, literal in files.items():
            (self.root / name).parent.mkdir(exist_ok=True)
            (self.root / name).write_text(f"let x = {literal}\n", encoding="utf-8")
        errors = self.check()
        for name in ("Alfonso", "Alfonso/Fed", "AlfonsoShare"):
            self.assertIn(f"{name}: this folder has no catalog", errors)
        kept = [{"file": name, "literal": literal, "reason": "Log."} for name, literal in files.items()]
        words.save(self.rules, {"kept": kept})
        self.assertEqual(self.check(), "")
        words.save(self.rules, {"kept": kept[:2], "unchecked": [{"folder": "AlfonsoShare", "reason": "Moves next."}]})
        left_out = {}
        self.assertEqual(words.check([self.table], None, self.rules, left_out), [])
        self.assertEqual(left_out, {"AlfonsoShare": 1})

    def test_a_folder_without_a_catalog_hands_its_words_to_another(self):
        wire = self.root / "Alfonso/Wire/Reply.swift"
        wire.parent.mkdir()
        wire.write_text('let x = "It was refused."\n', encoding="utf-8")
        base = self.baseline("")
        wire.write_text("let x = refused\n", encoding="utf-8")
        self.write_catalog('let x = String(localized: .Asks.refused)', refused="It was refused twice.")
        self.assertIn("removed English or its places missing from every catalog", self.check(base))
        self.write_catalog('let x = String(localized: .Asks.refused)', refused="It was refused.")
        self.assertEqual(self.check(base), "")

    def test_only_a_generated_file_is_kept_as_a_whole(self):
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again.")
        names = self.area / "Names.generated.swift"
        names.write_text('let names = ["Acme Cloud", "Other"]\n', encoding="utf-8")
        self.assertIn("literal left behind", self.check())
        words.save(self.rules, {"kept": [{"file": "Alfonso/Asks/Names.generated.swift", "reason": "Names of companies."}]})
        self.assertEqual(self.check(), "")
        words.save(self.rules, {"kept": [{"file": "Alfonso/Asks/Ask.swift", "reason": "Names of companies."}]})
        with self.assertRaises(KeyError):
            self.check()

    def test_texts_that_ios_shows_are_the_same_in_both_places(self):
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again.")
        prompts = {"CFBundleDisplayName": "Alfonso", "NSCameraUsageDescription": "Alfonso uses the camera."}
        for target, name in words.INFO_PLISTS.items():
            catalog = self.root / name
            for folder in (self.root / target, catalog.parent):
                folder.mkdir(parents=True, exist_ok=True)
            (self.root / target / "Info.plist").write_bytes(plistlib.dumps({**prompts, "CFBundleName": "$(PRODUCT_NAME)"}))

            def check(**strings):
                words.save(catalog, {"sourceLanguage": "en", "version": "1.0", "strings": {
                    key: words.entry(text, "Shown in a question of iOS.") for key, text in strings.items()}})
                return self.check()

            self.assertIn(f"NSCameraUsageDescription of {target}/Info.plist has no entry", check(CFBundleDisplayName="Alfonso"))
            self.assertIn("has other English", check(**{**prompts, "NSCameraUsageDescription": "Alfonso uses a camera."}))
            self.assertIn("Info.plist has no NSMicrophoneUsageDescription", check(**prompts, NSMicrophoneUsageDescription="Voice."))
            self.assertEqual(check(**prompts), "")

    def test_the_catalog_of_an_info_plist_is_not_the_areas_catalog(self):
        self.write_catalog('let x = String(localized: .Asks.retry)', retry="Try again.")
        (self.area / "InfoPlist.xcstrings").write_text("{}", encoding="utf-8")
        self.assertEqual(words.catalog_path(self.area), self.table)

    def test_propose_prefers_android_file_and_apply_leaves_complex_expression(self):
        android = self.root / "android.json"
        words.save(android, [
            {"key": "wrong_role", "iphone": "Try again", "file": "Alfonso/Home/Home.swift", "same": True},
            {"key": "try_now", "iphone": "Try again", "file": "Alfonso/Asks/Ask.swift", "same": True},
            {"key": "waiting", "iphone": "Waiting for {name}", "file": "Alfonso/Asks/Ask.swift", "same": True},
        ])
        original = 'let title = "Try again" // "Not a candidate"\nlet detail = "Waiting for \\(name ?? "the computer")"'
        self.swift.write_text(original, encoding="utf-8")
        proposals = words.propose(self.area, android)
        self.assertEqual([row["key"] for row in proposals], ["try_now", "waiting", None])
        for row in proposals[:2]:
            row.update(apply=True, comment="Action on the page.")
        skipped = words.apply(self.area, proposals)
        self.assertEqual(len(skipped), 1)
        self.assertIn("complex literal", skipped[0])
        self.assertIn('String(localized: .Asks.tryNow)', self.swift.read_text(encoding="utf-8"))
        self.assertIn(original.splitlines()[-1], self.swift.read_text(encoding="utf-8"))

    def test_requires_a_translator_comment(self):
        for comment in (None, "  "):
            with self.subTest(comment=comment):
                entry = words.entry("Try again.", comment)
                if comment is None:
                    del entry["comment"]
                self.write_catalog('String(localized: .Asks.retry)', retry=entry)
                with self.assertRaisesRegex(ValueError, "missing translator comment"):
                    self.check()

    def test_rejects_translator_comments_that_restate_the_key(self):
        for comment in ("Retry Attachment.", "retry_attachment", "Retry attachment on the ask page.", "Retry attachment on form answers.",
                        "Retry attachment on an attachment page. Places: title."):
            with self.subTest(comment=comment):
                self.write_catalog('String(localized: .Asks.retryAttachment(title: title))',
                                   retry_attachment=words.entry("Retry %(title)@", comment))
                with self.assertRaisesRegex(ValueError, "translator comment only repeats the key"):
                    self.check()

    def test_accepts_translator_comment_explaining_role_and_place(self):
        self.write_catalog('String(localized: .Asks.retryAttachment(title: title))', retry_attachment=words.entry(
            "Retry %(title)@", "VoiceOver label for the row that retries a failed download; title: a file name, such as Plan.pdf."))
        self.assertEqual(self.check(), "")


if __name__ == "__main__":
    unittest.main()
