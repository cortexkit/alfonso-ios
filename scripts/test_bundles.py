#!/usr/bin/env python3
"""Find which unit-test target (bundle) a test suite belongs to.

Works both before the test split (one target `AlfonsoTests` with sources under
`AlfonsoTests/`) and after it (one unit-test target per area folder
`AlfonsoTests/<Area>/`). Targets and their source paths are read from
`project.yml`; suites are matched by type declaration in those source files.

CLI:
    test_bundles.py rewrite-run-args [args...]
        Prints xcodebuild / run-suite.sh arguments with -only-testing and
        -skip-testing filters and bare suite names resolved to their bundles.
    test_bundles.py resolve-stdin
        Reads filter lines on stdin and prints each resolved filter (one per line).
    test_bundles.py target-for-suite <SuiteName>
        Prints the unit-test target containing SuiteName (default target if unknown).
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

SUITE = re.compile(r"^(?:@\w+(?:\([^)]*\))? *)*(?:private |fileprivate |final |public |internal )*(?:struct|class|enum|actor) (\w+)", re.M)
VALUE_FLAGS = {
    '-resultBundlePath', '-destination', '-derivedDataPath', '-configuration', '-scheme',
    '-project', '-workspace', '-sdk', '-jobs', '-parallel-testing-enabled', '-only-testing',
    '-skip-testing', '-test-iterations', '-maximum-concurrent-test-simulator-destinations',
}
SUITE_WORD = re.compile(r'^[A-Za-z_]\w*$')


def test_targets(root=ROOT):
    """Map unit-test target name -> list of source folder paths (repo-relative)."""
    root = Path(root)
    yml_path = root / 'project.yml'
    if not yml_path.is_file():
        return {'AlfonsoTests': ['AlfonsoTests']}
    text = yml_path.read_text(encoding='utf-8')
    m_t = re.search(r'(?m)^targets:\n', text)
    m_s = re.search(r'(?m)^schemes:\n', text)
    if not m_t or not m_s:
        return {'AlfonsoTests': ['AlfonsoTests']}
    block = text[m_t.end():m_s.start()]
    blocks = re.split(r'(?m)^(?=  [A-Za-z_]\w*:\n)', block)
    out = {}
    for b in blocks:
        name_m = re.match(r'\s*([A-Za-z_]\w*):\n', b)
        area = re.search(r'(?m)^    templates: \[AreaTests\]\n    templateAttributes: \{area: (\w+),', b)
        if name_m and area:
            out[name_m.group(1)] = [f'AlfonsoTests/{area.group(1)}']
            continue
        if not name_m or 'type: bundle.unit-test' not in b:
            continue
        name = name_m.group(1)
        src_m = re.search(r'(?m)^    sources:\n(.*?)(?=^    [a-zA-Z]|\Z)', b, re.S)
        paths = []
        if src_m:
            for pm in re.finditer(r'(?m)^\s+- path: ([^\s#]+)\s*$', src_m.group(1)):
                paths.append(pm.group(1).strip('"\''))
        if not paths and name == 'AlfonsoTests':
            paths = ['AlfonsoTests']
        if paths:
            out[name] = paths
    return out or {'AlfonsoTests': ['AlfonsoTests']}


def default_target(targets):
    if 'AlfonsoTests' in targets:
        return 'AlfonsoTests'
    return sorted(targets)[0] if targets else 'AlfonsoTests'


def suite_index(root=ROOT, targets=None):
    """Map suite type name -> sorted list of unit-test targets declaring it."""
    root = Path(root)
    if targets is None:
        targets = test_targets(root)
    found = {}
    for target, dirs in sorted(targets.items()):
        names = set()
        for d in dirs:
            folder = root / d
            if not folder.is_dir():
                continue
            for p in sorted(folder.rglob('*.swift')):
                rel_parts = p.relative_to(root).parts
                if 'Fixtures' in rel_parts:
                    continue
                try:
                    text = p.read_text(encoding='utf-8')
                except (OSError, UnicodeDecodeError):
                    continue
                names.update(SUITE.findall(text))
        for n in names:
            found.setdefault(n, set()).add(target)
    return {k: sorted(v) for k, v in found.items()}


def _lookup_target_for_suite(suite_name, targets, index):
    hits = index.get(suite_name)
    if hits:
        return hits[0]
    if len(targets) == 1:
        return default_target(targets)
    sys.exit(f'error: no test suite is named {suite_name}')


def resolve_filter(arg, root=ROOT, targets=None, index=None):
    """Resolve one -only-testing: or -skip-testing: argument to target-prefixed filter(s)."""
    kind = None
    if arg.startswith('-only-testing:'):
        kind = '-only-testing:'
    elif arg.startswith('-skip-testing:'):
        kind = '-skip-testing:'
    else:
        return [arg]
    v = arg[len(kind):]
    if targets is None:
        targets = test_targets(root)
    if index is None:
        index = suite_index(root, targets)

    # Whole-target filter.
    if '/' not in v and (v in targets or v == 'AlfonsoTests'):
        if v == 'AlfonsoTests':
            if len(targets) == 1 and 'AlfonsoTests' in targets:
                return [arg]
            # Old single-target all-tests filter after the split: run every unit-test bundle.
            return [f'{kind}{t}' for t in sorted(targets)]
        return [arg]

    if '/' in v:
        head, tail = v.split('/', 1)
        candidate = head if head in targets else None
        if head in targets or head == 'AlfonsoTests':
            rest = tail
        else:
            rest = v
        suite_name = rest.split('/', 1)[0]
        suffix = rest[len(suite_name):]
        target = None
        if candidate is not None:
            hits = index.get(suite_name)
            if hits and candidate in hits:
                target = candidate
            elif hits:
                target = hits[0]
        if target is None:
            target = _lookup_target_for_suite(suite_name, targets, index)
        return [f'{kind}{target}/{suite_name}{suffix}']

    # Bare suite name after the colon.
    return [f'{kind}{_lookup_target_for_suite(v, targets, index)}/{v}']


def rewrite_run_args(args, root=ROOT):
    args = list(args)
    targets = test_targets(root)
    index = suite_index(root, targets)
    out = []
    prev = None
    for arg in args:
        if arg.startswith('-only-testing:') or arg.startswith('-skip-testing:'):
            out.extend(resolve_filter(arg, root, targets, index))
        elif (arg and not arg.startswith('-') and prev not in VALUE_FLAGS
              and (SUITE_WORD.match(arg) or re.match(r'^[A-Za-z_]\w*/[A-Za-z_]\w*(?:\([^)]*\))?$', arg)
                   or re.match(r'^[A-Za-z_]\w*\([^)]*\)$', arg))):
            suite_part = arg.split('/', 1)[0]
            suite_name = suite_part.split('(', 1)[0]
            if suite_name in index:
                target = _lookup_target_for_suite(suite_name, targets, index)
                out.append(f'-only-testing:{target}/{arg}')
            else:
                out.append(arg)
        else:
            out.append(arg)
        prev = arg
    return out


def main(argv):
    if argv[:1] == ['rewrite-run-args']:
        rest = argv[1:]
        if rest[:1] == ['--']:
            rest = rest[1:]
        for a in rewrite_run_args(rest):
            print(a)
        return 0
    if argv[:1] == ['resolve-stdin']:
        targets = test_targets()
        index = suite_index(targets=targets)
        for line in sys.stdin:
            s = line.strip()
            if not s or s.startswith('#'):
                continue
            for r in resolve_filter(s, targets=targets, index=index):
                print(r)
        return 0
    if argv[:1] == ['target-for-suite'] and len(argv) == 2:
        targets = test_targets()
        index = suite_index(targets=targets)
        print(_lookup_target_for_suite(argv[1], targets, index))
        return 0
    sys.stderr.write(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
