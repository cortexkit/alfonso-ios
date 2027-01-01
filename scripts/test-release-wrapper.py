#!/usr/bin/env python3
"""Offline checks of scripts/testflight-release.sh.

ReleaseWrapper runs the release script for real, from a throwaway app checkout
and SDK checkout whose origins are local bare repositories. Nothing here reaches
Apple, a vault, a keychain or the network: Xcode, codesign, xcodegen and the App
Store Connect stages are stand-ins that record what they were asked to do, git
may only use file:// remotes, and HOME and scratch space belong to the fixture.
The script is copied without rewriting it.

The other classes run only the first part of the script, or one command of it.
Never run the whole script here without ALFONSO_OFFLINE_FIXTURE: without it the
release script uses the real tools.

scripts/prepush.sh --fast runs the classes that take a few seconds. Run this
file without arguments for all of them.
"""

import fcntl
import hashlib
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELEASE = Path(__file__).with_name('testflight-release.sh')
PRIVATE_CHECK = 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) ALFONSO_PRIVATE_APPLE_CHECK'
APP_ID = '42'
BUILD = '7'
VERSION = '1.2'
EMAIL = 'person@example.invalid'


def git_path() -> str:
    path = shutil.which('git')
    if path is None:
        raise RuntimeError('The offline release checks need git')
    return path


REAL_GIT = git_path()

# Logs one JSON line per call to $FAKE_LOG, as the named tool.
LOG = '''
import json, os, sys
def log(tool, **extra):
    with open(os.environ['FAKE_LOG'], 'a') as out:
        out.write(json.dumps(dict(tool=tool, args=sys.argv[1:], cwd=os.getcwd(), **extra)) + '\\n')
'''

RECORDER = LOG + '''
log(os.path.basename(sys.argv[0]))
'''

ENTITLEMENTS = {
    'Alfonso.app': {
        'application-identifier': '5R5846NBPW.io.cortexkit.alfonso',
        'keychain-access-groups': ['5R5846NBPW.io.cortexkit.alfonso', '5R5846NBPW.io.cortexkit.alfonso.shared',
                                   '5R5846NBPW.io.cortexkit.alfonso.consent'],
        'aps-environment': 'production',
        'com.apple.developer.usernotifications.time-sensitive': True,
        'com.apple.developer.usernotifications.communication': True,
        'com.apple.security.application-groups': ['group.io.cortexkit.alfonso'],
        'com.apple.developer.devicecheck.appattest-environment': 'production',
        'com.apple.developer.associated-domains': ['webcredentials:account.cortexkit.io', 'webcredentials:recovery.cortexkit.io', 'webcredentials:cortexkit.io', 'applinks:cortexkit.io'],
        'com.apple.developer.applesignin': ['Default'],
    },
    'AlfonsoNotificationService.appex': {
        'application-identifier': '5R5846NBPW.io.cortexkit.alfonso.notifications',
        'keychain-access-groups': ['5R5846NBPW.io.cortexkit.alfonso.shared'],
        'com.apple.developer.usernotifications.communication': True,
        'com.apple.security.application-groups': ['group.io.cortexkit.alfonso'],
    },
    'AlfonsoShare.appex': {
        'application-identifier': '5R5846NBPW.io.cortexkit.alfonso.share',
        'keychain-access-groups': ['5R5846NBPW.io.cortexkit.alfonso'],
        'com.apple.security.application-groups': ['group.io.cortexkit.alfonso'],
    },
}

# Prints the entitlements of the bundle it is asked about. FAKE_CODESIGN_FAIL
# makes it print them and still exit with a failure.
CODESIGN = LOG + f'''
import plistlib
log('codesign')
entitlements = {ENTITLEMENTS!r}
bundle = os.path.basename(sys.argv[-1])
key = 'com.apple.developer.applesignin'
if os.environ.get('FAKE_APPLE_SIGNIN') == bundle:
    if bundle == 'Alfonso.app':
        del entitlements[bundle][key]
    else:
        entitlements[bundle][key] = ['Default']
if os.environ.get('FAKE_ONLY_DOMAIN') and bundle == 'Alfonso.app':
    entitlements[bundle]['com.apple.developer.associated-domains'] = [os.environ['FAKE_ONLY_DOMAIN']]
sys.stdout.buffer.write(b'Executable=x\\n' + plistlib.dumps(entitlements[bundle]))
sys.exit(1 if os.environ.get('FAKE_CODESIGN_FAIL') else 0)
'''

