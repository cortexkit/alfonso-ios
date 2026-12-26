#!/usr/bin/env python3
"""The tests of the parts that the full suite is spread over: no suite may be left out, and no part may go missing."""

import importlib.util
import json
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


shards, results = load("test-shards"), load("swift_results")


def log(passed, skipped=0, line=""):
    lines = [f"✔ Test number{index}() passed after 0.1 seconds." for index in range(passed)]
    lines += [f"➜ Test left{index}() skipped" for index in range(skipped)]
    return "\n".join(lines + [line, f"✔ Test run with {passed + skipped} tests in 2 suites passed after 1 seconds.", ""])


def parts(*texts, of=None):
    return "the build\n" + "".join(
        f"\n==> test part {index} of {of or len(texts)}\n{text}" for index, text in enumerate(texts, 1))


class Plan(unittest.TestCase):
    def test_a_suite_without_a_time_runs_in_the_last_part(self):
        seconds = {"Slow": 90, "Middle": 50, "Quick": 40, "Removed": 80, "Tiny": 0.1}
        plan = shards.plan(seconds, {"Slow", "Middle", "Quick", "Tiny", "New"}, 2)
        self.assertEqual(plan, [["-only-testing:AlfonsoTests/Slow"],
                                ["-only-testing:AlfonsoTests", "-skip-testing:AlfonsoTests/Slow"]])

    def test_every_suite_is_in_one_part(self):
        known, seconds = shards.known_suites(), json.loads(shards.SECONDS.read_text())
        *named, rest = shards.plan(seconds, known, 4)
        chosen = [filter.removeprefix("-only-testing:") for part in named for filter in part]
        self.assertEqual(len(chosen), len(set(chosen)))
        self.assertEqual(sorted(chosen), sorted(filter.removeprefix("-skip-testing:") for filter in rest[1:]))
        self.assertEqual(rest[0], "-only-testing:AlfonsoTests")

    def test_named_suites_are_all_run_and_nothing_else(self):
        plan = shards.plan({"A": 9, "B": 5}, {"A", "B", "C"}, 4, ["A", "B", "C"])
        self.assertEqual(sorted(sum(plan, [])), [f"-only-testing:AlfonsoTests/{name}" for name in "ABC"])
        with self.assertRaises(SystemExit):
            shards.plan({}, {"A"}, 2, ["A", "Misspelled"])


class Results(unittest.TestCase):
    def test_the_parts_are_added_up(self):
        self.assertEqual(results.app_counts(parts(log(3, 1), log(2))), "6 tests in 4 suites (5 passed, 1 skipped)")

    def test_a_missing_or_failed_part_is_refused(self):
        for broken in (parts(log(3), of=2), parts(log(3), "it crashed"), parts(log(3), log(2, line="✘ Test broken() failed"))):
            with self.assertRaises(ValueError):
                results.app_counts(broken)


if __name__ == "__main__":
    unittest.main()
