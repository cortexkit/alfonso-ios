"""Offline TestFlight checks. No sockets, account, key, certificate or simulator needed."""

import contextlib
import copy
import hashlib
import importlib.util
import io
import json
import os
import pwd
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlencode, urlsplit

import asc_client as client
import asc_release as release
from asc_client import AppleError, InterruptedRequest, NotSent, Refused
from asc_upload import upload

LOOKUP = '/v1/apps/42/buildUploads?'
CHILDREN = '/v1/buildUploads/up/buildUploadFiles'
COMMIT = '/v1/buildUploadFiles/file'
MD5 = hashlib.md5(b'123456789').hexdigest()
BUILD_FILTERS = {'filter[app]': ['42'], 'filter[preReleaseVersion.version]': ['1.0'],
                 'filter[preReleaseVersion.platform]': ['IOS'], 'sort': ['-uploadedDate'], 'limit': ['200']}


def next_link(cursor, **changes):
    """Apple's link to the next page of this version's builds, optionally altered."""
    query = dict({k: v[0] for k, v in BUILD_FILTERS.items()}, cursor=cursor, **changes)
    return 'https://api.appstoreconnect.apple.com/v1/builds?' + urlencode(
        {k: v for k, v in query.items() if v is not None}, doseq=True)


APP_REV, SDK_REV = 'a' * 40, 'b' * 40
NotSent = client.NotSent


def row(kind, key, **attrs):
    return {'type': kind, 'id': key, 'attributes': attrs}


def operation(start, length):
    return {'method': 'PUT', 'offset': start, 'length': length,
            'url': f'https://upload.example.invalid/part/{start}?ticket=synthetic',
            'requestHeaders': [{'name': 'Content-Type', 'value': 'application/octet-stream'}]}


