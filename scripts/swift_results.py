"""Reconcile Swift Testing's total with the tests that passed or were skipped."""

import json
import re
import subprocess
import sys
from pathlib import Path


# Swift Testing can prefix a result with several zero-width spaces. Count each
# parameterized function once, not its individual cases or the run summary.
# With "━" a test or a run passed that has a known issue, declared in the test with `withKnownIssue`.
PASSED = re.compile(r"^\u200b*[✔━] Test (?!run with )(.+?)(?: with \d+ test cases?)? passed after ", re.M)
SKIPPED = re.compile(r"^\u200b*[➜↷] Test (.+?) skipped\b", re.M)
PART = re.compile(r"^==> test part (\d+) of (\d+)\n", re.M)
COUNTS = re.compile(r"(\d+) tests? in (\d+) suites? \((\d+) passed, (\d+) skipped\)")
SUMMARY = re.compile(r"[✔━] Test run with (\d+) tests? in (\d+) suites? passed\b")
# The app's diagnostics can be written into the middle of a result line. Then the results stand after this line once more, from
# Xcode's own record.
FROM_XCODE = "\n==> the same results as Xcode recorded them\n"


# A line that the app's diagnostics print, when it stands in the middle of another one.
INSIDE = re.compile(r"(?<=[^\n])\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{6}[+-]\d{4} [^\n]*\n")


def joined(text):
    """The log with the lines put together again that the app's diagnostics have cut in two."""
    return INSIDE.sub("", text)


def readable(text):
    """The part of a log whose result lines are whole."""
    return text.rpartition(FROM_XCODE)[2]


def total(text):
    """How many tests ran, and in how many suites: one summary stands in a log for every test bundle that ran."""
    text = joined(text)
    summaries = SUMMARY.findall(readable(text))
    if not summaries:
        raise ValueError("found no passing Swift Testing summary")
    # A run that was stopped early still has the summaries of the bundles before.
    if FROM_XCODE not in text and text.count("◇ Test run started.") > len(summaries):
        raise ValueError("a test bundle started and never printed its summary")
    tests, suites = (sum(int(number) for number in column) for column in zip(*summaries))
    return tests, f"{tests} test{'' if tests == 1 else 's'} in {suites} suite{'' if suites == 1 else 's'}"


def counts(text):
    text = joined(text)
    if "✘ Test " in text:
        raise ValueError("a test reported a failure before the passing summary")
    tests, label = total(text)
    text = readable(text)
    passed = len(PASSED.findall(text))
    skipped = len(SKIPPED.findall(text))
    if not passed or passed + skipped != tests:
        raise ValueError(f"cannot verify {label}: found {passed} passes and {skipped} skips")
    return f"{label} ({passed} passed, {skipped} skipped)"


def from_xcode(text, tree):
    """The result lines of a run by Xcode's record, if every test in it passed or was skipped and none is missing."""
    plans = tree['testNodes']
    # Xcode's words for a pass with an issue that the test declares with `withKnownIssue`.
    passed = ('Passed', 'Expected Failure')
    if len(plans) != 1 or plans[0]['nodeType'] != 'Test Plan' or plans[0]['result'] not in passed:
        raise ValueError('Xcode did not report one passing plan')
    if "✘ Test " in text:
        raise ValueError('the log itself has a failure')
    tests, label = total(text)
    pending = plans.copy()
    lines = {}
    while pending:
        node = pending.pop()
        result = node.get('result')
        # Under a skipped test stands only why it was skipped, and under one with a known issue only that issue. Xcode calls both a
        # failure message.
        if node['nodeType'] != 'Test Case' or result not in ('Skipped', 'Expected Failure'):
            pending.extend(node.get('children', []))
        if node['nodeType'] == 'Failure Message' or result not in (None, *passed, 'Skipped'):
            raise ValueError(f"Xcode recorded a failure or an unexpected result: {node['nodeType']} "
                             f"{node.get('name', '')!r}, {result}")
        if node['nodeType'] == 'Test Case':
            identifier = node['nodeIdentifier']
            if not identifier or identifier in lines or not result:
                raise ValueError('missing or repeated Xcode test result')
            lines[identifier] = (f"✔ Test {node['name']} passed after unknown seconds." if result in passed
                                 else f"➜ Test {node['name']} skipped.")
    if len(lines) != tests:
        raise ValueError(f'Xcode recorded {len(lines)} tests, and the log says {label}')
    return FROM_XCODE + "\n".join([*lines.values(), f"✔ Test run with {label} passed.", ""])


def check_phase(log, bundle):
    text = log.read_text(errors='replace')
    try:
        return counts(text)
    except ValueError:
        if not bundle or not (bundle / 'Info.plist').is_file():
            raise
    tree = json.loads(subprocess.check_output([
        'xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(bundle), '--compact'
    ]))
    text += from_xcode(text, tree)
    result = counts(text)
    log.write_text(text)
    print(f'The console lines of this run were written into each other. Its results are from {bundle}.', file=sys.stderr)
    return result


def app_counts(text):
    """The app's tests ran in one piece, or in parts on several simulators."""
    pieces = PART.split(text)
    if len(pieces) == 1:
        return counts(text)
    # split() returns the text before the first part, then each part's number, how many there are, and its text.
    numbers, totals, parts = pieces[1::3], pieces[2::3], pieces[3::3]
    if set(totals) != {str(len(parts))} or numbers != [str(index + 1) for index in range(len(parts))]:
        raise ValueError(f"some of the tests' parts are missing: found {', '.join(numbers)} of {totals[0]}")
    found = [[int(number) for number in COUNTS.fullmatch(counts(part)).groups()] for part in parts]
    tests, suites, passed, skipped = (sum(column) for column in zip(*found))
    return f"{tests} tests in {suites} suites ({passed} passed, {skipped} skipped)"


def report(text, full):
    if not full:
        return counts(text)
    # A test can skip with the hardware keyboard connected and pass in the
    # second phase. Do not combine the two totals or deduplicate by name.
    app, separator, keyboard = text.partition("\n==> software keyboard phase\n")
    if not separator:
        raise ValueError("missing software keyboard phase")
    return f"{app_counts(app)}; software keyboard: {counts(keyboard)}"


if __name__ == "__main__":
    try:
        log = Path(sys.argv[1])
        if sys.argv[2:] == ['--full']:
            print(report(log.read_text(errors='replace'), True))
        elif len(sys.argv) == 4 and sys.argv[2] == '--bundle':
            print(check_phase(log, Path(sys.argv[3])))
        else:
            print(app_counts(log.read_text(errors='replace')))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}\n       full log: {sys.argv[1]}")
