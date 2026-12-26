"""One signed iOS archive, one Apple build reservation, even across a restart.

App Store Connect OpenAPI 4.6.1: BuildUpload, BuildUploadFile and
DeliveryFileUploadOperation. See WWDC25 session 324, starting at 6:50.

Before each create request and the final commit, the receipt records that the
request is about to be sent. When the outcome of one of those requests is
unknown, it is never sent again: a later run only reads, and stops for manual
inspection when the read cannot prove what happened. Data transfers are not
recorded. An interrupted transfer of a part may be sent again, but only with
the same verified bytes and before the commit.
"""

import datetime
import hashlib
import json
import os
import re
import tempfile
import time
from pathlib import Path
from typing import TypedDict
from urllib.parse import parse_qs, urlencode, urlsplit

from asc_client import AppleError, InterruptedRequest, Refused, put_part

# Apple answered these without acting on the request, so it can be sent again.
# Any other failure, 409 included, may hide a write that landed.
DEFINITE_REFUSALS = (400, 401, 403, 422)
# The only reservation and file state that may receive a new write.
WRITABLE = 'AWAITING_UPLOAD'


class Receipt(TypedDict, total=False):
    source: dict
    checksum: str  # lowercase MD5 hex of the IPA, as sent with the commit
    upload_requested: bool
    upload: str
    file_requested: bool
    file: str
    submitted: bool
    submitted_at: str  # UTC time just before the first commit request
    confirmed: bool  # Apple reported this exact file COMPLETE under this reservation


def resource_id(value) -> str:
    if not isinstance(value, str) or not re.fullmatch(r'[A-Za-z0-9_-]+', value):
        raise AppleError('Missing or invalid App Store Connect resource ID')
    return value


def identifier(record, kind, expected=None) -> str:
    value = resource_id(record.get('id'))
    if record.get('type') != kind or (expected is not None and value != expected):
        raise AppleError(f'Unexpected {kind} identity')
    return value


def not_sent(error) -> bool:
    """True only when the request certainly had no effect at Apple.

    A lost reply, a timeout or an unexpected answer may hide a request that
    landed, so those count as unknown.
    """
    if getattr(error, 'proved_not_sent', False) is True:
        return True
    return isinstance(error, Refused) and error.status in DEFINITE_REFUSALS


def build_number(value) -> list:
    if not isinstance(value, str) or not re.fullmatch(r'[0-9]+(\.[0-9]+)*', value):
        raise AppleError('Unreadable build number')
    return [int(part) for part in value.split('.')]


def not_below(existing, mine) -> bool:
    # Apple treats 7 and 7.0 as the same build number.
    width = max(len(existing), len(mine))
    return existing + [0] * (width - len(existing)) >= mine + [0] * (width - len(mine))


API_HOST = 'api.appstoreconnect.apple.com'
BUILDS_PATH = '/v1/builds'
# 50 pages of 200 builds. Far more than one version needs, and it stops a
# misbehaving list from looping forever.
MAX_BUILD_PAGES = 50


def next_cursor(link, params) -> str:
    """The cursor from Apple's next link for this exact build list.

    The link must point at the build list on the API host and repeat our own
    filters. Only its cursor is used: the request is rebuilt on our fixed path
    with our own filters, so a link can never widen or redirect the query.
    """
    if not isinstance(link, str):
        raise AppleError('Unreadable next page of builds')
    url = urlsplit(link)
    try:
        port = url.port
    except ValueError:
        port = -1
    if (url.scheme != 'https' or url.hostname != API_HOST or port is not None or url.username is not None
            or url.password is not None or url.path != BUILDS_PATH or url.fragment):
        raise AppleError('Unexpected next page of builds')
    query = parse_qs(url.query, keep_blank_values=True) if url.query else {}
    cursor = query.pop('cursor', [])
    if len(cursor) != 1 or not re.fullmatch(r'[A-Za-z0-9._~=-]{1,1024}', cursor[0]):
        raise AppleError('Missing or invalid cursor for the next page of builds')
    if query != {key: [str(value)] for key, value in params.items()}:
        raise AppleError('The next page of builds is for another list')
    return cursor[0]


