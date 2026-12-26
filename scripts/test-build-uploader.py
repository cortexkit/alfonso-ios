"""Offline checks of scripts/release-vault/native/build-uploader.sh.

Nothing here builds, signs or installs the real uploader. The script's functions
run against scratch folders, a stand-in for codesign and a stand-in for the
build; the home folder is a scratch folder too.
"""

import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import asc_client

SCRIPT = Path(__file__).parent / 'release-vault' / 'native' / 'build-uploader.sh'
BUNDLE = 'io.cortexkit.alfonso.release-uploader'
TEAM = '5R5846NBPW'

CODESIGN = f'''#!{sys.executable}
import json, os, plistlib, sys
state = json.load(open(os.path.join(os.path.dirname(sys.argv[0]), 'signature.json')))
args = sys.argv[1:]
with open(os.path.join(os.path.dirname(sys.argv[0]), 'codesign.log'), 'a') as out:
    out.write(json.dumps(args) + '\\n')
if '--verify' in args:
    print('private detail', file=sys.stderr)
    sys.exit(state['verify'])
if '--entitlements' in args:
    sys.stdout.buffer.write(plistlib.dumps(state['entitlements']))
    sys.exit(state['read'])
print(state['details'], file=sys.stderr)
'''

ENTITLEMENTS = {
    'com.apple.application-identifier': f'{TEAM}.{BUNDLE}',
    'com.apple.developer.team-identifier': TEAM,
    'keychain-access-groups': [f'{TEAM}.{BUNDLE}'],
}


def details(identifier=BUNDLE, team=TEAM, flags='0x10000(runtime)'):
    return (f'Executable=/x\nIdentifier={identifier}\nFormat=app bundle with Mach-O thin (arm64)\n'
            f'CodeDirectory v=20500 size=57137 flags={flags} hashes=1774+7 location=embedded\n'
            f'TeamIdentifier={team}')