# Archives a bare app bundle and exports it as an IPA holding the app and both
# extensions. FAKE_NO_MARKETING leaves the marketing version out of the archive;
# FAKE_MOVE commits to the given checkouts while archiving, as other work
# landing in those checkouts during a release would.
XCODEBUILD = LOG + '''
import plistlib, subprocess, zipfile
from pathlib import Path
try:
    os.fstat(9)
    log('xcodebuild', has_lock=True)
except OSError:
    log('xcodebuild', has_lock=False)
args = sys.argv[1:]
value = lambda flag: args[args.index(flag) + 1]
if 'archive' in args:
    for checkout in filter(None, os.environ.get('FAKE_MOVE', '').split(':')):
        subprocess.run(['git', '-C', checkout, 'commit', '-q', '--allow-empty', '-m', 'moved'], check=True)
    info = {'CFBundleIdentifier': 'io.cortexkit.alfonso', 'UIBackgroundModes': ['remote-notification'],
            'NSUserActivityTypes': ['INSendMessageIntent'],
            'CFBundleVersion': next(a.split('=', 1)[1] for a in args if a.startswith('CURRENT_PROJECT_VERSION='))}
    if not os.environ.get('FAKE_NO_MARKETING'):
        info['CFBundleShortVersionString'] = os.environ['FAKE_VERSION']
    app = Path(value('-archivePath'), 'Products/Applications/Alfonso.app')
    app.mkdir(parents=True)
    (app / 'Info.plist').write_bytes(plistlib.dumps(info))
    print('** ARCHIVE SUCCEEDED **')
elif '-exportArchive' in args:
    # Xcode would otherwise change a build number that is taken.
    if plistlib.loads(Path(value('-exportOptionsPlist')).read_bytes()).get('manageAppVersionAndBuildNumber') is not False:
        sys.exit('the export may not change the build number')
    app = Path(value('-archivePath'), 'Products/Applications/Alfonso.app')
    out = Path(value('-exportPath'))
    out.mkdir(parents=True)
    intents = {'NSExtension': {'NSExtensionAttributes': {'IntentsSupported': ['INSendMessageIntent']}}}
    with zipfile.ZipFile(out / 'Alfonso.ipa', 'w') as ipa:
        ipa.writestr('Payload/Alfonso.app/Info.plist', (app / 'Info.plist').read_bytes())
        ipa.writestr('Payload/Alfonso.app/PlugIns/AlfonsoNotificationService.appex/Info.plist',
                     plistlib.dumps(intents))
        ipa.writestr('Payload/Alfonso.app/PlugIns/AlfonsoShare.appex/Info.plist', plistlib.dumps({}))
    print('** EXPORT SUCCEEDED **')
else:
    sys.exit(64)
'''

# Real git, except that FAKE_GIT_STATUS_FAIL makes `git status` fail silently.
GIT = f'''#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = status ] && [ -n "$FAKE_GIT_STATUS_FAIL" ]; then exit 128; fi
done
exec {REAL_GIT} "$@"
'''

# The App Store Connect stages. submit keeps a receipt the way the real uploader
# does, refuses to resume with other bytes or commits, and stops after reserving
# when FAKE_SUBMIT is "interrupt". FAKE_ASC_FAIL names a stage that fails.
ASC_RELEASE = f'#!{sys.executable}\n' + LOG + '''
import hashlib
from pathlib import Path
log('asc')
stage = sys.argv[1]
if os.environ.get('FAKE_ASC_FAIL') == stage:
    sys.exit(6)
if stage == 'progress':
    receipt = Path.home() / '.appstoreconnect' / f'upload-{sys.argv[2]}-{sys.argv[3]}.json'
    print('finish' if receipt.exists() and json.loads(receipt.read_text()).get('confirmed') else 'upload')
if stage == 'submit':
    app, version, build, ipa, app_commit, sdk_commit, digest = sys.argv[2:]
    data = Path(ipa).read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(3)
    source = dict(app=app, version=version, build=build, app_commit=app_commit, sdk_commit=sdk_commit,
                  name=Path(ipa).name, size=len(data), sha256=digest)
    receipt = Path.home() / '.appstoreconnect' / f'upload-{app}-{build}.json'
    if receipt.exists():
        if json.loads(receipt.read_text())['source'] != source:
            sys.exit(4)
    else:
        receipt.write_text(json.dumps({'source': source}))
    if os.environ.get('FAKE_SUBMIT') == 'interrupt':
        sys.exit(5)
    receipt.write_text(json.dumps({'source': source, 'confirmed': True}))
'''