def check_build_number(api, source):
    """Stop before a write when this version already has this build number or a later one.

    Only builds of the same marketing version count. The most recent upload of
    another version says nothing about which numbers this version can take.
    Every page of the version's builds is read.
    """
    params = {'filter[app]': source['app'], 'filter[preReleaseVersion.version]': source['version'],
              'filter[preReleaseVersion.platform]': 'IOS', 'sort': '-uploadedDate', 'limit': 200}
    mine = build_number(source['build'])
    seen = set()
    cursor = None
    for _ in range(MAX_BUILD_PAGES):
        query = dict(params, cursor=cursor) if cursor is not None else params
        reply = api('GET', BUILDS_PATH + '?' + urlencode(query))
        for row in reply['data']:
            identifier(row, 'builds')
            if not_below(build_number(row['attributes']['version']), mine):
                raise AppleError(f'Version {source["version"]} already has build {source["build"]} or a later one. '
                                 'Raise CURRENT_PROJECT_VERSION.')
        link = reply.get('links', {}).get('next')
        if not link:
            return
        cursor = next_cursor(link, params)
        if cursor in seen:
            raise AppleError('Apple repeated a page of builds')
        seen.add(cursor)
    raise AppleError('Too many builds of this version to verify the build number')

def parts(operations, size):
    """Validate the entire plan before sending the first byte."""
    if not isinstance(operations, list) or not operations:
        raise AppleError('Apple supplied no upload instructions')
    for op in operations:
        if not isinstance(op, dict) or type(op.get('offset')) is not int or type(op.get('length')) is not int:
            raise AppleError('Invalid upload range')
    result = []
    offset = 0
    for op in sorted(operations, key=lambda x: x['offset']):
        if op['offset'] != offset or op['length'] <= 0 or op['length'] > size - offset:
            raise AppleError('Incomplete or overlapping upload ranges')
        url = urlsplit(op.get('url', ''))
        if (op.get('method') != 'PUT' or url.scheme != 'https' or not url.hostname
                or url.username is not None or url.fragment or url.port not in (None, 443)):
            raise AppleError('Unexpected upload destination')
        headers = {}
        for header in op.get('requestHeaders') or []:
            key, value = header['name'].lower(), header['value']
            if (not re.fullmatch(r'[a-z0-9-]+', key) or key in headers
                    or key in ('host', 'transfer-encoding', 'connection', 'cookie', 'proxy-authorization')
                    or not isinstance(value, str) or '\r' in value or '\n' in value
                    # The upload service never needs an API token; do not pass one on.
                    or (key == 'authorization' and re.match(r'\s*bearer\b', value, re.IGNORECASE))):
                raise AppleError('Invalid upload header')
            headers[key] = value
        if headers.setdefault('content-length', str(op['length'])) != str(op['length']):
            raise AppleError('Incorrect upload length')
        end = offset + op['length']
        result.append((url, headers, offset, end))
        offset = end
    if offset != size:
        raise AppleError('Upload instructions omit the end of the file')
    return result


def save(path, state: Receipt):
    # Keep only source identifiers and receipts. Apple's part URLs and headers
    # expire; read fresh instructions from the existing reservation on resume.
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as f:
        json.dump(state, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)


def one(reply, description):
    rows = reply['data']
    if len(rows) != 1 or reply.get('links', {}).get('next'):
        raise AppleError(f'Cannot identify the reserved {description}. Check the upload in App Store Connect.')
    return rows[0]


def listed(reply, key, description):
    """The single record with this ID in a list Apple returned for its owner."""
    rows = [r for r in reply['data'] if isinstance(r, dict) and r.get('id') == key]
    if len(rows) != 1:
        raise AppleError(f'Cannot find the reserved {description} where Apple lists it. '
                         'Inspect it in App Store Connect before another release.')
    return rows[0]


def expected_build(source):
    return {'cfBundleVersion': source['build'], 'cfBundleShortVersionString': source['version'], 'platform': 'IOS'}


def expected_file(source):
    return {'fileName': source['name'], 'fileSize': source['size'], 'assetType': 'ASSET', 'uti': 'com.apple.ipa'}


def reservation_state(record, build, uid) -> str:
    """Check a reservation record against the archive and return its state."""
    identifier(record, 'buildUploads', uid)
    attrs = record['attributes']
    if any(attrs.get(k) != v for k, v in build.items()):
        raise AppleError('The reserved build does not match the archive')
    state = attrs['state']['state']
    if state == 'FAILED':
        raise AppleError('Apple rejected this build. Inspect its processing report.')
    if state not in (WRITABLE, 'PROCESSING', 'COMPLETE'):
        raise AppleError('The reservation is in an unexpected state. Inspect it in App Store Connect.')
    return state