class ReleaseCheck(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.ipa = self.root / 'App.ipa'
        self.ipa.write_bytes(b'123456789')
        self.digest = hashlib.sha256(self.ipa.read_bytes()).hexdigest()
        self.receipt = self.root / 'upload-42-7.json'
        self.out = io.StringIO()
        self.start_over()
        for guard in (patch('asc_client.http.client.HTTPSConnection', side_effect=AssertionError('real network')),
                      patch('asc_client.subprocess.run', side_effect=AssertionError('real credential')),
                      patch('time.sleep', side_effect=AssertionError('unexpected wait')),
                      contextlib.redirect_stdout(self.out)):
            guard.__enter__()
            self.addCleanup(guard.__exit__, None, None, None)

    def start_over(self):
        """A fresh App Store Connect account and no local receipt."""
        if self.receipt.exists():
            self.receipt.unlink()
        self.upload = row('buildUploads', 'up', cfBundleShortVersionString='1.0', cfBundleVersion='7',
                          platform='IOS', state={'state': 'AWAITING_UPLOAD'})
        self.asset = row('buildUploadFiles', 'file', fileName='App.ipa', fileSize=9, assetType='ASSET',
                         uti='com.apple.ipa', assetDeliveryState={'state': 'AWAITING_UPLOAD'},
                         uploadOperations=[operation(4, 5), operation(0, 4)])
        # What the commit must send, and what Apple reports back once it accepts it.
        self.sums = {'file': {'algorithm': 'MD5', 'hash': '25f9e794323b453885f5181f1b624d0b'}}
        self.reported = self.sums
        self.reserved = False
        self.filed = False
        self.listing = None
        self.builds = []
        # Later pages of the build list, by cursor: (rows, next link or None).
        self.pages = {}
        self.faults = {}
        self.replies = {}
        self.calls = []
        self.transfers = []
        self.committed = False

    def apple(self, method, path, body=None):
        self.calls.append((method, path))
        if method == 'GET':
            if path.startswith(LOOKUP):
                self.assertEqual(parse_qs(urlsplit(path).query), {
                    'filter[cfBundleVersion]': ['7'], 'filter[cfBundleShortVersionString]': ['1.0'],
                    'filter[platform]': ['IOS'], 'limit': ['200']})
                if self.reserved and self.listing is not None:
                    return {'data': self.listing}
                return {'data': [self.upload] if self.reserved else []}
            if path.startswith('/v1/builds?'):
                # Only builds of this marketing version count, compared by number, not by upload date.
                query = parse_qs(urlsplit(path).query)
                cursor = query.pop('cursor', [None])
                self.assertEqual(query, BUILD_FILTERS)
                if cursor[0] is None:
                    rows, link = self.builds, self.pages.get(None, (None, None))[1]
                else:
                    rows, link = self.pages[cursor[0]]
                return {'data': rows, 'links': {'next': link}} if link else {'data': rows}
            if path == CHILDREN:
                return {'data': [self.asset] if self.filed else []}
            self.fail(path)
        if body is None:
            self.fail('Missing write body')
        data = body['data']
        fault, applied = self.faults.pop((method, path), (None, True))
        if fault is not None and not applied:
            raise fault
        if method == 'POST' and path == '/v1/buildUploads':
            self.assertEqual(data, {'type': 'buildUploads', 'attributes': {'platform': 'IOS',
                'cfBundleShortVersionString': '1.0', 'cfBundleVersion': '7'},
                'relationships': {'app': {'data': {'id': '42', 'type': 'apps'}}}})
            self.reserved = True
            response = self.upload
        elif method == 'POST' and path == '/v1/buildUploadFiles':
            self.assertEqual(data, {'type': 'buildUploadFiles', 'attributes': {'assetType': 'ASSET',
                'fileName': 'App.ipa', 'fileSize': 9, 'uti': 'com.apple.ipa'},
                'relationships': {'buildUpload': {'data': {'id': 'up', 'type': 'buildUploads'}}}})
            self.filed = True
            response = self.asset
        elif method == 'PATCH' and path == COMMIT:
            self.assertEqual(data, {'type': 'buildUploadFiles', 'id': 'file',
                                    'attributes': {'uploaded': True, 'sourceFileChecksums': self.sums}})
            self.assertEqual(self.transfers[-2:], [b'1234', b'56789'])
            self.complete()
            self.committed = True
            response = self.asset
        else:
            self.fail((method, path))
        if fault is not None:
            raise fault
        return {'data': self.replies.get((method, path), response)}

    def complete(self):
        self.asset['attributes'].update(assetDeliveryState={'state': 'COMPLETE'}, sourceFileChecksums=self.reported)

    def writes(self):
        return [call for call in self.calls if call[0] != 'GET']

    def saved(self):
        return json.loads(self.receipt.read_text())

    def transfer(self, url, headers, data):
        self.assertEqual(headers, {'content-type': 'application/octet-stream', 'content-length': str(len(data))})
        self.assertEqual(url.hostname, 'upload.example.invalid')
        self.transfers.append(bytes(data))

    def attempt(self, *, send=None, sdk=SDK_REV, api=None, digest=None):
        return upload(api or self.apple, self.ipa, self.receipt, '42', '1.0', '7', APP_REV, sdk,
                      digest or self.digest, send=send or self.transfer, sleep=lambda _: None)

    def reserve_without_transfer(self):
        """Leave Apple holding a reservation and a file whose bytes never arrived."""
        with self.assertRaises(InterruptedRequest):
            self.attempt(send=Mock(side_effect=InterruptedRequest('offline')))
        self.assertEqual(self.saved()['file'], 'file')
        self.calls.clear()

    def test_only_the_verified_export_can_be_reserved(self):
        with self.assertRaisesRegex(AppleError, 'after entitlement verification'):
            self.attempt(digest='different')
        self.assertFalse(self.calls)
        self.assertFalse(self.receipt.exists())

    def test_exact_upload_and_read_only_resume(self):
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual(self.transfers, [b'1234', b'56789'])
        self.assertTrue(self.committed)
        self.assertIn('9/9 bytes', self.out.getvalue())
        for value in ('ticket=', 'upload.example.invalid', 'application/octet-stream'):
            self.assertNotIn(value, self.out.getvalue() + self.receipt.read_text())
        self.calls.clear()
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual([(m, p.split('?')[0]) for m, p in self.calls],
                         [('GET', LOOKUP[:-1]), ('GET', CHILDREN)])
        self.assertEqual(len(self.transfers), 2)

    def test_receipt_records_checksum_commit_time_and_confirmation(self):
        self.assertEqual(self.attempt(), 'up')
        saved = self.saved()
        self.assertEqual(saved['source'], dict(app='42', version='1.0', build='7', app_commit=APP_REV, sdk_commit=SDK_REV,
                                               name='App.ipa', size=9, sha256=self.digest))
        self.assertEqual((saved['upload'], saved['file'], saved['submitted'], saved['confirmed']),
                         ('up', 'file', True, True))
        self.assertEqual(saved['checksum'], MD5)
        self.assertRegex(saved['submitted_at'], r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$')

    def test_held_receipt_keeps_commit_time_and_extra_members(self):
        self.faults[('PATCH', COMMIT)] = (InterruptedRequest('lost'), False)
        with self.assertRaises(AppleError):
            self.attempt()
        saved = self.saved()
        self.assertTrue(saved['submitted'])
        self.assertNotIn('confirmed', saved)
        saved.update(submitted_at='2001-02-03T04:05:06Z', note={'kept': True})
        self.receipt.write_text(json.dumps(saved))
        self.complete()
        self.assertEqual(self.attempt(), 'up')
        saved = self.saved()
        self.assertEqual((saved['submitted_at'], saved['note'], saved['confirmed']),
                         ('2001-02-03T04:05:06Z', {'kept': True}, True))

    def test_bad_ranges_stop_before_any_upload_or_commit(self):
        first = operation(0, 4)
        for last in [operation(3, 5), operation(5, 4), operation(4, 4), operation(4, 6),
                     operation(4, True), dict(operation(4, 5), method='POST'),
                     dict(operation(4, 5), url='http://upload.example.invalid'),
                     dict(operation(4, 5), requestHeaders=[{'name': 'Content-Length', 'value': '3'}]),
                     dict(operation(4, 5), requestHeaders=[{'name': 'Authorization', 'value': 'Bearer synthetic-x'}]),
                     dict(operation(4, 5), requestHeaders=[{'name': 'authorization', 'value': ' bearer synthetic-x'}])]:
            with self.subTest(op=last):
                self.asset['attributes']['uploadOperations'] = [first, last]
                with self.assertRaises(AppleError) as failure:
                    self.attempt()
                self.assertNotIn('synthetic', str(failure.exception))
                self.assertFalse(self.transfers)
                self.assertFalse(self.committed)

    def test_lost_upload_create_stops_for_inspection_without_writes(self):
        # Whether or not the reservation landed, a sole lookalike is never adopted from its numbers alone.
        for error, applied in [(InterruptedRequest('lost'), True), (InterruptedRequest('lost'), False),
                               (Refused(409), False), (AppleError('unexpected'), True)]:
            with self.subTest(error=error, applied=applied):
                self.start_over()
                self.faults[('POST', '/v1/buildUploads')] = (error, applied)
                with self.assertRaises(type(error)):
                    self.attempt()
                held = self.receipt.read_text()
                self.calls.clear()
                with self.assertRaisesRegex(AppleError, 'Inspect') as failure:
                    self.attempt()
                self.assertIn('CURRENT_PROJECT_VERSION', str(failure.exception))
                self.assertEqual(self.writes(), [])
                self.assertFalse(self.transfers)
                self.assertEqual(self.receipt.read_text(), held)

    def test_definite_refusal_or_local_failure_leaves_a_resumable_receipt(self):
        for path in ['/v1/buildUploads', '/v1/buildUploadFiles']:
            for error in [Refused(400), Refused(401), Refused(403), Refused(422), NotSent('vault unavailable')]:
                with self.subTest(path=path, error=error):
                    self.start_over()
                    self.faults[('POST', path)] = (error, False)
                    with self.assertRaises(type(error)):
                        self.attempt()
                    self.assertFalse(self.transfers)
                    self.assertEqual(self.attempt(), 'up')
                    posts = [p for m, p in self.calls if m == 'POST']
                    self.assertEqual(posts.count(path), 2)
                    self.assertEqual(len(posts), 3)

    def test_lost_file_create_reconciles_only_from_its_own_upload(self):
        self.faults[('POST', '/v1/buildUploadFiles')] = (InterruptedRequest('lost'), True)
        with self.assertRaises(InterruptedRequest):
            self.attempt()
        self.assertFalse(self.transfers)
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual([p for m, p in self.calls if m == 'POST'], ['/v1/buildUploads', '/v1/buildUploadFiles'])
        # Nothing, or a file that is not this export, under the reservation: stop and write nothing.
        for applied, change in [(False, {}), (True, {'fileSize': 8}), (True, {'fileName': 'Other.ipa'})]:
            with self.subTest(applied=applied, change=change):
                self.start_over()
                self.asset['attributes'].update(change)
                self.faults[('POST', '/v1/buildUploadFiles')] = (Refused(409), applied)
                with self.assertRaises(Refused):
                    self.attempt()
                held = self.receipt.read_text()
                self.calls.clear()
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertEqual(self.writes(), [])
                self.assertFalse(self.transfers)
                self.assertEqual(self.receipt.read_text(), held)

    def test_existing_build_without_receipt_stops(self):
        api = Mock(return_value={'data': [self.upload]})
        with self.assertRaises(AppleError):
            self.attempt(api=api)
        self.assertEqual(api.call_count, 1)
        self.assertEqual(api.call_args.args[0], 'GET')
        self.assertFalse(self.receipt.exists())

    def test_lost_commit_reconciles_using_checksum(self):
        self.faults[('PATCH', COMMIT)] = (InterruptedRequest('lost'), True)
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual(self.calls[-2:], [('PATCH', COMMIT), ('GET', CHILDREN)])
        for bad in [None, {'file': {'hash': 'different', 'algorithm': 'MD5'}}]:
            self.asset['attributes']['sourceFileChecksums'] = bad
            with self.assertRaises(AppleError):
                self.attempt()
        self.assertEqual(sum(m == 'PATCH' for m, _ in self.calls), 1)

    def test_pending_commit_is_never_resent_even_after_restart(self):
        self.faults[('PATCH', COMMIT)] = (InterruptedRequest('lost'), False)
        for _ in range(2):
            with self.assertRaisesRegex(AppleError, 'not confirmed') as failure:
                self.attempt()
            for phrase in ('Do not upload', 'App Store Connect', 'CURRENT_PROJECT_VERSION'):
                self.assertIn(phrase, str(failure.exception))
            self.assertNotIn('confirmed', self.saved())
        self.assertEqual(sum(m == 'PATCH' for m, _ in self.calls), 1)
        self.assertEqual(len(self.transfers), 2)
        self.complete()
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual(sum(m == 'PATCH' for m, _ in self.calls), 1)
        self.assertTrue(self.saved()['confirmed'])

    def test_refused_commit_is_resent_only_after_a_definite_refusal(self):
        for error in [Refused(422), NotSent('vault unavailable')]:
            with self.subTest(error=error):
                self.start_over()
                self.faults[('PATCH', COMMIT)] = (error, False)
                with self.assertRaises(type(error)):
                    self.attempt()
                self.assertFalse(self.saved()['submitted'])
                self.assertNotIn('submitted_at', self.saved())
                self.assertEqual(self.attempt(), 'up')
                self.assertEqual(self.transfers, [b'1234', b'56789'] * 2)
                self.assertEqual(sum(m == 'PATCH' for m, _ in self.calls), 2)

    def test_checksum_hex_case_and_extra_members_are_accepted(self):
        self.reported = {'file': {'algorithm': 'MD5', 'hash': MD5.upper(), 'note': 'synthetic'},
                         'composite': {'algorithm': 'MD5', 'hash': '0' * 32}}
        self.assertEqual(self.attempt(), 'up')
        self.assertEqual(self.saved()['checksum'], MD5)
        self.assertTrue(self.saved()['confirmed'])

    def test_contradictory_file_on_any_leg_stops(self):
        changed = copy.deepcopy(self.asset)
        changed['attributes']['fileSize'] = 8
        self.replies[('POST', '/v1/buildUploadFiles')] = changed
        with self.assertRaisesRegex(AppleError, 'does not match the export'):
            self.attempt()
        self.assertFalse(self.transfers)
        for leg, change in [('PATCH', {'fileName': 'Other.ipa'}), ('PATCH', {'uti': 'public.data'}),
                            ('PATCH', {'id': 'other'}), ('PATCH', {'type': 'builds'})]:
            with self.subTest(leg=leg, change=change):
                self.start_over()
                reply = copy.deepcopy(self.asset)
                reply['attributes'].update(assetDeliveryState={'state': 'COMPLETE'}, sourceFileChecksums=self.sums)
                if 'id' in change or 'type' in change:
                    reply.update(change)
                else:
                    reply['attributes'].update(change)
                self.replies[(leg, COMMIT)] = reply
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertNotIn('confirmed', self.saved())
        # A resumed read through the reservation must find exactly this file, unchanged.
        for change in [{'uti': 'public.data'}, {'id': 'other'}, {'type': 'builds'}]:
            with self.subTest(resume=change):
                self.start_over()
                self.reserve_without_transfer()
                if 'uti' in change:
                    self.asset['attributes'].update(change)
                else:
                    self.asset.update(change)
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertEqual(self.writes(), [])

    def test_reservation_identity_and_state_are_checked_before_writes(self):
        def changed(**attrs):
            record = copy.deepcopy(self.upload)
            record['attributes'].update(attrs)
            return record

        variants = [dict(cfBundleVersion='8'), dict(cfBundleShortVersionString='1.1'), dict(platform='MAC_OS'),
                    dict(state={'state': 'FAILED'}), dict(state={'state': 'PROCESSING'}),
                    dict(state={'state': 'COMPLETE'}), dict(state={'state': 'SOMETHING_NEW'})]
        # A fresh reservation whose reply is not the requested one gets no file.
        for attrs in variants:
            with self.subTest(created=attrs):
                self.start_over()
                self.replies[('POST', '/v1/buildUploads')] = changed(**attrs)
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertEqual(self.writes(), [('POST', '/v1/buildUploads')])
        # A fresh reservation that the app's own upload list does not show gets no file.
        for listing in [[], [row('buildUploads', 'other', **self.upload['attributes'])]]:
            with self.subTest(listing=listing):
                self.start_over()
                self.listing = listing
                with self.assertRaisesRegex(AppleError, 'Inspect'):
                    self.attempt()
                self.assertEqual(self.writes(), [('POST', '/v1/buildUploads')])
        # On resume, the recorded reservation is read through the app's upload list and must still match.
        crossed = [[changed(**attrs)] for attrs in variants] + [
            [], [row('buildUploads', 'other', **self.upload['attributes'])],
            [dict(copy.deepcopy(self.upload), type='builds')]]
        for listing in crossed:
            with self.subTest(resume=listing):
                self.start_over()
                self.reserve_without_transfer()
                held = self.receipt.read_text()
                self.listing = listing
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertEqual(self.writes(), [])
                self.assertEqual(len(self.transfers), 0)
                self.assertEqual(self.receipt.read_text(), held)

    def test_processing_reservation_reconciles_its_committed_file_read_only(self):
        for state in ['PROCESSING', 'COMPLETE']:
            with self.subTest(state=state):
                self.start_over()
                self.faults[('PATCH', COMMIT)] = (InterruptedRequest('lost'), False)
                with self.assertRaises(AppleError):
                    self.attempt()
                self.complete()
                self.upload['attributes']['state'] = {'state': state}
                # Apple now lists this upload's own build; that must not block a read-only check.
                self.builds = [row('builds', 'mine', version='7')]
                self.calls.clear()
                self.assertEqual(self.attempt(), 'up')
                self.assertEqual(self.writes(), [])
                self.assertFalse(any(p.startswith('/v1/builds?') for _, p in self.calls))
                self.assertTrue(self.saved()['confirmed'])

    def test_existing_same_or_newer_build_of_this_version_blocks_writes(self):
        for numbers in [['10'], ['7'], ['7.0.1'], ['6', '8'], ['7.0']]:
            with self.subTest(numbers=numbers):
                self.start_over()
                self.builds = [row('builds', 'b' + n.replace('.', '_'), version=n) for n in numbers]
                with self.assertRaisesRegex(AppleError, 'CURRENT_PROJECT_VERSION'):
                    self.attempt()
                self.assertEqual(self.writes(), [])
                self.assertFalse(self.receipt.exists())
        # A newer build that appears while a reservation waits also stops the resumed transfer.
        self.start_over()
        self.reserve_without_transfer()
        self.builds = [row('builds', 'b8', version='8')]
        with self.assertRaisesRegex(AppleError, 'CURRENT_PROJECT_VERSION'):
            self.attempt()
        self.assertEqual(self.writes(), [])
        # Lower numbers of this version, compared as numbers rather than text, do not block.
        self.start_over()
        self.builds = [row('builds', 'b69', version='6.9'), row('builds', 'b6', version='6')]
        self.assertEqual(self.attempt(), 'up')

    def test_every_page_of_this_version_builds_is_read_through_our_own_query(self):
        def page(start, count):
            return [row('builds', f'b6_{i}', version=f'6.{i}') for i in range(start, start + count)]

        # 201 or more builds of this version, all below ours: every page is read, then the upload goes ahead.
        self.builds = page(0, 200)
        self.pages = {None: (None, next_link('c1')), 'c1': (page(200, 200), next_link('c2')), 'c2': (page(400, 5), None)}
        self.assertEqual(self.attempt(), 'up')
        reads = [p for _, p in self.calls if p.startswith('/v1/builds?')]
        self.assertEqual([parse_qs(urlsplit(p).query).get('cursor') for p in reads], [None, ['c1'], ['c2']])
        # A later page holding a greater number blocks the write.
        self.start_over()
        self.builds = page(0, 200)
        self.pages = {None: (None, next_link('c1')), 'c1': ([row('builds', 'b8', version='8')], None)}
        with self.assertRaisesRegex(AppleError, 'CURRENT_PROJECT_VERSION'):
            self.attempt()
        self.assertEqual(self.writes(), [])
        self.assertFalse(self.receipt.exists())
        # Only a cursor for this exact list on Apple's API host is followed.
        bad = [next_link('c1').replace('https://', 'http://'),
               next_link('c1').replace('api.appstoreconnect.apple.com', 'upload.example.invalid'),
               next_link('c1').replace('api.appstoreconnect.apple.com', 'api.appstoreconnect.apple.com:8443'),
               next_link('c1').replace('https://', 'https://user@'),
               next_link('c1').replace('/v1/builds', '/v1/apps/42/builds'),
               next_link('c1') + '#fragment', next_link(None), next_link('c1') + '&cursor=c2',
               next_link('c1', **{'filter[app]': '43'}), next_link('c1', **{'filter[preReleaseVersion.version]': '1.1'}),
               next_link('c1', **{'filter[preReleaseVersion.platform]': None}), next_link('c1', include='app'),
               next_link('bad cursor'), 'more']
        for link in bad:
            with self.subTest(link=link):
                self.start_over()
                self.pages = {None: (None, link), 'c1': ([], None), 'c2': ([], None)}
                with self.assertRaises(AppleError):
                    self.attempt()
                self.assertEqual(self.writes(), [])
                self.assertEqual(sum(p.startswith('/v1/builds?') for _, p in self.calls), 1)
        # A repeated cursor, or a list that never ends, stops without writing.
        self.start_over()
        self.pages = {None: (None, next_link('c1')), 'c1': ([], next_link('c1'))}
        with self.assertRaisesRegex(AppleError, 'repeated'):
            self.attempt()
        self.assertEqual(self.writes(), [])
        self.start_over()
        self.pages = {None: (None, next_link('c0')), **{f'c{i}': ([], next_link(f'c{i + 1}')) for i in range(100)}}
        with self.assertRaisesRegex(AppleError, 'Too many builds'):
            self.attempt()
        self.assertEqual(self.writes(), [])
        self.assertEqual(sum(p.startswith('/v1/builds?') for _, p in self.calls), 50)

    def test_repeat_only_the_interrupted_part(self):
        def part(url, headers, data):
            self.transfer(url, headers, data)
            if len(self.transfers) == 1:
                raise InterruptedRequest('offline')
        self.assertEqual(self.attempt(send=part), 'up')
        self.assertEqual(self.transfers, [b'1234', b'1234', b'56789'])

    def test_interruption_refuses_new_source_or_bytes_and_no_false_ledger(self):
        with patch.object(release, 'call', self.apple), patch.object(release, 'upload',
                lambda *args: upload(*args, send=Mock(side_effect=InterruptedRequest()), sleep=lambda _: None)):
            with self.assertRaises(InterruptedRequest):
                release.submit(self.root, '42', '1.0', '7', self.ipa, APP_REV, SDK_REV, self.digest)
        self.assertFalse(self.committed)
        self.assertFalse((self.root / 'alfonso-builds.tsv').exists())
        self.calls.clear()
        with self.assertRaises(AppleError):
            self.attempt(sdk='different')
        self.ipa.write_bytes(b'987654321')
        with self.assertRaisesRegex(AppleError, 'Do not resume'):
            self.attempt(digest=hashlib.sha256(self.ipa.read_bytes()).hexdigest())
        self.assertFalse(self.calls)
        self.ipa.write_bytes(b'123456789')
        self.assertEqual(self.attempt(), 'up')
        self.assertNotIn('POST', [m for m, _ in self.calls])

    def test_ledger_written_once_after_receipt(self):
        with patch.object(release, 'call', self.apple), patch.object(release, 'upload',
                lambda *args: upload(*args, send=self.transfer)):
            args = (self.root, '42', '1.0', '7', self.ipa, APP_REV, SDK_REV, self.digest)
            release.submit(*args)
            with self.assertRaises(AppleError):
                release.submit(*args)
        rows = (self.root / 'alfonso-builds.tsv').read_text().splitlines()
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[1].split('\t'), ['7', self.saved()['submitted_at'], APP_REV, SDK_REV])

    def test_bearer_only_sent_to_api_and_refreshed_per_request(self):
        with patch.object(client, 'vault_token', side_effect=['one', 'two']) as token, \
                patch.object(client, 'exchange', return_value=b'{}') as send:
            client.call('GET', '/v1/builds')
            client.put_part(urlsplit(operation(0, 1)['url']), {}, b'1')
            client.call('GET', '/v1/builds')
        self.assertEqual([c.args for c in token.call_args_list], [(), ()])
        self.assertEqual([c.args[0] for c in send.call_args_list],
                         ['api.appstoreconnect.apple.com', 'upload.example.invalid', 'api.appstoreconnect.apple.com'])
        self.assertEqual([c.args[3].get('Authorization') for c in send.call_args_list], ['Bearer one', None, 'Bearer two'])

    def test_a_read_without_an_answer_is_asked_again_and_a_write_never(self):
        lost = InterruptedRequest('lost')
        for method, answers, asked in [('GET', [lost, lost, b'{"data":[]}'], 3), ('GET', [lost] * 9, 4),
                                       ('POST', [lost, b'{}'], 1), ('PATCH', [lost, b'{}'], 1), ('DELETE', [lost, b'{}'], 1)]:
            with self.subTest(method=method, asked=asked), patch.object(client.time, 'sleep') as wait, \
                    patch.object(client, 'vault_token', return_value='example.synthetic.only') as token, \
                    patch.object(client, 'exchange', side_effect=answers) as send:
                if asked == 3:
                    self.assertEqual(client.call(method, '/v1/builds'), {'data': []})
                else:
                    with self.assertRaises(InterruptedRequest):
                        client.call(method, '/v1/builds')
                self.assertEqual([send.call_count, token.call_count, wait.call_count], [asked, asked, asked - 1])

    def test_no_follow_or_echo_of_signed_url(self):
        conn = Mock()
        conn.getresponse.return_value.status = 307
        conn.getresponse.return_value.read.return_value = b'signed-example'
        with patch.object(client.http.client, 'HTTPSConnection', return_value=conn) as open_conn:
            with self.assertRaises(Refused) as failure:
                client.put_part(urlsplit(operation(0, 1)['url']), {}, b'1')
        self.assertNotIn('ticket=', str(failure.exception))
        self.assertNotIn('signed-example', str(failure.exception))
        self.assertEqual(open_conn.call_count, 1)
        conn.close.assert_called_once()

    def test_crash_reports_are_read_with_the_same_uploader(self):
        for denied in [True, False]:
            with self.subTest(denied=denied), \
                    patch.object(client, 'vault_token', return_value='example.synthetic.only') as token, \
                    patch.object(client, 'exchange', return_value=b'{"data":[]}') as send:
                if denied:
                    token.side_effect = NotSent('not enrolled')
                    with self.assertRaisesRegex(NotSent, 'not enrolled'):
                        client.crash_reports('42', 50)
                    send.assert_not_called()
                else:
                    self.assertEqual(client.crash_reports('42', 50), {'data': []})
                    self.assertEqual(send.call_count, 1)
                    self.assertEqual(send.call_args.args[1], 'GET')
                    self.assertTrue(send.call_args.args[2].startswith('/v1/apps/42/betaFeedbackCrashSubmissions?'))
                token.assert_called_once_with()

    def test_group_lookup_does_not_send_after_its_token_uses_up_the_budget(self):
        with patch.object(client.time, 'monotonic', side_effect=[100, 110]), \
                patch.object(client, 'vault_token', return_value='example.synthetic.only') as token, \
                patch.object(client, 'exchange') as send:
            with self.assertRaises(NotSent):
                client.call('GET', '/v1/betaGroups', deadline=110)
        token.assert_called_once_with(timeout=10)
        send.assert_not_called()

    def test_version_floor_and_unreadable_listing(self):
        highest = {'data': [{'attributes': {'version': '2.10'}}]}
        with patch.object(release, 'call', return_value=highest):
            release.version_check('42', '2.11')
            with self.assertRaises(AppleError):
                release.version_check('42', '2.9')
        with patch.object(release, 'call', side_effect=Refused(403)):
            with self.assertRaises(Refused):
                release.version_check('42', '2.11')

    def test_standalone_finish_cannot_use_an_old_assigned_build_without_a_receipt(self):
        build = row('builds', 'old', version='7', processingState='VALID', expired=False, usesNonExemptEncryption=False)
        tester = row('betaTesters', 'tester', email='person@example.invalid')
        folder = self.root / '.appstoreconnect'
        folder.mkdir()
        for value in [None, 'null', '{}', '{"submitted":true,"upload":"up"}']:
            with self.subTest(value=value):
                if value is not None:
                    (folder / self.receipt.name).write_text(value)
                with patch.object(release.Path, 'home', return_value=self.root), \
                        patch.object(release, 'call', side_effect=[{'data': [build]}, {'data': [tester]}, {'data': [tester]}]) as api, \
                        patch.object(release.sys, 'argv', ['test', 'finish', '42', '7', 'person@example.invalid']):
                    with self.assertRaises(AppleError):
                        release.main()
                api.assert_not_called()
        self.assertNotIn('installable', self.out.getvalue())

    def ready_to_finish(self):
        self.start_over()
        for name in ('alfonso-builds.tsv', 'assignment-42-7.json'):
            (self.root / name).unlink(missing_ok=True)
        with patch.object(release, 'call', self.apple), patch.object(release, 'upload',
                lambda *args: upload(*args, send=self.transfer)):
            release.submit(self.root, '42', '1.0', '7', self.ipa, APP_REV, SDK_REV, self.digest)
        self.upload['attributes']['state']['state'] = 'COMPLETE'
        self.upload['relationships'] = {'build': {'data': {'id': 'mine', 'type': 'builds'}}}
        self.build = row('builds', 'mine', version='7', processingState='VALID', expired=False,
                         usesNonExemptEncryption=False)
        self.tester = row('betaTesters', 'tester', email='person@example.invalid', state='INSTALLED')
        self.beta = 'IN_BETA_TESTING'
        self.members = []
        self.expiry_readback = None
        self.groups = []
        self.group_unavailable = False
        self.group_members = [self.tester]
        self.group_builds = [self.build]
        self.tester_links = {}
        self.assignment_replies = []
        self.declaration = None
        self.calls.clear()

    # The one build that is looked for, in the one group.
    GROUP_BUILD = '/v1/builds?' + urlencode({'filter[app]': '42', 'filter[id]': 'mine', 'filter[betaGroups]': 'internal', 'limit': 2})

    def finish_call(self, method, path, body=None, *, deadline=None):
        self.calls.append((method, path))
        if method == 'GET':
            if path == '/v1/apps/42?fields[apps]=bundleId':
                return {'data': row('apps', '42', bundleId='io.cortexkit.alfonso')}
            if path == '/v1/buildUploads/up?include=build':
                return {'data': self.upload}
            if path == self.GROUP_BUILD:
                self.assertIsNotNone(deadline)
                return {'data': self.group_builds}
            if path.startswith('/v1/builds?'):
                self.assertEqual(parse_qs(urlsplit(path).query), {'filter[app]': ['42'], 'filter[id]': ['mine'],
                    'filter[preReleaseVersion.version]': ['1.0'], 'filter[preReleaseVersion.platform]': ['IOS'], 'limit': ['2']})
                return {'data': [self.build]}
            if path == '/v1/builds/mine':
                return {'data': self.expiry_readback if self.expiry_readback is not None else self.build}
            if path == '/v1/builds/mine/buildBetaDetail':
                return {'data': row('buildBetaDetails', 'detail', internalBuildState=self.beta)}
            if path.startswith('/v1/betaTesters?'):
                self.assertEqual(parse_qs(urlsplit(path).query), {'filter[email]': ['person@example.invalid'],
                                                              'filter[apps]': ['42'], 'limit': ['2']})
                return {'data': [self.tester], 'links': self.tester_links}
            if path == '/v1/builds/mine/individualTesters?limit=200':
                return {'data': self.members}
            if path.startswith('/v1/betaGroups?'):
                self.assertEqual(parse_qs(urlsplit(path).query), {'filter[app]': ['42'], 'limit': ['200']})
                self.assertIsNotNone(deadline)
                if self.group_unavailable:
                    raise InterruptedRequest('group list temporarily unavailable')
                return {'data': self.groups}
            if path == '/v1/betaGroups/internal/betaTesters?limit=200':
                self.assertIsNotNone(deadline)
                return {'data': self.group_members}
        elif method == 'PATCH':
            self.assertEqual((path, body), ('/v1/builds/mine', {'data': {
                'type': 'builds', 'id': 'mine', 'attributes': {'usesNonExemptEncryption': False}}}))
            return self.declaration()
        elif method == 'POST':
            if path == '/v1/builds/mine/relationships/individualTesters':
                self.assertEqual(body, {'data': [{'type': 'betaTesters', 'id': 'tester'}]})
            elif path == '/v1/betaTesters/tester/relationships/builds':
                self.assertEqual(body, {'data': [{'type': 'builds', 'id': 'mine'}]})
            else:
                self.fail(path)
            result = self.assignment_replies.pop(0)
            if isinstance(result, Exception):
                raise result
            self.members = result
            return {}
        self.fail((method, path))

    def finish(self, after_wait=None):
        with patch.object(release, 'call', self.finish_call), patch.object(release.time, 'sleep', side_effect=after_wait):
            release.finish(self.root, '42', '7', 'person@example.invalid')

    def test_expired_upload_cannot_be_announced_even_if_assigned(self):
        self.ready_to_finish()
        self.members = [self.tester]
        self.build['attributes']['expired'] = True
        with self.assertRaisesRegex(AppleError, 'expiration'):
            self.finish()
        self.assertEqual(self.writes(), [])
        self.assertNotIn('assignment confirmed', self.out.getvalue())

    def test_missing_expiration_reads_only_the_reserved_build_before_group_confirmation(self):
        self.ready_to_finish()
        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]
        self.expiry_readback = self.build | {'attributes': self.build['attributes'] | {'expired': False}}
        del self.build['attributes']['expired']
        self.finish()
        self.assertEqual(self.writes(), [])
        self.assertEqual(self.calls.count(('GET', '/v1/builds/mine')), 2)
        self.assertIn('existing internal group access confirmed; internal testing active', self.out.getvalue())

    def test_expiration_readback_cannot_change_build_app_processing_or_declaration(self):
        for label in ('id', 'app', 'version', 'processing', 'declaration'):
            with self.subTest(label=label):
                self.ready_to_finish()
                record = self.build | {'attributes': self.build['attributes'].copy()}
                self.build['attributes']['expired'] = None
                if label == 'id':
                    record['id'] = 'another'
                elif label == 'app':
                    record['relationships'] = {'app': {'data': row('apps', 'another')}}
                elif label == 'version':
                    record['attributes']['version'] = '8'
                elif label == 'processing':
                    record['attributes']['processingState'] = 'PROCESSING'
                else:
                    del record['attributes']['usesNonExemptEncryption']
                self.expiry_readback = record
                with self.assertRaises(AppleError):
                    self.finish()
                self.assertEqual(self.calls[-1], ('GET', '/v1/builds/mine'))
                self.assertEqual(self.writes(), [])

    def test_group_evidence_must_match_internal_group_app_tester_and_build(self):
        for scenario in ('external', 'wrong app', 'wrong tester', 'wrong build', 'all builds only'):
            with self.subTest(scenario=scenario):
                self.ready_to_finish()
                group = row('betaGroups', 'internal', isInternalGroup=scenario != 'external')
                self.groups = [group]
                if scenario == 'wrong app':
                    group['relationships'] = {'app': {'data': row('apps', 'another')}}
                elif scenario == 'wrong tester':
                    self.group_members = [self.tester | {'id': 'another'}]
                elif scenario == 'wrong build':
                    self.group_builds = [self.build | {'id': 'another'}]
                elif scenario == 'all builds only':
                    group['attributes']['hasAccessToAllBuilds'] = True
                    self.group_builds = []
                self.assignment_replies = [[self.tester]]
                self.finish()
                self.assertEqual(self.writes(), [('POST', '/v1/builds/mine/relationships/individualTesters')])
        self.assertNotIn('existing internal group access', self.out.getvalue())

    def test_group_access_still_requires_fresh_active_beta_state(self):
        self.ready_to_finish()
        self.beta = 'READY_FOR_BETA_TESTING'
        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]
        self.assignment_replies = [[]]
        with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
            self.finish()
        self.assertEqual(self.writes(), [])
        self.assertNotIn('existing internal group access', self.out.getvalue())

    def test_group_membership_survives_an_unavailable_read_while_beta_activates(self):
        self.ready_to_finish()
        self.beta = 'READY_FOR_BETA_TESTING'
        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]
        self.assignment_replies = [[]]
        waits = []

        def after_wait(seconds):
            waits.append(seconds)
            self.assertNotIn('internal testing active', self.out.getvalue())
            if len(waits) == 1:
                self.group_unavailable = True
            elif len(waits) == 2:
                self.beta = 'IN_BETA_TESTING'
            elif len(waits) == 3:
                self.group_unavailable = False

        self.finish(after_wait)
        self.assertEqual(len(waits), 3)
        self.assertEqual(sum(path.startswith('/v1/betaGroups?') for _, path in self.calls), 4)
        self.assertEqual(self.writes(), [])
        self.assertIn('existing internal group access confirmed; internal testing active', self.out.getvalue())

    def test_removed_group_membership_is_not_confirmed_even_when_beta_is_active(self):
        self.ready_to_finish()
        self.beta = 'READY_FOR_BETA_TESTING'
        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]
        self.assignment_replies = [[]]

        def after_wait(_):
            self.group_members = []
            self.beta = 'IN_BETA_TESTING'

        with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
            self.finish(after_wait)
        membership_read = ('GET', '/v1/betaGroups/internal/betaTesters?limit=200')
        self.assertGreater(self.calls.count(membership_read), 1)
        self.assertEqual(self.writes(), [])
        self.assertNotIn('internal testing active', self.out.getvalue())

    def test_individual_access_needs_no_writes_or_group_reads(self):
        self.ready_to_finish()
        self.members = [self.tester]
        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]
        self.finish()
        self.assertEqual(self.writes(), [])
        self.assertFalse(any(path.startswith('/v1/betaGroups') for _, path in self.calls))
        self.assertIn('tester assignment confirmed; internal testing active', self.out.getvalue())

    def test_inconclusive_group_reads_still_allow_individual_assignment(self):
        for scenario in ('malformed flag', 'malformed rows', 'null build list', 'error beside member data'):
            with self.subTest(scenario=scenario):
                self.ready_to_finish()
                group = row('betaGroups', 'internal', isInternalGroup=True)
                self.groups = [group]
                members_reply = {'data': [self.tester]}
                builds_reply = {'data': [self.build]}
                if scenario == 'malformed flag':
                    group['attributes']['isInternalGroup'] = 'true'
                elif scenario == 'malformed rows':
                    self.groups = [None, 'bad', {'attributes': {'isInternalGroup': True}}]
                elif scenario == 'null build list':
                    builds_reply = {'data': None}
                else:
                    members_reply = {'data': [self.tester], 'errors': [{'status': '403'}]}

                def api(method, path, body=None, *, deadline=None):
                    if method == 'GET' and path == '/v1/betaGroups/internal/betaTesters?limit=200':
                        self.calls.append((method, path))
                        return members_reply
                    if method == 'GET' and path == self.GROUP_BUILD:
                        self.calls.append((method, path))
                        return builds_reply
                    return self.finish_call(method, path, body, deadline=deadline)

                self.assignment_replies = [[self.tester]]
                with patch.object(release, 'call', api), patch.object(release.time, 'sleep'):
                    release.finish(self.root, '42', '7', 'person@example.invalid')
                self.assertEqual(self.writes(), [('POST', '/v1/builds/mine/relationships/individualTesters')])
                self.assertIn('tester assignment confirmed', self.out.getvalue())

    def test_tester_lookup_requires_one_active_tester_and_encodes_email(self):
        email = 'person+ios&beta@example.invalid'
        for scenario in ('missing state', 'invited only', 'two testers', 'next page'):
            with self.subTest(scenario=scenario):
                self.ready_to_finish()
                tester = row('betaTesters', 'tester', email=email, state='ACCEPTED')
                reply = {'data': [tester], 'links': {}}
                if scenario == 'missing state':
                    del tester['attributes']['state']
                elif scenario == 'invited only':
                    tester['attributes']['state'] = 'INVITED'
                elif scenario == 'two testers':
                    reply['data'].append(row('betaTesters', 'other', email=email, state='ACCEPTED'))
                else:
                    reply['links'] = {'next': 'https://example.invalid/never-follow'}

                def api(method, path, body=None, *, deadline=None):
                    if method == 'GET' and path.startswith('/v1/betaTesters?'):
                        self.calls.append((method, path))
                        self.assertIn('filter%5Bemail%5D=person%2Bios%26beta%40example.invalid', path)
                        return reply
                    return self.finish_call(method, path, body, deadline=deadline)

                with patch.object(release, 'call', api), patch.object(release.time, 'sleep'):
                    with self.assertRaisesRegex(AppleError, 'exactly one active tester') as caught:
                        release.finish(self.root, '42', '7', email)
                self.assertEqual(self.writes(), [])
                self.assertNotIn(email, str(caught.exception) + self.out.getvalue())

    def test_forbidden_assignment_endpoint_stops_without_further_writes(self):
        first = '/v1/builds/mine/relationships/individualTesters'
        second = '/v1/betaTesters/tester/relationships/builds'
        for forbidden, replies, expected in (
                (first, [Refused(403)], [first]),
                (second, [Refused(404), Refused(403)], [first, second])):
            with self.subTest(forbidden=forbidden):
                self.ready_to_finish()
                self.assignment_replies = replies
                with self.assertRaisesRegex(Refused, 'HTTP 403') as caught:
                    self.finish()
                self.assertEqual([path for method, path in self.writes() if method == 'POST'], expected)
                self.assertFalse((self.root / 'assignment-42-7.json').exists())
                self.assertNotIn('person@example.invalid', self.out.getvalue() + str(caught.exception))

    def test_repeated_assignment_refusals_end_without_leaking_details(self):
        self.ready_to_finish()
        self.assignment_replies = [Refused(404)] * 16
        with self.assertRaisesRegex(AppleError, 'Could not confirm tester') as caught:
            self.finish()
        self.assertEqual(len(self.writes()), 16)
        for text in (str(caught.exception), self.out.getvalue()):
            self.assertNotIn('HTTP 404', text)
            self.assertNotIn('person@example.invalid', text)

    def test_interrupted_second_assignment_endpoint_is_never_repeated(self):
        first = '/v1/builds/mine/relationships/individualTesters'
        second = '/v1/betaTesters/tester/relationships/builds'
        for group_access in (False, True):
            with self.subTest(group_access=group_access):
                self.ready_to_finish()
                self.assignment_replies = [Refused(404), InterruptedRequest('lost')]
                appeared = False

                def after_wait(_):
                    nonlocal appeared
                    if group_access and not appeared:
                        appeared = True
                        self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]

                if group_access:
                    self.finish(after_wait)
                    self.assertIn('existing internal group access confirmed', self.out.getvalue())
                else:
                    with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
                        self.finish()
                    posts = [path for method, path in self.writes() if method == 'POST']
                    self.calls.clear()
                    with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
                        self.finish()
                    self.assertEqual(self.writes(), [])
                    self.assertEqual(posts, [first, second])
                    continue
                self.assertEqual([path for method, path in self.writes() if method == 'POST'], [first, second])

    def test_unconfirmed_or_malformed_expiration_stops_even_with_individual_access(self):
        for flag in (None, 'false', 'missing'):
            with self.subTest(flag=flag):
                self.ready_to_finish()
                self.members = [self.tester]
                self.build['attributes']['expired'] = flag
                if flag == 'missing':
                    del self.build['attributes']['expired']
                with self.assertRaisesRegex(AppleError, 'expiration'):
                    self.finish()
                self.assertEqual(self.writes(), [])
                self.assertNotIn('assignment confirmed', self.out.getvalue())

    def test_reserved_build_of_another_app_stops_without_assignment(self):
        self.ready_to_finish()
        self.build['relationships'] = {'app': {'data': row('apps', 'another')}}
        with self.assertRaisesRegex(AppleError, 'Wrong build number or app'):
            self.finish()
        self.assertEqual(self.writes(), [])

    def test_group_access_can_be_confirmed_after_the_last_definitive_assignment_refusal(self):
        self.ready_to_finish()
        self.assignment_replies = [Refused(409)] * 16

        def finish_call(method, path, body=None, *, deadline=None):
            try:
                return self.finish_call(method, path, body, deadline=deadline)
            finally:
                if method == 'POST' and not self.assignment_replies:
                    self.groups = [row('betaGroups', 'internal', isInternalGroup=True)]

        with patch.object(release, 'call', finish_call), patch.object(release.time, 'sleep'):
            release.finish(self.root, '42', '7', 'person@example.invalid')
        self.assertEqual(len(self.writes()), 16)
        self.assertIn('existing internal group access confirmed', self.out.getvalue())

    def test_tester_selection_rejects_case_mismatch_and_pagination(self):
        for changed_email in (True, False):
            with self.subTest(changed_email=changed_email):
                self.ready_to_finish()
                if changed_email:
                    self.tester['attributes']['email'] = 'PERSON@example.invalid'
                else:
                    self.tester_links = {'next': 'https://example.invalid/never-follow'}
                with self.assertRaisesRegex(AppleError, 'exactly one active tester'):
                    self.finish()
                self.assertEqual(self.writes(), [])

    def test_only_exact_valid_build_assigned_with_readback(self):
        self.ready_to_finish()
        self.build['attributes']['processingState'] = 'PROCESSING'
        self.assignment_replies = [Refused(404), [self.tester]]
        self.finish(lambda _: self.build['attributes'].update(processingState='VALID'))
        self.assertEqual(self.writes(), [('POST', '/v1/builds/mine/relationships/individualTesters'),
                                         ('POST', '/v1/betaTesters/tester/relationships/builds')])
        self.assertEqual(self.calls[-3], ('GET', '/v1/builds/mine/individualTesters?limit=200'))
        self.assertEqual(self.calls[-1], ('GET', '/v1/builds/mine/buildBetaDetail'))
        self.assertIn('assignment confirmed; internal testing active', self.out.getvalue())
        self.assertNotIn('installable', self.out.getvalue())
        self.calls.clear()
        self.finish()
        self.assertEqual(self.writes(), [])

    def test_a_lost_answer_while_waiting_is_asked_again(self):
        for lost_path in ('/v1/buildUploads/up?include=build', '/v1/builds/mine/buildBetaDetail'):
            for error in (InterruptedRequest('lost'), NotSent('no token')):
                with self.subTest(path=lost_path, error=error):
                    self.ready_to_finish()
                    self.members = [self.tester]
                    lost = [error]

                    def flaky(method, path, body=None, *, deadline=None):
                        if path == lost_path and lost:
                            raise lost.pop()
                        return self.finish_call(method, path, body, deadline=deadline)

                    waits = []
                    with patch.object(release, 'call', flaky), patch.object(release.time, 'sleep', waits.append):
                        release.finish(self.root, '42', '7', 'person@example.invalid')
                    self.assertEqual(waits, [30])
                    self.assertEqual(self.writes(), [])
                    self.assertIn('Asking again.', self.out.getvalue())
                    self.assertIn('assignment confirmed; internal testing active', self.out.getvalue())

    def test_apple_that_never_answers_ends_the_wait(self):
        self.ready_to_finish()
        clock = iter([0, 1, 31 * 60])
        with patch.object(release, 'call', side_effect=InterruptedRequest('lost')), \
                patch.object(release.time, 'sleep'), patch.object(release.time, 'monotonic', lambda: next(clock)):
            with self.assertRaisesRegex(AppleError, 'not ready after 30 minutes'):
                release.processed_build({'upload': 'up', 'source': {}})

    def test_failed_or_wrong_build_stops_without_assignment(self):
        self.ready_to_finish()
        for change in [dict(version='6'), dict(processingState='INVALID'), dict(expired=None),
                       dict(usesNonExemptEncryption=0)]:
            with self.subTest(change=change), patch.dict(self.build['attributes'], change):
                with self.assertRaises(AppleError):
                    self.finish()
        self.assertEqual(self.writes(), [])
        self.assertNotIn('assignment confirmed', self.out.getvalue())

    def undeclared(self):
        """A processed build that waits for the export compliance answer, as every new upload does."""
        self.ready_to_finish()
        self.members = [self.tester]
        self.build['attributes']['usesNonExemptEncryption'] = None
        self.beta = 'MISSING_EXPORT_COMPLIANCE'

    def test_missing_export_declaration_is_made_once_and_waited_for(self):
        for lost_reply in (False, True):
            with self.subTest(lost_reply=lost_reply):
                self.undeclared()
                answered = copy.deepcopy(self.build)
                answered['attributes']['usesNonExemptEncryption'] = False

                def declare():
                    self.expiry_readback = answered
                    if lost_reply:
                        raise InterruptedRequest('lost')
                    return {'data': answered}

                self.declaration = declare
                # The build list and the testing detail show the answer only later.
                waits = []

                def after_wait(_):
                    waits.append(None)
                    if len(waits) == 1:
                        self.build['attributes']['usesNonExemptEncryption'] = False
                    else:
                        self.beta = 'IN_BETA_TESTING'

                self.finish(after_wait)
                self.assertEqual(len(waits), 2)
                self.assertEqual(self.writes(), [('PATCH', '/v1/builds/mine')])
                self.assertIn('Declared export compliance', self.out.getvalue())
                self.assertIn('assignment confirmed; internal testing active', self.out.getvalue())

    def test_unconfirmed_export_declaration_stops_without_assignment(self):
        for reply in ({'data': None}, Refused(409), 'other build'):
            with self.subTest(reply=reply):
                self.undeclared()

                def declare():
                    if isinstance(reply, Exception):
                        raise reply
                    return {'data': self.build | {'id': 'other'}} if reply == 'other build' else reply

                self.declaration = declare
                with self.assertRaisesRegex(AppleError, 'export compliance|identity'):
                    self.finish()
                self.assertEqual(self.writes(), [('PATCH', '/v1/builds/mine')])

    def test_an_answer_on_record_is_never_changed(self):
        self.ready_to_finish()
        self.members = [self.tester]
        self.build['attributes']['usesNonExemptEncryption'] = True
        self.finish()
        self.assertEqual(self.writes(), [])

    def test_lost_or_refused_export_answer_with_unconfirmed_readback_stops(self):
        for failure, change, pattern in [
                (InterruptedRequest('lost'), {'usesNonExemptEncryption': None}, 'export compliance'),
                (InterruptedRequest('lost'), {'usesNonExemptEncryption': True}, 'export compliance'),
                (Refused(403), {'usesNonExemptEncryption': None}, 'export compliance'),
                (InterruptedRequest('lost'), {'id': 'other'}, 'identity')]:
            with self.subTest(failure=failure, change=change):
                self.undeclared()
                readback = copy.deepcopy(self.build)
                if 'id' in change:
                    readback['id'] = change['id']
                else:
                    readback['attributes'].update(change)
                self.expiry_readback = readback

                def declare(failure=failure):
                    raise failure

                self.declaration = declare
                with self.assertRaisesRegex(AppleError, pattern) as caught:
                    self.finish()
                self.assertEqual(self.writes(), [('PATCH', '/v1/builds/mine')])
                self.assertNotIn('assignment confirmed', self.out.getvalue())
                self.assertNotIn('person@example.invalid', str(caught.exception))

    def test_long_processing_refreshes_the_vault_token_for_every_request(self):
        upload_record = row('buildUploads', 'up', cfBundleShortVersionString='1.0', cfBundleVersion='7',
                            platform='IOS', state={'state': 'COMPLETE'})
        upload_record['relationships'] = {'build': {'data': {'type': 'builds', 'id': 'mine'}}}
        issued = []
        auth_headers = []
        polls = []

        def next_token():
            value = f'synthetic-vault-token-{len(issued)}'
            issued.append(value)
            return value

        def fake_exchange(host, method, target, headers, data):
            self.assertEqual((host, method), ('api.appstoreconnect.apple.com', 'GET'))
            self.assertIsNone(data)
            auth_headers.append(headers['Authorization'])
            if target == '/v1/buildUploads/up?include=build':
                return json.dumps({'data': upload_record}).encode()
            if target.startswith('/v1/builds?'):
                polls.append(target)
                state = 'PROCESSING' if len(polls) <= 42 else 'VALID'
                record = row('builds', 'mine', version='7', processingState=state, expired=False,
                             usesNonExemptEncryption=False)
                return json.dumps({'data': [record]}).encode()
            if target == '/v1/builds/mine/buildBetaDetail':
                detail = row('buildBetaDetails', 'detail', internalBuildState='IN_BETA_TESTING')
                return json.dumps({'data': detail}).encode()
            self.fail(target)

        receipt = {'upload': 'up', 'source': {'app': '42', 'build': '7', 'version': '1.0'}}
        with patch.object(client, 'vault_token', side_effect=next_token) as token, \
                patch.object(client, 'exchange', side_effect=fake_exchange), \
                patch.object(release.time, 'sleep'):
            self.assertEqual(release.processed_build(receipt), ('mine', False))
        self.assertEqual(len(polls), 43)
        self.assertEqual(token.call_count, len(auth_headers))
        self.assertGreater(token.call_count, 40)
        self.assertEqual(auth_headers, [f'Bearer {value}' for value in issued])
        self.assertEqual(len(set(issued)), len(issued))
        for value in issued:
            self.assertNotIn(value, self.out.getvalue())

    def test_standalone_api_caller_takes_its_token_from_the_vault(self):
        path = Path(__file__).with_name('asc-api.py')
        spec = importlib.util.spec_from_file_location('asc_api_tool', path)
        self.assertIsNotNone(spec)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with patch.object(module, 'vault_token', return_value='vault.issued.token') as vault:
            self.assertEqual(module.token(), 'vault.issued.token')
        vault.assert_called_once_with()

    def test_progress_tells_a_new_an_interrupted_and_an_uploaded_build_apart(self):
        def progress(app_rev=APP_REV, sdk_rev=SDK_REV):
            return release.progress(self.root, '42', '7', app_rev, sdk_rev)

        ledger = self.root / 'alfonso-builds.tsv'
        with patch.object(release, 'call', side_effect=AssertionError('progress reads only local files')):
            self.assertEqual(progress(), 'upload')
            ledger.write_text(release.HEADER + '\n' + '\t'.join(['7', '2026-01-01T00:00:00Z', APP_REV, SDK_REV]) + '\n')
            with self.assertRaisesRegex(AppleError, 'not by this way'):
                progress()
            ledger.write_text('unreadable')
            with self.assertRaisesRegex(AppleError, 'ledger'):
                progress()
            ledger.unlink()
            self.reserve_without_transfer()
            self.assertEqual(progress(), 'upload')
            for moved in [dict(app_rev='c' * 40), dict(sdk_rev='c' * 40)]:
                with self.assertRaisesRegex(AppleError, 'Check out exactly those two commits'):
                    progress(**moved)
            self.ready_to_finish()
            # The checkouts may have moved on once Apple has the file.
            self.assertEqual(progress(app_rev='c' * 40), 'finish')
            ledger.write_text(ledger.read_text().replace(SDK_REV, APP_REV))
            with self.assertRaisesRegex(AppleError, 'disagree'):
                progress()

    def discard(self, *, since=1_000, files=(), lingers=False, **attrs):
        """Run the stage after an export against one reservation, or none."""
        made = {'cfBundleShortVersionString': '1.0', 'cfBundleVersion': '7', 'platform': 'IOS', 'uploadedDate': None,
                'createdDate': '1970-01-01T00:17:00+00:00', 'state': {'state': 'AWAITING_UPLOAD'}, **attrs}
        rows = [] if attrs.get('none') else [row('buildUploads', 'up', **made)]

        def api(method, path, body=None):
            self.calls.append((method, path))
            if method == 'DELETE':
                if not lingers:
                    rows.clear()
                return {}
            return {'data': list(files) if path == CHILDREN else list(rows)}

        with patch.object(release, 'call', api), patch('time.sleep'), \
                patch.object(release.Path, 'home', return_value=self.root), \
                patch.object(release.sys, 'argv', ['test', 'discard-reservation', '42', '1.0', '7', str(since)]):
            release.main()

    def test_only_the_empty_reservation_of_this_export_is_removed(self):
        self.discard()
        self.assertEqual(self.writes(), [('DELETE', '/v1/buildUploads/up')])
        self.calls.clear()
        self.discard(none=True)
        self.assertEqual(self.writes(), [])
        for change in (dict(since=2_000), dict(files=[self.asset]), dict(uploadedDate='1970-01-01T00:18:00+00:00'),
                       dict(state={'state': 'PROCESSING'}), dict(cfBundleVersion='8')):
            with self.subTest(change), self.assertRaises(AppleError):
                self.discard(**change)
            self.assertEqual(self.writes(), [], change)
        with self.assertRaises(AppleError):
            self.discard(lingers=True)
        self.calls.clear()
        receipt = self.root / '.appstoreconnect' / 'upload-42-7.json'
        receipt.parent.mkdir()
        receipt.write_text('{}')
        with self.assertRaises(AppleError):
            self.discard()
        self.assertEqual(self.calls, [])

    def test_check_only_reads(self):
        def api(method, path, body=None):
            self.calls.append((method, path))
            if path.startswith('/v1/apps/42?'):
                return {'data': row('apps', '42', bundleId='io.cortexkit.alfonso')}
            if path.startswith('/v1/preReleaseVersions?'):
                return {'data': [row('preReleaseVersions', v, version=v) for v in ('1.10', '1.9')]}
            query = parse_qs(urlsplit(path).query)
            self.assertEqual(query, dict(BUILD_FILTERS, **{'filter[preReleaseVersion.version]': ['1.10']}))
            return {'data': [row('builds', 'b540', version='540'), row('builds', 'b99', version='99')]}

        with patch.object(release, 'call', api), patch.object(release.Path, 'home', return_value=self.root), \
                patch.object(release.sys, 'argv', ['test', 'check', '42']):
            release.main()
        self.assertTrue(self.calls)
        self.assertEqual(self.writes(), [])
        for shown in ('App 42 is the right one', 'Published versions: 1.9, 1.10',
                      'Highest build of version 1.10: 540. 541 is not taken'):
            self.assertIn(shown, self.out.getvalue())
        self.assertFalse((self.root / '.appstoreconnect').exists())

    def test_crash_reports_count_from_the_release_before(self):
        folder = self.root / '.appstoreconnect'
        folder.mkdir()
        (folder / 'alfonso-builds.tsv').write_text(''.join(line + '\n' for line in [
            release.HEADER, f'6\t2026-01-02T00:00:00Z\t{APP_REV}\t{SDK_REV}', f'7\t2026-01-05T00:00:00Z\t{APP_REV}\t{SDK_REV}']))

        def report(key, created):
            found = row('betaFeedbackCrashSubmissions', key, createdDate=created, osVersion='26.1',
                        deviceModel='iPhone17,1', comment='It\nclosed')
            return dict(found, relationships={'build': {'data': {'type': 'builds', 'id': 'b6'}}})

        reply = {'data': [report('new', '2026-01-03T10:20:30Z'), report('old', '2026-01-01T00:00:00Z')],
                 'included': [row('builds', 'b6', version='6')]}
        with patch.object(release, 'crash_reports', return_value=reply) as read, \
                patch.object(release.Path, 'home', return_value=self.root):
            for build in ('7', '6'):
                with patch.object(release.sys, 'argv', ['test', 'crashes', '42', build]):
                    release.main()
        read.assert_called_once_with('42', 50)
        shown = self.out.getvalue()
        self.assertIn('since build 6 was uploaded (2026-01-02T00:00:00Z): 1', shown)
        self.assertIn('2026-01-03 10:20Z  build 6  iOS 26.1  iPhone17,1  "It closed"  id new', shown)
        self.assertNotIn('id old', shown)
        self.assertIn('no earlier release', shown)

    def test_same_number_different_build_does_not_count_as_installable(self):
        self.ready_to_finish()
        self.build['id'] = 'other'
        with self.assertRaisesRegex(AppleError, 'identity'):
            self.finish()
        self.assertEqual(self.writes(), [])
        self.assertNotIn('assignment confirmed', self.out.getvalue())

    def test_assignment_without_a_matching_readback_is_not_success(self):
        self.ready_to_finish()
        self.assignment_replies = [[]]
        with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
            self.finish()
        self.assertEqual(len(self.writes()), 1)
        self.assertNotIn('assignment confirmed', self.out.getvalue())

    def test_interrupted_assignment_only_reads_even_after_restart(self):
        self.ready_to_finish()
        self.assignment_replies = [InterruptedRequest('lost')]
        with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
            self.finish()
        self.assertEqual(len(self.writes()), 1)
        self.calls.clear()
        with self.assertRaisesRegex(AppleError, 'Could not confirm tester'):
            self.finish()
        self.members = [self.tester]
        self.finish()
        self.assertEqual(self.writes(), [])
        self.assertIn('assignment confirmed', self.out.getvalue())

    def test_expiration_between_post_and_readback_is_not_success(self):
        self.ready_to_finish()
        self.assignment_replies = [[self.tester]]
        with self.assertRaisesRegex(AppleError, 'expiration'):
            self.finish(lambda _: self.build['attributes'].update(expired=True))
        self.assertEqual(len(self.writes()), 1)
        self.assertNotIn('assignment confirmed', self.out.getvalue())

    def test_never_declare_or_assign_during_compliance_review(self):
        self.ready_to_finish()
        for self.beta in ('IN_EXPORT_COMPLIANCE_REVIEW', 'MISSING_EXPORT_COMPLIANCE', 'EXPIRED', 'UNKNOWN'):
            with self.subTest(state=self.beta), self.assertRaisesRegex(AppleError, 'not available'):
                self.finish()
        self.assertEqual(self.writes(), [])

    def test_valid_receipt_requires_its_own_ledger_line(self):
        self.ready_to_finish()
        ledger = self.root / 'alfonso-builds.tsv'
        ledger.write_text(ledger.read_text().replace(SDK_REV, APP_REV))
        with self.assertRaisesRegex(AppleError, 'ledger'):
            self.finish()
        self.assertEqual(self.calls, [])

    def test_release_wrapper_runs_signing_checks_before_upload_and_finish(self):
        script = Path(__file__).with_name('testflight-release.sh').read_text()
        order = ['ASC_RELEASE" progress', 'ASC_RELEASE" preflight', 'if ! git push', 'CURRENT_PROJECT_VERSION=',
                 'ASC_RELEASE" version', 'XCODEBUILD" -exportArchive', 'ASC_RELEASE" discard-reservation',
                 'VERIFIED_DIGEST=$(', 'if ext_groups != required_notification_groups:',
                 'if share_keychain != required_share_groups:', 'print(hashlib.sha256(signed_bytes)',
                 'ASC_RELEASE" submit', '"$VERIFIED_DIGEST"', '==> uploaded', 'finish_release\n']
        places = [script.rindex(fragment) for fragment in order]
        self.assertEqual(places, sorted(places))
        for name in ['testflight-release.sh', 'asc_release.py', 'asc_upload.py', 'asc_client.py']:
            entry = Path(__file__).with_name(name).read_text()
            for old in ['.p8', 'token.mjs', "'node'", 'altool', 'ASC_KEY_PATH', 'load_pem_private_key', 'asc_api.token()',
                        'testflight-finish.sh', 'testflight-crashes.py']:
                self.assertNotIn(old, entry)