UNIT_CHECKS = LOG + '''
import subprocess
head = subprocess.run(['git', 'rev-parse', 'HEAD'], capture_output=True, text=True, check=True).stdout.strip()
log('unit', head=head)
'''

PLISTBUDDY = '''
import plistlib, sys
with open(sys.argv[3], 'rb') as info:
    value = plistlib.load(info).get(sys.argv[2].split(':', 1)[1])
if value is None:
    sys.exit(1)
print(value)
'''


def executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


def part(script, end, start=None):
    """A script's text from the start marker, or its first line, up to the end marker."""
    text = script.read_text()
    return text[text.index(start) if start else 0:text.index(end)]


class ReleaseFixture(unittest.TestCase):
    """The throwaway checkouts, origins, home folder and stand-ins."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='release-wrapper-')
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.home = root / 'home'
        self.scratch = root / 'scratch'
        self.log = root / 'calls.jsonl'
        self.app_origin = root / 'origins' / 'app.git'
        self.sdk_origin = root / 'origins' / 'sdk.git'
        self.app = root / 'work' / 'alfonso-ios'
        self.sdk = root / 'work' / 'subconscious'
        self.stage = self.scratch / 'alfonso-release'
        self.pending = self.home / '.appstoreconnect' / 'exports' / f'{APP_ID}-{BUILD}' / 'Alfonso.ipa'
        bin_dir = root / 'bin'
        for path in (self.home, self.scratch / 't', self.app, self.sdk, root / 'origins'):
            path.mkdir(parents=True)
        self.log.touch()

        python = f'#!/bin/sh\nexec {sys.executable} "$@"\n'
        executable(bin_dir / 'python3', python)
        executable(bin_dir / 'git', GIT)
        for name, body in [('xcodegen', RECORDER), ('xcodebuild', XCODEBUILD), ('codesign', CODESIGN),
                           ('PlistBuddy', PLISTBUDDY)]:
            executable(bin_dir / name, f'#!{sys.executable}\n' + body)
        executable(bin_dir / 'asc_release.py', ASC_RELEASE)
        (self.home / '.gitconfig').write_text(
            '[user]\n\tname = Release Test\n\temail = release@example.invalid\n'
            '[init]\n\tdefaultBranch = master\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n')
        self.env = {
            'PATH': f'{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(self.home),
            'TMPDIR': str(self.scratch / 't'), 'LANG': 'C', 'FAKE_LOG': str(self.log),
            'FAKE_VERSION': VERSION, 'ASC_APP_ID': APP_ID, 'ASC_TESTER_EMAIL': EMAIL,
            'ALFONSO_OFFLINE_FIXTURE': str(root),
            'GIT_CONFIG_NOSYSTEM': '1', 'GIT_CONFIG_GLOBAL': str(self.home / '.gitconfig'),
            'XDG_CONFIG_HOME': str(self.home / '.config'), 'GIT_ALLOW_PROTOCOL': 'file',
            'GIT_TERMINAL_PROMPT': '0',
        }

        executable(self.app / 'scripts' / RELEASE.name, RELEASE.read_text())
        (self.app / 'scripts' / 'test-asc-release.py').write_text(UNIT_CHECKS)
        executable(self.app / 'scripts' / 'licenses.sh', '#!/bin/sh\necho "licenses $1"\nexit "${LICENSES_EXIT:-0}"\n')
        (self.sdk / 'clients' / 'subc-client-swift').mkdir(parents=True)
        (self.sdk / 'clients' / 'subc-client-swift' / 'Package.swift').write_text('// SDK\n')
        for checkout, origin in [(self.app, self.app_origin), (self.sdk, self.sdk_origin)]:
            self.git(None, 'init', '-q', '--bare', str(origin))
            self.git(checkout, 'init', '-q')
            self.git(checkout, 'add', '-A')
            self.git(checkout, 'commit', '-q', '-m', 'start')
            self.git(checkout, 'remote', 'add', 'origin', f'file://{origin}')
            self.git(checkout, 'push', '-q', 'origin', 'master')
        self.app_head = self.git(self.app, 'rev-parse', 'HEAD')
        self.sdk_head = self.git(self.sdk, 'rev-parse', 'HEAD')

    def git(self, cwd, *args):
        command = [REAL_GIT] + (['-C', str(cwd)] if cwd else []) + list(args)
        return subprocess.run(command, env=self.env, capture_output=True, text=True,
                              check=True).stdout.strip()

    def app_tag(self):
        return self.git(None, 'ls-remote', self.app_origin.as_uri(), f'refs/tags/testflight-{BUILD}')


class ReleaseWrapper(ReleaseFixture):
    def release(self, script=None, launcher=None, args=(BUILD,), **extra):
        """Runs the wrapper, optionally through a shell launcher given the
        lock path and the script as $1 and $2."""
        env = dict(self.env, **extra)
        script = str(script or self.app / 'scripts' / RELEASE.name)
        if launcher:
            lock = str(self.home / '.appstoreconnect' / 'alfonso-release.lock')
            command = ['bash', '-c', launcher, 'launcher', lock, script]
        else:
            command = ['/bin/bash', script, *args]
        result = subprocess.run(command, cwd=self.home, env=env, capture_output=True, text=True, timeout=300)
        self.output = result.stdout + result.stderr
        return result

    def calls(self, tool=None):
        rows = [json.loads(line) for line in self.log.read_text().splitlines()]
        return [row for row in rows if tool is None or row['tool'] == tool]

    def asc(self, stage):
        """The arguments after the stage and app number of each call to one stage."""
        return [row['args'][2:] for row in self.calls('asc') if row['args'][:2] == [stage, APP_ID]]

    def assert_refused_without_effects(self, result):
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertEqual(self.calls(), [], self.output)
        self.assert_nothing_left_behind()

    def assert_nothing_left_behind(self):
        self.assertEqual(self.app_tag(), '')
        self.assertFalse((self.home / '.appstoreconnect').exists())
        self.assertFalse(self.stage.exists())
        self.assertEqual(len(self.git(self.app, 'worktree', 'list').splitlines()), 1)

    def test_stray_stage_marker_is_refused_without_effects(self):
        for marker in ['0', '1', '', f'{self.app_head}:{self.sdk_head}']:
            with self.subTest(marker=marker):
                self.assert_refused_without_effects(self.release(ALFONSO_RELEASE_STAGED=marker))

    def test_check_only_reads(self):
        (self.app / 'unfinished.txt').write_text('uncommitted work does not matter to a check')
        result = self.release(args=['--check'])
        self.assertEqual(result.returncode, 0, self.output)
        self.assertEqual([(row['tool'], row['args']) for row in self.calls()], [('asc', ['check', APP_ID])])
        self.assert_nothing_left_behind()

    def test_a_failed_check_is_reported(self):
        self.assertEqual(self.release(args=['--check'], FAKE_ASC_FAIL='check').returncode, 6, self.output)
        self.assert_nothing_left_behind()

    def test_other_arguments_are_refused(self):
        for args in [[], ['--check', BUILD], [BUILD, '--check'], ['--chek'], ['7.1'], ['']]:
            with self.subTest(args=args):
                self.assert_refused_without_effects(self.release(args=args))

    def test_nonfixture_push_origin_refuses_before_side_effects(self):
        self.git(self.app, 'remote', 'set-url', '--push', 'origin', 'https://example.invalid/app.git')
        self.assert_refused_without_effects(self.release())
        self.assertIn('both origins must point to bare repositories', self.output)

    def test_pinned_run_must_hold_the_release_lock(self):
        self.stage.mkdir(parents=True)
        self.git(self.app, 'worktree', 'add', '-q', '--detach', str(self.stage / 'alfonso-ios'), self.app_head)
        self.git(self.sdk, 'worktree', 'add', '-q', '--detach', str(self.stage / 'subconscious'), self.sdk_head)
        (self.home / '.appstoreconnect').mkdir(mode=0o700)
        pinned = self.stage / 'alfonso-ios' / 'scripts' / RELEASE.name
        marker = f'{self.app_head}:{self.sdk_head}'
        open_lock = f'exec 9>"$1"; exec bash "$2" {BUILD}'
        refusals = {'no lock descriptor': None, 'lock open but not held': open_lock}
        for case, launcher in refusals.items():
            with self.subTest(case):
                result = self.release(pinned, launcher, ALFONSO_RELEASE_STAGED=marker)
                self.assertNotEqual(result.returncode, 0, self.output)
                self.assertIn('does not hold the release lock', self.output)
                self.assertEqual(self.calls(), [])
                self.assertEqual(self.app_tag(), '')
        with self.subTest('lock held by another process'):
            other = os.open(self.home / '.appstoreconnect' / 'alfonso-release.lock', os.O_RDONLY)
            fcntl.flock(other, fcntl.LOCK_EX)
            try:
                result = self.release(pinned, open_lock, ALFONSO_RELEASE_STAGED=marker)
            finally:
                os.close(other)
            self.assertIn('does not hold the release lock', self.output)
            self.assertEqual(self.calls(), [])
        with self.subTest('control: the lock held on descriptor 9'):
            held = f'exec 9>"$1"; python3 -c "import fcntl; fcntl.flock(9, fcntl.LOCK_EX)"; exec bash "$2" {BUILD}'
            result = self.release(pinned, held, ALFONSO_RELEASE_STAGED=marker)
            self.assertEqual(result.returncode, 0, self.output)
            self.assertEqual(self.app_tag(), f'{self.app_head}\trefs/tags/testflight-{BUILD}')

    def test_release_runs_checks_tags_and_uploads_only_the_pinned_commits(self):
        sdk_origin_refs = self.git(None, 'ls-remote', self.sdk_origin.as_uri())
        sdk_tracking = self.git(self.sdk, 'rev-parse', 'refs/remotes/origin/master')
        result = self.release(FAKE_MOVE=f'{self.app}:{self.sdk}')
        self.assertEqual(result.returncode, 0, self.output)
        # Both checkouts moved during the archive; nothing recorded follows them.
        self.assertNotEqual(self.git(self.app, 'rev-parse', 'HEAD'), self.app_head)
        self.assertNotEqual(self.git(self.sdk, 'rev-parse', 'HEAD'), self.sdk_head)
        [unit] = self.calls('unit')
        self.assertEqual((unit['cwd'], unit['head']), (str(self.stage / 'alfonso-ios'), self.app_head))
        self.assertEqual(self.app_tag(), f'{self.app_head}\trefs/tags/testflight-{BUILD}')
        self.assertEqual(self.asc('progress'), [[BUILD, self.app_head, self.sdk_head]])
        self.assertEqual(self.asc('preflight'), [[]])
        self.assertEqual(self.asc('version'), [[VERSION]])
        [discard] = self.asc('discard-reservation')
        self.assertEqual(discard[:2], [VERSION, BUILD])
        self.assertTrue(discard[2].isdecimal())
        [submit] = self.asc('submit')
        self.assertEqual(submit[:5], [VERSION, BUILD, str(self.pending), self.app_head, self.sdk_head])
        self.assertIn(f'build {BUILD} = app {self.app_head[:12]} + sdk {self.sdk_head[:12]}', self.output)
        self.assertEqual(self.asc('finish'), [[BUILD, EMAIL]])
        self.assertEqual(self.asc('crashes'), [[BUILD]])
        # A helper that Xcode leaves running must not keep the release lock.
        self.assertEqual([row['has_lock'] for row in self.calls('xcodebuild')], [False, False])
        # Nothing published for the SDK, and its shared refs were left alone.
        self.assertEqual(self.git(None, 'ls-remote', self.sdk_origin.as_uri()), sdk_origin_refs)
        self.assertEqual(self.git(self.sdk, 'rev-parse', 'refs/remotes/origin/master'), sdk_tracking)
        self.assertEqual(self.git(self.sdk, 'tag'), '')
        # The kept export went once Apple confirmed it, and so did the stage.
        self.assertFalse(self.pending.parent.exists())
        self.assertFalse(self.stage.exists())

    def test_unpushed_sdk_commit_stops_before_tag_and_archive(self):
        sdk_origin_refs = self.git(None, 'ls-remote', self.sdk_origin.as_uri())
        self.git(self.sdk, 'commit', '-q', '--allow-empty', '-m', 'local only')
        result = self.release()
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertIn('origin master', self.output)
        self.assertEqual(self.app_tag(), '')
        self.assertEqual(self.calls('xcodebuild'), [])
        self.assertEqual(self.asc('submit'), [])
        self.assertEqual(self.git(None, 'ls-remote', self.sdk_origin.as_uri()), sdk_origin_refs)

    def test_outdated_license_list_stops_before_tag_and_archive(self):
        result = self.release(LICENSES_EXIT='1')
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertIn("the license list isn't current", self.output)
        self.assertEqual(self.app_tag(), '')
        self.assertEqual(self.calls('xcodebuild'), [])

    def test_unreadable_status_is_not_a_clean_tree(self):
        self.assert_refused_without_effects(self.release(FAKE_GIT_STATUS_FAIL='1'))

    def test_failed_entitlement_read_stops_even_with_output(self):
        result = self.release(FAKE_CODESIGN_FAIL='1')
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertTrue(self.calls('codesign'))
        self.assertEqual(self.asc('submit'), [])
        self.assertEqual(self.asc('finish'), [])

    def test_apple_diagnostics_entitlement_must_be_present_only_in_the_app(self):
        for bundle, evidence in [('Alfonso.app', 'MISSING'),
                                 ('AlfonsoNotificationService.appex', 'NOTIFICATION EXTENSION HOLDS'),
                                 ('AlfonsoShare.appex', 'SHARE EXTENSION HOLDS')]:
            with self.subTest(bundle=bundle):
                result = self.release(FAKE_APPLE_SIGNIN=bundle)
                self.assertNotEqual(result.returncode, 0, self.output)
                self.assertIn(f'{evidence} com.apple.developer.applesignin', self.output)
                self.assertEqual(self.asc('submit'), [])
                self.assertEqual(self.asc('finish'), [])

    def test_a_build_without_one_of_its_domains_is_not_uploaded(self):
        for domain in ('account.cortexkit.io', 'recovery.cortexkit.io', 'cortexkit.io'):
            with self.subTest(domain=domain):
                result = self.release(FAKE_ONLY_DOMAIN=f'webcredentials:{domain}')
                self.assertNotEqual(result.returncode, 0, self.output)
                self.assertIn('MISSING com.apple.developer.associated-domains', self.output)
                self.assertEqual(self.asc('submit'), [])

    def test_unreadable_marketing_version_stops_before_the_version_check(self):
        result = self.release(FAKE_NO_MARKETING='1')
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertTrue(self.calls('xcodebuild'))
        self.assertEqual(self.asc('version'), [])
        self.assertEqual(self.asc('submit'), [])

    def test_missing_xcodegen_stops_before_archive(self):
        (Path(self.env['PATH'].split(':')[0]) / 'xcodegen').unlink()
        result = self.release()
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertEqual(self.calls('xcodebuild'), [])
        self.assertEqual(self.asc('submit'), [])

    def interrupted_upload(self):
        result = self.release(FAKE_SUBMIT='interrupt')
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertTrue((self.home / '.appstoreconnect' / f'upload-{APP_ID}-{BUILD}.json').exists())
        self.assertEqual(stat.S_IMODE(self.pending.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.pending.parent.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(self.pending.parent.parent.stat().st_mode), 0o700)
        # A restart empties /tmp.
        shutil.rmtree(self.scratch)
        (self.scratch / 't').mkdir(parents=True)
        self.log.write_text('')
        return hashlib.sha256(self.pending.read_bytes()).hexdigest()

    def test_resume_uses_the_kept_export_after_tmp_is_emptied(self):
        digest = self.interrupted_upload()
        unrelated = [self.pending.parent / 'notes.txt',
                     self.pending.parent.parent / f'{APP_ID}-{int(BUILD) + 1}' / 'Alfonso.ipa']
        for path in unrelated:
            path.parent.mkdir(exist_ok=True)
            path.write_text('not this release')
        result = self.release()
        self.assertEqual(result.returncode, 0, self.output)
        self.assertEqual(self.calls('xcodebuild'), [])
        self.assertEqual(self.asc('version'), [[VERSION]])
        self.assertEqual(self.asc('submit'),
                         [[VERSION, BUILD, str(self.pending), self.app_head, self.sdk_head, digest]])
        self.assertEqual(self.asc('finish'), [[BUILD, EMAIL]])
        self.assertFalse(self.pending.exists())
        for path in unrelated:
            self.assertEqual(path.read_text(), 'not this release')

    def test_an_uploaded_build_is_only_finished_even_from_later_commits(self):
        result = self.release(FAKE_ASC_FAIL='finish')
        self.assertEqual(result.returncode, 6, self.output)
        self.assertEqual(self.asc('crashes'), [])
        tag = self.app_tag()
        for checkout in (self.app, self.sdk):
            self.git(checkout, 'commit', '-q', '--allow-empty', '-m', 'later work')
        self.log.write_text('')
        result = self.release()
        self.assertEqual(result.returncode, 0, self.output)
        self.assertEqual([row['args'][0] for row in self.calls('asc')], ['progress', 'preflight', 'finish', 'crashes'])
        self.assertEqual(self.calls('xcodebuild') + self.calls('xcodegen'), [])
        self.assertEqual(self.app_tag(), tag)

    def test_a_number_that_cannot_be_used_stops_before_tag_and_archive(self):
        result = self.release(FAKE_ASC_FAIL='progress')
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertEqual([row['args'][0] for row in self.calls('asc')], ['progress'])
        self.assertEqual(self.app_tag(), '')
        self.assertEqual(self.calls('xcodebuild'), [])

    def test_unreadable_crash_reports_are_only_a_warning(self):
        result = self.release(FAKE_ASC_FAIL='crashes')
        self.assertEqual(result.returncode, 0, self.output)
        self.assertIn("WARNING: couldn't read the TestFlight crash reports", self.output)

    def test_resume_refuses_a_changed_kept_export(self):
        self.interrupted_upload()
        with self.pending.open('ab') as out:
            out.write(b'changed')
        changed = self.pending.read_bytes()
        result = self.release()
        self.assertNotEqual(result.returncode, 0, self.output)
        self.assertEqual(self.asc('version'), [])
        self.assertEqual(self.asc('submit'), [])
        self.assertEqual(self.pending.read_bytes(), changed)


class ToolChoice(unittest.TestCase):
    """Only the start of the release script, which picks the tools and runs none of them."""

    NAMES = ['XCODEBUILD', 'XCODEGEN', 'PLISTBUDDY', 'CODESIGN', 'ASC_RELEASE', 'WORK', 'APP_ID', 'TESTER_EMAIL']

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='release-tools-')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.script = self.root / 'checkout' / 'scripts' / RELEASE.name
        executable(self.script, part(RELEASE, 'PROFILE="${ASC_PROFILE') + 'printf "%s\\n" '
                   + ' '.join(f'"${name}"' for name in self.NAMES) + ' "${DEVELOPER_DIR:-}"\n')
        self.ran = self.root / 'ran'
        for name in ('xcodebuild', 'xcodegen'):
            executable(self.root / 'path' / name, f'#!/bin/sh\ntouch {self.ran}\n')

    def choose(self, **env):
        env = {'PATH': f'{self.root}/path:/usr/bin:/bin', 'HOME': str(self.root), **env}
        result = subprocess.run(['/bin/bash', str(self.script)], env=env, capture_output=True, text=True, timeout=10)
        self.assertFalse(self.ran.exists())
        return result

    def test_without_a_fixture_every_tool_is_the_real_one(self):
        chosen = self.choose(ASC_TESTER_EMAIL=EMAIL)
        self.assertEqual(chosen.returncode, 0, chosen.stderr)
        self.assertEqual(chosen.stdout.splitlines(), [
            f'{self.root}/path/xcodebuild', f'{self.root}/path/xcodegen', '/usr/libexec/PlistBuddy', '/usr/bin/codesign',
            f'{self.root}/checkout/scripts/asc_release.py', '/tmp', '6794609541', EMAIL,
            '/Applications/Xcode.app/Contents/Developer'])
        chosen = self.choose(ASC_APP_ID=APP_ID, ASC_TESTER_EMAIL=EMAIL)
        self.assertEqual(chosen.stdout.splitlines()[-3:-1], [APP_ID, EMAIL])
        nobody = self.choose()
        self.assertNotEqual(nobody.returncode, 0)
        self.assertIn('git config alfonso.testerEmail', nobody.stderr)
        (self.root / 'path' / 'xcodegen').unlink()
        self.assertIn('xcodegen not found', self.choose().stderr)

    def test_a_half_set_fixture_stops(self):
        fixture = self.root / 'fixture'
        folders = ['bin', 'home', 'origins', 'scratch', 'work']
        tools = ['asc_release.py', 'codesign', 'PlistBuddy', 'xcodebuild', 'xcodegen']
        for name in folders:
            (fixture / name).mkdir(parents=True)
        for name in tools:
            executable(fixture / 'bin' / name, '#!/bin/sh\n')
        complete = dict(ALFONSO_OFFLINE_FIXTURE=str(fixture), ASC_APP_ID=APP_ID, ASC_TESTER_EMAIL=EMAIL)
        chosen = self.choose(**complete)
        self.assertEqual(chosen.returncode, 0, chosen.stderr)
        self.assertEqual(chosen.stdout.splitlines(), [
            *(f'{fixture}/bin/{name}' for name in ('xcodebuild', 'xcodegen', 'PlistBuddy', 'codesign', 'asc_release.py')),
            f'{fixture}/scratch', APP_ID, EMAIL, ''])

        def assert_stops(label, **env):
            with self.subTest(label):
                chosen = self.choose(**env)
                self.assertNotEqual(chosen.returncode, 0)
                self.assertEqual(chosen.stdout, '')

        assert_stops('empty', **dict(complete, ALFONSO_OFFLINE_FIXTURE=''))
        assert_stops('missing', **dict(complete, ALFONSO_OFFLINE_FIXTURE=str(self.root / 'nowhere')))
        assert_stops('no app', ALFONSO_OFFLINE_FIXTURE=str(fixture), ASC_TESTER_EMAIL=EMAIL)
        assert_stops('no tester', ALFONSO_OFFLINE_FIXTURE=str(fixture), ASC_APP_ID=APP_ID)
        for path in [fixture / name for name in folders] + [fixture / 'bin' / name for name in tools]:
            away = self.root / 'away'
            path.rename(away)
            assert_stops(f'no {path.name}', **complete)
            path.symlink_to(away)
            assert_stops(f'{path.name} is a link', **complete)
            path.unlink()
            away.rename(path)


class ArchiveArguments(unittest.TestCase):
    """Only the archive command of the release script, with shell functions in place of the tools."""

    def archive_args(self, script, opt_in):
        archive = part(script, '  # No PROVISIONING_PROFILE_SPECIFIER', 'echo "==> archiving"')
        harness = r"""