def recorded_md5(attrs):
    """Apple's MD5 of the whole file in lowercase, or None before Apple reports one."""
    sums = attrs.get('sourceFileChecksums')
    if sums is None:
        return None
    if not isinstance(sums, dict):
        raise AppleError('Apple reported an unreadable file checksum')
    # Other members, such as a composite checksum, are not this file's MD5.
    entry = sums.get('file')
    if entry is None:
        return None
    if (not isinstance(entry, dict) or not isinstance(entry.get('hash'), str)
            or not isinstance(entry.get('algorithm'), str) or entry['algorithm'].upper() != 'MD5'):
        raise AppleError('Apple reported an unreadable file checksum')
    return entry['hash'].lower()


def reserve(api, path, source, checksum, before_write) -> tuple[Receipt, str, dict, bool]:
    """Find or create this archive's reservation and its file.

    Returns the receipt, the reservation's state, the file record, and whether
    that record was read through the reservation's own file list.
    """
    app_id = source['app']
    build = expected_build(source)
    file = expected_file(source)
    # The app's own filtered list proves that the reservation belongs to this app and build.
    query = urlencode({**{f'filter[{k}]': v for k, v in build.items()}, 'limit': 200})
    lookup = f'/v1/apps/{app_id}/buildUploads?{query}'
    state: Receipt
    if path.exists():
        state = json.loads(path.read_text())
        if (not isinstance(state, dict) or state.get('source') != source
                or str(state.get('checksum', checksum)).lower() != checksum):
            raise AppleError('The export or source revisions changed. Do not resume with another archive.')
        if 'upload' not in state and state.get('upload_requested') is not False:
            # The create request may have landed although its reply was lost. A
            # reservation with the same numbers could belong to another run, so
            # never adopt one from its numbers alone, and never create another.
            raise AppleError(f'Apple may hold a reservation for build {source["build"]} of version '
                             f'{source["version"]} whose reply never arrived. Nothing more was sent. Inspect the '
                             "app's build uploads in App Store Connect, then raise CURRENT_PROJECT_VERSION "
                             'to release again.')
        state['checksum'] = checksum
    else:
        state = {'source': source}
    if 'upload' in state:
        uid = resource_id(state['upload'])
        reserved = reservation_state(listed(api('GET', lookup), uid, 'build'), build, uid)
    else:
        if api('GET', lookup)['data'] != []:
            raise AppleError('This build already exists without a local receipt. Do not submit it again.')
        before_write()
        state['checksum'] = checksum
        state['upload_requested'] = True
        save(path, state)
        try:
            created = api('POST', '/v1/buildUploads', {'data': {
                'type': 'buildUploads', 'attributes': build,
                'relationships': {'app': {'data': {'type': 'apps', 'id': app_id}}},
            }})['data']
        except AppleError as error:
            if not_sent(error):
                state['upload_requested'] = False
                save(path, state)
            raise
        uid = identifier(created, 'buildUploads')
        state['upload'] = uid
        save(path, state)
        if reservation_state(created, build, uid) != WRITABLE:
            raise AppleError('Apple created the reservation in an unexpected state. Inspect it in App Store Connect.')
        reserved = reservation_state(listed(api('GET', lookup), uid, 'build'), build, uid)
    children = f'/v1/buildUploads/{uid}/buildUploadFiles'
    if 'file' in state:
        fid = resource_id(state['file'])
        return state, reserved, listed(api('GET', children), fid, 'file'), True
    if state.get('file_requested'):
        # The create request may have landed although its reply was lost. Look
        # only under this exact reservation, and accept only its single file.
        asset, linked = one(api('GET', children), 'file'), True
    else:
        if reserved != WRITABLE:
            raise AppleError('Apple no longer accepts a file for this reservation. Inspect it in App Store Connect.')
        before_write()
        state['file_requested'] = True
        save(path, state)
        try:
            asset = api('POST', '/v1/buildUploadFiles', {'data': {
                'type': 'buildUploadFiles', 'attributes': file,
                'relationships': {'buildUpload': {'data': {'type': 'buildUploads', 'id': uid}}},
            }})['data']
        except AppleError as error:
            if not_sent(error):
                state['file_requested'] = False
                save(path, state)
            raise
        linked = False
    fid = identifier(asset, 'buildUploadFiles')
    if any(asset['attributes'].get(k) != v for k, v in file.items()):
        raise AppleError('The reserved file does not match the export')
    state['file'] = fid
    save(path, state)
    return state, reserved, asset, linked


