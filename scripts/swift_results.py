"""Reconcile Swift Testing's total with the tests that passed or were skipped."""

from collections import Counter
import json
import re
import subprocess
import sys
from pathlib import Path


# Swift Testing can prefix a result with several zero-width spaces. Count each
# parameterized function once, not its individual cases or the run summary.
PASSED = re.compile(r"^\u200b*✔ Test (?!run with )(.+?)(?: with \d+ test cases?)? passed after ", re.M)
SKIPPED = re.compile(r"^\u200b*[➜↷] Test (.+?) skipped\b", re.M)
PART = re.compile(r"^==> test part (\d+) of (\d+)\n", re.M)
COUNTS = re.compile(r"(\d+) tests? in (\d+) suites? \((\d+) passed, (\d+) skipped\)")
SUMMARY = re.compile(r"^\u200b*✔ Test run with ((\d+) tests? in \d+ suites?) passed\b", re.M)


def counts(text):
    summaries = SUMMARY.findall(text)
    if len(summaries) != 1:
        raise ValueError(f"expected one passing Swift Testing summary, found {len(summaries)}")
    label, total = summaries[0]
    passed = len(PASSED.findall(text))
    skipped = len(SKIPPED.findall(text))
    if re.search(r"^\u200b*✘ Test ", text, re.M):
        raise ValueError("a test reported a failure before the passing summary")
    if not passed or passed + skipped != int(total):
        raise ValueError(f"cannot verify {label}: found {passed} passes and {skipped} skips")
    return f"{label} ({passed} passed, {skipped} skipped)"


def reconcile(text, tree):
    """Separate interleaved writes, but only when Xcode confirms every result."""
    plans = tree['testNodes']
    if len(plans) != 1 or plans[0]['nodeType'] != 'Test Plan' or plans[0]['result'] != 'Passed':
        raise ValueError('Xcode did not report one passing plan')
    pending = plans.copy()
    seen = set()
    expected = Counter()
    while pending:
        node = pending.pop()
        pending.extend(node.get('children', []))
        result = node.get('result')
        if node['nodeType'] == 'Failure Message' or result not in (None, 'Passed', 'Skipped'):
            raise ValueError('Xcode recorded a failure or an unexpected result')
        if node['nodeType'] == 'Test Case':
            identifier = node['nodeIdentifier']
            if not identifier or identifier in seen or not result:
                raise ValueError('missing or repeated Xcode test result')
            seen.add(identifier)
            expected[result, node['name']] += 1

    # Simulator diagnostics can start in the middle of a pass line or lose
    # their newline just before one. Keep the diagnostic, and never invent the
    # missing part of a name, outcome or duration: the two halves of a pass
    # line must follow each other with only whole diagnostics in between.
    diagnostic = r'\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+[+-]\d{4} Alfonso\[\d+:\d+\] [^\n]*?'
    separated = re.sub(rf'(?m)^({diagnostic})(?=\u200b*✔ Test )', r'\1\n', text)
    separated = re.sub(rf'(?m)^(\u200b*✔ (?:(?! passed after )[^\n])*?)({diagnostic}(?:\n{diagnostic})*)\n(?!\d{{4}}-)([^\n]*)$',
                       lambda cut: f'{cut[2]}\n{cut[1]}{cut[3]}' if PASSED.match(cut[1] + cut[3]) else cut[0], separated)
    counts(separated)
    # Swift Testing prints a test's display name in quotes, Xcode without them.
    def name(printed):
        return printed[1:-1] if len(printed) > 1 and printed[0] == printed[-1] == '"' else printed

    actual = Counter(('Passed', name(printed)) for printed in PASSED.findall(separated))
    actual.update(('Skipped', name(printed)) for printed in SKIPPED.findall(separated))
    if actual != expected:
        raise ValueError('console results disagree with the Xcode test cases')
    return separated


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
    separated = reconcile(text, tree)
    # Keep the original bytes next to the log that prepush and the keyboard
    # filter check read. Never replace an earlier run's evidence.
    with Path(str(log) + '.interleaved').open('xb') as original:
        original.write(log.read_bytes())
    log.write_text(separated)
    print(f'Checked interrupted console lines against {bundle}; original log: {log}.interleaved', file=sys.stderr)
    return counts(separated)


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