class BuildUploader(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / 'home'
        self.home.mkdir()
        self.target = self.home / asc_client.UPLOADER
        self.codesign = self.root / 'codesign'
        self.codesign.write_text(CODESIGN)
        self.codesign.chmod(0o755)
        self.signature()

    def signature(self, **changes):
        state = dict(dict(verify=0, read=0, details=details(), entitlements=ENTITLEMENTS), **changes)
        (self.root / 'signature.json').write_text(json.dumps(state))

    def app(self, path, version):
        program = path / 'Contents' / 'MacOS' / 'AlfonsoUploader'
        program.parent.mkdir(parents=True)
        program.write_text(f'#!/bin/sh\ntouch "{self.root}/ran"\n# {version}\n')
        program.chmod(0o755)
        return path

    def version(self, path):
        return (path / 'Contents' / 'MacOS' / 'AlfonsoUploader').read_text().split('# ')[1].strip()

    def run_script(self, command, *args):
        """Runs `command` after loading the script, with the stand-ins in place."""
        script = ('source "$1"; CODESIGN="$2"; TEST_HOME="$3"; shift 3; home_folder() { printf "%s\\n" "$TEST_HOME"; }; '
                  'build_app() { echo built; }; ' + command)
        result = subprocess.run(['/bin/bash', '-c', script, 'test', str(SCRIPT), str(self.codesign), str(self.home), *args],
                                env={'PATH': '/usr/bin:/bin', 'TMPDIR': str(self.root)},
                                capture_output=True, text=True)
        self.output = result.stdout + result.stderr
        self.assertNotIn('private detail', self.output)
        self.assertFalse((self.root / 'ran').exists())
        return result.returncode

    def snapshot(self):
        return sorted((str(path), path.lstat().st_ino, path.lstat().st_mtime_ns) for path in self.home.rglob('*'))

    def test_requirement_is_the_one_the_client_verifies(self):
        self.assertEqual(self.run_script('printf %s "$REQUIREMENT"'), 0)
        self.assertEqual(self.output, asc_client.REQUIREMENT)

    def test_home_comes_from_the_user_database(self):
        import pwd
        result = subprocess.run(['/bin/bash', '-c', 'source "$1"; home_folder', 'test', str(SCRIPT)],
                                env={'PATH': '/usr/bin:/bin', 'HOME': '/private/tmp/elsewhere'},
                                capture_output=True, text=True, check=True)
        self.assertEqual(result.stdout.strip(), pwd.getpwuid(os.geteuid()).pw_dir)

    def test_check_accepts_the_expected_app_and_changes_nothing(self):
        self.app(self.target, 'one')
        before = self.snapshot()
        self.assertEqual(self.run_script('main --check'), 0, self.output)
        self.assertEqual(self.snapshot(), before)
        self.assertNotIn('built', self.output)
        calls = [json.loads(line) for line in (self.root / 'codesign.log').read_text().splitlines()]
        self.assertEqual(calls[0], ['--verify', '--strict', '-R', '=' + asc_client.REQUIREMENT, str(self.target)])

    def test_check_without_an_app_creates_nothing(self):
        self.assertNotEqual(self.run_script('main --check'), 0)
        self.assertEqual(self.snapshot(), [])

    def test_check_refuses_every_wrong_property(self):
        self.app(self.target, 'one')

        def entitled(**changes):
            changed = dict(ENTITLEMENTS, **{key.replace('__', '.').replace('_', '-'): value
                                            for key, value in changes.items()})
            return {key: value for key, value in changed.items() if value is not None}
        cases = {
            'signature': dict(verify=1), 'other signer': dict(verify=3),
            'identifier': dict(details=details(identifier=BUNDLE + '.other')),
            'team': dict(details=details(team='AAAAAAAAAA')), 'no team': dict(details=details(team='not set')),
            'no hardened runtime': dict(details=details(flags='0x0(none)')),
            'another flag': dict(details=details(flags='0x200(kill)')),
            'unreadable entitlements': dict(read=1),
            'no entitlements': dict(entitlements={}),
            'no group': dict(entitlements=entitled(keychain_access_groups=None)),
            'another group': dict(entitlements=entitled(keychain_access_groups=[f'{TEAM}.other'])),
            'one group too many': dict(entitlements=entitled(keychain_access_groups=[f'{TEAM}.{BUNDLE}', f'{TEAM}.*'])),
            'no application identifier': dict(entitlements=entitled(com__apple__application_identifier=None)),
            'no team identifier': dict(entitlements=entitled(com__apple__developer__team_identifier=None)),
            'debuggable': dict(entitlements=entitled(com__apple__security__get_task_allow=True)),
            'debuggable set to false': dict(entitlements=entitled(com__apple__security__get_task_allow=False)),
        }
        for name, change in cases.items():
            with self.subTest(name):
                self.signature(**change)
                self.assertNotEqual(self.run_script('main --check'), 0)
        self.signature(details=details(flags='0x10200(kill,runtime)'))
        self.assertEqual(self.run_script('main --check'), 0, self.output)

    def test_check_refuses_a_linked_app(self):
        elsewhere = self.app(self.root / 'elsewhere.app', 'one')
        self.target.parent.mkdir(parents=True)
        self.target.symlink_to(elsewhere)
        self.assertNotEqual(self.run_script('main --check'), 0)

    def test_other_arguments_are_refused_before_building(self):
        for args in (['--force'], ['token'], ['propose'], ['--check', '--check'], ['']):
            with self.subTest(args=args):
                self.assertNotEqual(self.run_script('main "$@"', *args), 0)
                self.assertNotIn('built', self.output)
        self.assertEqual(self.snapshot(), [])

    def test_install_creates_then_replaces_the_app(self):
        for version in ('one', 'two'):
            built = self.app(self.root / version, version)
            self.assertEqual(self.run_script('install_app "$1" "$2"', str(built), str(self.target)), 0, self.output)
            self.assertEqual(self.version(self.target), version)
            self.assertEqual(os.listdir(self.target.parent), ['AlfonsoUploader.app'])
        self.assertEqual(stat.S_IMODE(self.target.parent.stat().st_mode), 0o700)

    def test_a_copy_that_fails_its_check_leaves_the_installed_app(self):
        self.app(self.target, 'one')
        self.signature(verify=1)
        built = self.app(self.root / 'two', 'two')
        self.assertNotEqual(self.run_script('install_app "$1" "$2"', str(built), str(self.target)), 0)
        self.assertEqual(self.version(self.target), 'one')
        self.assertEqual(os.listdir(self.target.parent), ['AlfonsoUploader.app'])

    def test_install_never_follows_a_link(self):
        elsewhere = self.root / 'elsewhere'
        elsewhere.mkdir()
        self.target.parent.parent.mkdir(parents=True)
        self.target.parent.symlink_to(elsewhere)
        built = self.app(self.root / 'one', 'one')
        self.assertNotEqual(self.run_script('install_app "$1" "$2"', str(built), str(self.target)), 0)
        self.assertEqual(os.listdir(elsewhere), [])


if __name__ == '__main__':
    unittest.main()