def upload(api, ipa: Path, receipt: Path, app, version, build, app_commit, sdk_commit, verified_digest,
           *, send=put_part, sleep=time.sleep):
    # Hash and send the same immutable bytes; a second export may replace the
    # path while the network transfer is underway.
    data = ipa.read_bytes()
    if not data or not app.isdecimal() or not build.isdecimal() or not version:
        raise AppleError('Missing archive or version information')
    if hashlib.sha256(data).hexdigest() != verified_digest:
        raise AppleError('The export changed after entitlement verification')
    source = dict(app=app, version=version, build=build, app_commit=app_commit,
                  sdk_commit=sdk_commit, name=ipa.name, size=len(data), sha256=verified_digest)
    # Apple checks an MD5 of the complete IPA on commit. SHA-256 above is
    # our independent check that a resumed transfer has exactly the same bytes.
    checksum = hashlib.md5(data, usedforsecurity=False).hexdigest()
    checked = []

    def before_write():
        # Once per run, before the first request that could change anything at Apple.
        if not checked:
            check_build_number(api, source)
            checked.append(True)

    state, reserved, asset, linked = reserve(api, receipt, source, checksum, before_write)
    uid = resource_id(state.get('upload'))
    fid = resource_id(state.get('file'))
    file = expected_file(source)
    path = '/v1/buildUploadFiles/' + fid

    def status(row):
        identifier(row, 'buildUploadFiles', fid)
        attrs = row['attributes']
        if any(attrs.get(k) != v for k, v in file.items()):
            raise AppleError('The reserved file does not match the export')
        result = attrs['assetDeliveryState']['state']
        if result == 'FAILED':
            raise AppleError('Apple rejected the uploaded file')
        if result not in (WRITABLE, 'UPLOAD_COMPLETE', 'COMPLETE'):
            raise AppleError('The reserved file is in an unexpected state. Inspect it in App Store Connect.')
        recorded = recorded_md5(attrs)
        if recorded is not None and recorded != checksum:
            raise AppleError('Apple reported a different file checksum')
        if result != WRITABLE and (not state.get('submitted') or recorded != checksum):
            raise AppleError('Cannot verify the uploaded file against this release')
        return result

    def reread():
        # Through the reservation's own file list, which proves the file belongs to it.
        return listed(api('GET', f'/v1/buildUploads/{uid}/buildUploadFiles'), fid, 'file')

    if status(asset) == WRITABLE and not state.get('submitted'):
        if reserved != WRITABLE:
            raise AppleError('Apple no longer accepts this file, and it was never committed. '
                             'Inspect the reservation in App Store Connect.')
        plan = parts(asset['attributes']['uploadOperations'], len(data))
        before_write()
        for i, (url, headers, start, end) in enumerate(plan, 1):
            for attempt in range(3):
                try:
                    send(url, headers, memoryview(data)[start:end])
                    break
                except InterruptedRequest:
                    if attempt == 2:
                        raise
                    sleep(2 ** attempt)
            print(f'Uploaded part {i}/{len(plan)} ({end}/{len(data)} bytes)', flush=True)
        state['submitted'] = True
        state.setdefault('submitted_at', datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
        save(receipt, state)
        try:
            asset, linked = api('PATCH', path, {'data': {
                'id': fid, 'type': 'buildUploadFiles',
                'attributes': {'uploaded': True, 'sourceFileChecksums': {'file': {'algorithm': 'MD5', 'hash': checksum}}},
            }})['data'], False
        except AppleError as error:
            if not not_sent(error):
                # The commit may have landed. It is never sent again, not even
                # by a later run; only reads can settle what happened.
                asset, linked = reread(), True
            else:
                # Apple certainly did not commit, so a later run may send the
                # bytes and the commit again.
                state['submitted'] = False
                state.pop('submitted_at', None)
                save(receipt, state)
                raise
    for attempt in range(13):
        current = status(asset)
        if current == 'COMPLETE' and not linked:
            asset, linked = reread(), True
            current = status(asset)
        if current == 'COMPLETE':
            state['confirmed'] = True
            save(receipt, state)
            return uid
        if attempt == 12:
            break
        sleep(10)
        asset, linked = reread(), True
    raise AppleError(f'Apple has not confirmed build {build} of version {version} after its commit. '
                     'Do not upload it again: the commit is never sent twice. Inspect the build upload in '
                     'App Store Connect and run the release again to recheck, or raise CURRENT_PROJECT_VERSION '
                     'if the build never arrives.')