set -euo pipefail
APP_COMMIT=fixture-app-commit
SDK_COMMIT=fixture-sdk-commit
BUILD_NUMBER=123
ARCHIVE=fixture.xcarchive
EXPORT_DIR=fixture-export
XCODEBUILD=xcodebuild
rm() { [[ "$*" == '-rf fixture.xcarchive fixture-export' ]]; }
xcodebuild() {
    printf '%s\0' "$@" >&2
    echo 'ARCHIVE SUCCEEDED'
}
grep() { /usr/bin/grep "$@"; }
"""
        env = {'PATH': '/nonexistent'}  # Only the stand-ins and absolute grep are available.
        if opt_in is not None:
            env['ALFONSO_PRIVATE_APPLE_CHECK'] = opt_in
        result = subprocess.run(['/bin/bash'], input=harness + archive, env=env,
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, (result.stdout, result.stderr))
        self.assertIn('ARCHIVE SUCCEEDED', result.stdout)
        return result.stderr.removesuffix('\0').split('\0')

    def test_only_exact_opt_in_adds_the_private_compile_condition(self):
        expected = [
            '-project', 'Alfonso.xcodeproj', '-scheme', 'Alfonso', '-sdk', 'iphoneos',
            '-configuration', 'Release', '-archivePath', 'fixture.xcarchive',
            '-destination', 'generic/platform=iOS', 'CURRENT_PROJECT_VERSION=123',
            'CODE_SIGN_STYLE=Manual', 'CODE_SIGN_IDENTITY=Apple Distribution', 'DEVELOPMENT_TEAM=5R5846NBPW',
        ]
        for value in (None, '', '0', 'true', '1'):
            with self.subTest(opt_in=value):
                settings = [PRIVATE_CHECK] if value == '1' else []
                self.assertEqual(self.archive_args(RELEASE, value), expected + settings + ['archive'])


if __name__ == '__main__':
    unittest.main()