class ProgramCheck(unittest.TestCase):
    def test_the_real_stages_refuse_to_run_inside_a_fixture(self):
        # The fixture variable is always set here, so this never reaches the vault or Apple.
        program = Path(__file__).with_name('asc_release.py')
        self.assertTrue(os.access(program, os.X_OK))
        for value in ('', '/nonexistent'):
            env = {'PATH': os.environ['PATH'], 'PYTHONDONTWRITEBYTECODE': '1', 'HOME': '/nonexistent',
                   'ALFONSO_OFFLINE_FIXTURE': value}
            result = subprocess.run([sys.executable, str(program), 'nothing', '42'], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('do not run in an offline fixture', result.stderr)


TOKEN = 'synthetic-header.synthetic_claims.synthetic-signature'

# Stands in for codesign and for the uploader's program: it notes its
# arguments, then does what the test put after the marker line.
STAND_IN = f"""#!{sys.executable}
import json, os, sys, time
with open({{log!r}}, 'a') as out:
    out.write(json.dumps(sys.argv) + '\\n')
{{body}}
"""


class UploaderCheck(unittest.TestCase):
    """asc_client against stand-ins for codesign and the installed uploader."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / 'home'
        self.app = self.home / client.UPLOADER
        self.program = self.app / 'Contents' / 'MacOS' / 'AlfonsoUploader'
        self.program.parent.mkdir(parents=True)
        self.stand_in(self.program, f'os.write(int(sys.argv[2]), {TOKEN.encode()!r})')
        self.codesign = self.root / 'codesign'
        self.stand_in(self.codesign, 'sys.exit(0)')
        for guard in (patch('asc_client.http.client.HTTPSConnection', side_effect=AssertionError('real network')),
                      patch.object(client, 'home_folder', return_value=self.home),
                      patch.object(client, 'CODESIGN', str(self.codesign)),
                      patch.object(client, '_verified', set())):
            guard.__enter__()
            self.addCleanup(guard.__exit__, None, None, None)

    def stand_in(self, path, body):
        path.write_text(STAND_IN.format(log=str(path.with_name(path.name + '.log') if path.parent == self.root
                                                else self.root / 'program.log'), body=body))
        path.chmod(0o755)

    def runs(self, name):
        log = self.root / f'{name}.log'
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def refuse(self, message, timeout=30):
        with self.assertRaisesRegex(NotSent, message) as failure:
            client.vault_token(timeout=timeout)
        self.assertNotIn('synthetic', str(failure.exception))

    def test_program_is_verified_once_and_run_for_every_token(self):
        self.assertEqual([client.vault_token(), client.vault_token()], [TOKEN, TOKEN])
        self.assertEqual(self.runs('codesign'), [[str(self.codesign), '--verify', '--strict', '-R',
                                                  '=' + client.REQUIREMENT, str(self.app)]])
        runs = self.runs('program')
        self.assertEqual([run[:2] for run in runs], [[str(self.program), 'token']] * 2)
        self.assertTrue(all(len(run) == 3 and int(run[2]) >= 3 for run in runs))

    def test_requirement_names_the_identifier_apple_and_the_team(self):
        self.assertEqual(client.REQUIREMENT, 'identifier "io.cortexkit.alfonso.release-uploader" and '
                         'anchor apple generic and certificate leaf[subject.OU] = "5R5846NBPW"')

    def test_home_comes_from_the_user_database(self):
        script = 'import asc_client; print(asc_client.home_folder())'
        env = {'HOME': '/private/tmp/elsewhere', 'PYTHONPATH': str(Path(__file__).parent), 'PYTHONDONTWRITEBYTECODE': '1'}
        found = subprocess.run([sys.executable, '-c', script], env=env, capture_output=True, text=True, check=True)
        self.assertEqual(found.stdout.strip(), pwd.getpwuid(os.geteuid()).pw_dir)

    def test_nothing_runs_when_the_uploader_is_not_installed(self):
        shutil.rmtree(self.app)
        self.refuse('not installed')
        self.assertEqual(self.runs('codesign') + self.runs('program'), [])

    def test_a_refused_signature_never_runs_the_program(self):
        # codesign exits with 1 for an unsigned or changed app, and with 3 for
        # a valid signature of another team or identifier.
        for status in (1, 3):
            with self.subTest(status=status):
                self.stand_in(self.codesign, f'sys.exit({status})')
                self.refuse('expected signature')
                self.refuse('expected signature')
        self.assertEqual(len(self.runs('codesign')), 4)
        self.assertEqual(self.runs('program'), [])

    def test_real_codesign_refuses_an_unsigned_app(self):
        with patch.object(client, 'CODESIGN', '/usr/bin/codesign'):
            self.refuse('expected signature')
        self.assertEqual(self.runs('program'), [])

    def test_symbolic_links_are_refused_before_the_signature(self):
        for linked in (self.program, self.program.parent, self.app, self.app.parent):
            with self.subTest(linked=linked.name):
                moved = self.root / 'moved'
                linked.rename(moved)
                linked.symlink_to(moved)
                self.refuse('not a plain app folder')
                linked.unlink()
                moved.rename(linked)
        self.assertEqual(self.runs('codesign') + self.runs('program'), [])
        self.assertEqual(client.vault_token(), TOKEN)

    def test_a_codesign_that_hangs_or_is_missing_stops_the_request(self):
        self.stand_in(self.codesign, 'time.sleep(60)')
        self.refuse('Could not check', timeout=0.5)
        with patch.object(client, 'CODESIGN', '/dev/null'):
            self.refuse('Could not check')
        self.assertEqual(self.runs('program'), [])

    def test_a_failed_program_gives_no_token_even_if_it_wrote_one(self):
        self.stand_in(self.program, f'os.write(int(sys.argv[2]), {TOKEN.encode()!r}); sys.exit(1)')
        self.refuse('usable')

    def test_malformed_output_is_not_a_token(self):
        longest = b'a.b.' + b'c' * 4092
        self.stand_in(self.program, f'os.write(int(sys.argv[2]), {longest!r})')
        self.assertEqual(client.vault_token(), longest.decode())
        for output in (b'', b'one', b'one.two', b'one.two.three.four', b'one..three', b'one.two.three\n',
                       b' one.two.three', b'one.two.thr\xc3\xa9e', longest + b'c', longest * 3):
            with self.subTest(length=len(output)):
                self.stand_in(self.program, f'os.write(int(sys.argv[2]), {output!r})')
                self.refuse('usable')

    def test_a_program_that_hangs_is_stopped(self):
        for body in ('time.sleep(60)',
                     f'os.write(int(sys.argv[2]), {TOKEN.encode()!r}); time.sleep(60)',
                     # More than the pipe holds, so the write itself never ends.
                     "os.write(int(sys.argv[2]), b'a' * 1000000)"):
            with self.subTest(body=body[:20]):
                self.stand_in(self.program, body)
                started = time.monotonic()
                self.refuse('Could not start or complete', timeout=1)
                self.assertLess(time.monotonic() - started, 10)

    def test_a_program_that_cannot_start_is_not_replaced(self):
        self.program.chmod(0o644)
        self.refuse('Could not start or complete')

    def test_the_program_gets_no_way_to_print(self):
        self.stand_in(self.program, "print('shown'); print('shown', file=sys.stderr); "
                      f'os.write(int(sys.argv[2]), {TOKEN.encode()!r})')
        script = ('import sys; from pathlib import Path; import asc_client as client; '
                  'client.home_folder = lambda: Path(sys.argv[1]); client.CODESIGN = sys.argv[2]; '
                  'raise SystemExit(client.vault_token() != sys.argv[3])')
        env = dict(os.environ, PYTHONPATH=str(Path(__file__).parent), PYTHONDONTWRITEBYTECODE='1')
        result = subprocess.run([sys.executable, '-c', script, str(self.home), str(self.codesign), TOKEN],
                                env=env, capture_output=True)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b'', b''))


if __name__ == '__main__':
    unittest.main()
