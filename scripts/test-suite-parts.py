#!/usr/bin/env python3
"""The tests of the parts that the full suite is spread over: no suite may be left out, and no part may go missing."""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def load(name, filename=None):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / (filename or f"{name}.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


shards, results, test_bundles = load("test-shards"), load("swift_results"), load("test_bundles")
narrow_scheme = load("narrow-scheme")


def log(passed, skipped=0, line="", suites=2):
    lines = [f"✔ Test number{index}() passed after 0.1 seconds." for index in range(passed)]
    lines += [f"➜ Test left{index}() skipped" for index in range(skipped)]
    return "\n".join(lines + [line, f"✔ Test run with {passed + skipped} tests in {suites} suites passed after 1 seconds.", ""])


def parts(*texts, of=None):
    return "the build\n" + "".join(
        f"\n==> test part {index} of {of or len(texts)}\n{text}" for index, text in enumerate(texts, 1))


class Plan(unittest.TestCase):
    def test_a_suite_without_a_time_runs_in_the_last_part(self):
        seconds = {"Slow": 90, "Middle": 50, "Quick": 40, "Removed": 80, "Tiny": 0.1}
        fallback = shards.default_target()
        plan = shards.plan(seconds, {"Slow", "Middle", "Quick", "Tiny", "New"}, 2,
                           suite_targets={})
        self.assertEqual(plan[0], [f"-only-testing:{fallback}/Slow"])
        self.assertEqual(plan[-1], [f"-only-testing:{t}" for t in sorted(shards.test_targets())]
                         + [f"-skip-testing:{fallback}/Slow"])

    def test_every_suite_is_in_one_part(self):
        known, seconds = shards.known_suites(), json.loads(shards.SECONDS.read_text())
        *named, rest = shards.plan(seconds, known, 4)
        chosen = [f.removeprefix("-only-testing:") for part in named for f in part if f.startswith("-only-testing:")]
        skipped = [f.removeprefix("-skip-testing:") for f in rest if f.startswith("-skip-testing:")]
        only_targets = [f for f in rest if f.startswith("-only-testing:")]
        self.assertEqual(len(chosen), len(set(chosen)))
        self.assertEqual(sorted(chosen), sorted(skipped))
        self.assertEqual(only_targets, [f"-only-testing:{t}" for t in sorted(shards.test_targets())])

    def test_named_suites_are_all_run_and_nothing_else(self):
        st = {"A": "TargetA", "B": "TargetB", "C": "TargetA"}
        plan = shards.plan({"A": 9, "B": 5}, {"A", "B", "C"}, 4, ["A", "B", "C"], suite_targets=st)
        self.assertEqual(sorted(sum(plan, [])), ["-only-testing:TargetA/A", "-only-testing:TargetA/C", "-only-testing:TargetB/B"])
        with self.assertRaises(SystemExit):
            shards.plan({}, {"A"}, 2, ["A", "Misspelled"], suite_targets=st)

    def test_plan_names_each_suites_bundle(self):
        st = {"ChatSuite": "AlfonsoChatTests", "RoomSuite": "AlfonsoRoomTests"}
        plan = shards.plan({}, {"ChatSuite", "RoomSuite"}, 2, ["ChatSuite", "RoomSuite"], suite_targets=st)
        flat = sorted(sum(plan, []))
        self.assertEqual(flat, ["-only-testing:AlfonsoChatTests/ChatSuite", "-only-testing:AlfonsoRoomTests/RoomSuite"])


class BundleLookup(unittest.TestCase):
    def make_tree(self, split):
        scratch = ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        if not split:
            (root / "AlfonsoTests").mkdir(parents=True)
            (root / "AlfonsoTests/FooTests.swift").write_text("import Testing\nstruct FooTests { @Test func a() {} }\n")
            (root / "AlfonsoTests/Fixtures").mkdir()
            (root / "AlfonsoTests/Fixtures/Ignored.swift").write_text("struct NotASuite {}\n")
            (root / "project.yml").write_text(
                "targets:\n  AlfonsoTests:\n    type: bundle.unit-test\n    sources:\n      - path: AlfonsoTests\n"
                "schemes:\n  Alfonso:\n    test:\n      targets:\n        - AlfonsoTests\n")
        else:
            for folder, suite in (("ChatA", "FooTests"), ("Pages", "BarTests")):
                d = root / "AlfonsoTests" / folder
                d.mkdir(parents=True)
                (d / f"{suite}.swift").write_text(f"import Testing\nstruct {suite} {{ @Test func a() {{}} }}\n")
            (root / "project.yml").write_text(
                "targets:\n"
                "  AlfonsoChatATests:\n    type: bundle.unit-test\n    sources:\n      - path: AlfonsoTests/ChatA\n"
                "  AlfonsoPagesTests:\n    type: bundle.unit-test\n    sources:\n      - path: AlfonsoTests/Pages\n"
                "schemes:\n  Alfonso:\n    test:\n      targets:\n        - AlfonsoChatATests\n        - AlfonsoPagesTests\n")
        return root

    def test_before_split_bare_and_legacy_filters_resolve_to_single_target(self):
        root = self.make_tree(split=False)
        out = test_bundles.rewrite_run_args(
            ["-only-testing:AlfonsoTests/FooTests", "-only-testing:FooTests", "FooTests", "FooTests/testA()"], root=root)
        self.assertEqual(out, [
            "-only-testing:AlfonsoTests/FooTests",
            "-only-testing:AlfonsoTests/FooTests",
            "-only-testing:AlfonsoTests/FooTests",
            "-only-testing:AlfonsoTests/FooTests/testA()",
        ])
        kb = test_bundles.resolve_filter("-only-testing:AlfonsoTests/FooTests/testA()", root=root)
        self.assertEqual(kb, ["-only-testing:AlfonsoTests/FooTests/testA()"])

    def test_after_split_legacy_bare_and_software_keyboard_filters_find_bundle(self):
        root = self.make_tree(split=True)
        self.assertEqual(test_bundles.resolve_filter("-only-testing:AlfonsoTests/FooTests", root=root),
                         ["-only-testing:AlfonsoChatATests/FooTests"])
        self.assertEqual(test_bundles.resolve_filter("-only-testing:BarTests", root=root),
                         ["-only-testing:AlfonsoPagesTests/BarTests"])
        self.assertEqual(test_bundles.resolve_filter("-only-testing:AlfonsoTests/BarTests/testB()", root=root),
                         ["-only-testing:AlfonsoPagesTests/BarTests/testB()"])
        out = test_bundles.rewrite_run_args(["BarTests", "-only-testing:FooTests", "-parallel-testing-enabled", "NO"], root=root)
        self.assertEqual(out, [
            "-only-testing:AlfonsoPagesTests/BarTests",
            "-only-testing:AlfonsoChatATests/FooTests",
            "-parallel-testing-enabled", "NO",
        ])


class NarrowScheme(unittest.TestCase):
    """A run of named suites builds only their bundles."""

    def test_only_filters_for_whole_suites_narrow_the_scheme(self):
        self.assertEqual(narrow_scheme.bundles(["-only-testing:OneTests/A", "-only-testing:OneTests/B/c()", "-only-testing:TwoTests"]),
                         {"OneTests", "TwoTests"})
        self.assertIsNone(narrow_scheme.bundles(["-parallel-testing-enabled", "NO"]))
        self.assertIsNone(narrow_scheme.bundles(["-only-testing:OneTests", "-skip-testing:OneTests/A"]))

    def test_the_app_stays_and_every_other_bundle_goes(self):
        scheme = ROOT / "Alfonso.xcodeproj/xcshareddata/xcschemes/Alfonso.xcscheme"
        wanted = sorted(test_bundles.test_targets())[0]
        tree, kept = narrow_scheme.narrowed(scheme, {wanted})
        built = [e.get("BlueprintName") for e in tree.getroot().findall("BuildAction/BuildActionEntries/BuildActionEntry/BuildableReference")]
        self.assertEqual(kept, {wanted})
        self.assertIn("Alfonso", built)
        self.assertEqual([name for name in built if name.endswith("Tests")], [wanted])


class Results(unittest.TestCase):
    def test_the_parts_are_added_up(self):
        self.assertEqual(results.app_counts(parts(log(3, 1), log(2))), "6 tests in 4 suites (5 passed, 1 skipped)")

    def test_several_bundle_summaries_in_one_log_are_counted_together(self):
        combined = log(3, 1) + "\n" + log(2, 0, suites=1)
        self.assertEqual(results.counts(combined), "6 tests in 3 suites (5 passed, 1 skipped)")
        self.assertEqual(results.app_counts(parts(log(3, 1) + "\n" + log(2, 0), log(1, 0))), "7 tests in 6 suites (6 passed, 1 skipped)")
        with self.assertRaises(ValueError):
            results.counts(log(3) + "\n✘ Test run with 2 tests in 1 suite failed after 1 seconds.\n")

    def test_a_bundle_that_was_stopped_is_refused(self):
        with self.assertRaisesRegex(ValueError, "never printed its summary"):
            results.counts("◇ Test run started.\n" + log(3) + "\n◇ Test run started.\n◇ Test slow() started.\n")

    def test_a_result_line_cut_by_the_apps_diagnostics_is_read_whole(self):
        whole = "◇ Test run started.\n" + log(3)
        console = "2026-12-30 18:37:17.528167+0100 Alfonso[1:2] Unbalanced calls to begin/end appearance transitions\n"
        for line in ("Test run with", "passed after"):
            at = whole.index(line) + 6
            self.assertEqual(results.counts(whole[:at] + console + whole[at:]), results.counts(whole))
        failed = "✘ Test broken() recorded an issue\n"
        with self.assertRaisesRegex(ValueError, "failure"):
            results.counts(failed[:5] + console + failed[5:] + whole)

    def test_a_missing_or_failed_part_is_refused(self):
        for broken in (parts(log(3), of=2), parts(log(3), "it crashed"), parts(log(3), log(2, line="✘ Test broken() failed"))):
            with self.assertRaises(ValueError):
                results.app_counts(broken)


# Where a simulator keeps the app under test, by which the wrapper finds it.
APP = "Devices/SIMULATOR/data/Containers/Bundle/Application/1/Alfonso.app/Alfonso"


@unittest.skipUnless(sys.platform == "darwin", "it wraps Xcode, and reads times as macOS does")
class BuildWrapper(unittest.TestCase):
    """scripts/bin/xcodebuild with a stand-in for Xcode that prints what several bundles print."""

    def run_wrapper(self, output, *filters, bundles=None, stuck_on=None):
        with tempfile.TemporaryDirectory() as folder:
            xcode, app = Path(folder) / "xcode", Path(folder) / APP
            app.parent.mkdir(parents=True)
            app.write_text("while :; do sleep 1; done\n")
            wait = ""
            if stuck_on:
                output, rest = output.split(stuck_on)
                # The app's own log goes on while its test is stuck, and only the end of the app lets Xcode go on.
                wait = f"/bin/bash '{app}' & while kill -0 $! 2>/dev/null; do echo 'still waiting'; sleep 1; done\n"
                wait += f"cat <<'END'\n{rest}\nEND\n"
            xcode.write_text("#!/bin/bash\ncat <<'END'\n" + output + "\nEND\n" + wait)
            xcode.chmod(0o755)
            script = (HERE / "bin/xcodebuild").read_text()
            self.assertIn("/usr/bin/xcodebuild", script)
            wrapper = Path(folder) / "bin/wrapper"
            wrapper.parent.mkdir()
            wrapper.write_text(script.replace("/usr/bin/xcodebuild", str(xcode)))
            (Path(folder) / "lib").symlink_to(HERE / "lib")
            env = dict(os.environ, ALFONSO_BUILD_SLOT_ROOT=folder, ALFONSO_TEST_QUIET_SECONDS="2")
            env.pop("ALFONSO_TEST_BUNDLES", None)
            if bundles:
                env["ALFONSO_TEST_BUNDLES"] = str(bundles)
            return subprocess.run(["/bin/bash", str(wrapper), "test", *filters], cwd=folder if stuck_on else HERE.parent, env=env,
                                  text=True, capture_output=True, timeout=60)

    def test_a_run_ends_with_its_last_bundle(self):
        one, two = "-only-testing:AlfonsoHomeATests/AskSendProgressTests", "-only-testing:AlfonsoRoomsTests/OtherTests"
        both = "◇ Test run started.\n✔ Test run with 2 tests in 1 suite passed after 1 seconds."
        self.assertEqual(self.run_wrapper(both, one).returncode, 0)
        self.assertEqual(self.run_wrapper(both + "\n" + both, one, two).returncode, 0)
        for run in (self.run_wrapper(both, one, two), self.run_wrapper(both, bundles=2)):
            self.assertNotEqual(run.returncode, 0)
            self.assertIn("only 1 of 2 test bundles", run.stderr)

    def test_a_stuck_test_fails_and_the_next_ones_still_run(self):
        run = self.run_wrapper("◇ Test run started.\n◇ Test slow() started.\nSTUCK◇ Test next() started.\n✔ Test next() passed.\n"
                               "✔ Test run with 1 test in 1 suite passed after 1 seconds.",
                               "-destination", "platform=iOS Simulator,id=SIMULATOR", stuck_on="STUCK")
        self.assertIn("The last test to start: ◇ Test slow() started.", run.stderr)
        self.assertIn("✔ Test next() passed.", run.stdout)
        self.assertNotEqual(run.returncode, 0)


class ShellIntegration(unittest.TestCase):
    def test_modified_shell_scripts_parse_with_bash_n(self):
        import subprocess
        for name in ("run-suite.sh", "ci-suite.sh", "mutation-check.sh"):
            proc = subprocess.run(["bash", "-n", str(HERE / name)], capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_test_bundles_cli_rewrite_on_checkout(self):
        import subprocess
        proc = subprocess.run(
            [sys.executable, "-B", str(HERE / "test_bundles.py"), "rewrite-run-args", "--",
             "-only-testing:AskSendProgressTests"],
            capture_output=True, text=True, check=True)
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1)
        self.assertRegex(lines[0], r"^-only-testing:\w+/AskSendProgressTests$")


if __name__ == "__main__":
    unittest.main()
