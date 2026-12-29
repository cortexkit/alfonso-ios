#!/usr/bin/env python3
"""The App Store Connect stages of a TestFlight release.

scripts/testflight-release.sh runs these one at a time and keeps the archive,
signing and entitlement checks to itself. That script also decides the order:
running a stage by hand skips the checks before it.
"""

import datetime
import fcntl
import json
import os
import re
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import urlencode

from asc_client import AppleError, InterruptedRequest, NotSent, Refused, call, crash_reports, run
from asc_upload import (WRITABLE, build_number, check_build_number, expected_build, identifier, not_sent,
                        reservation_state, resource_id, upload)


def components(value):
    return tuple(int(part) for part in value.split('.'))


def published_versions(app):
    # preReleaseVersions carries the MARKETING version strings, which is what
    # TestFlight groups by. The builds endpoint also has a field called
    # "version", but it holds the build NUMBER.
    query = urlencode({'filter[app]': app, 'limit': 200})
    versions = call('GET', '/v1/preReleaseVersions?' + query)
    if versions.get('links', {}).get('next'):
        raise AppleError('Too many release versions to verify the highest version')
    return sorted((row['attributes']['version'] for row in versions['data']), key=components)


def version_check(app, archived):
    published = published_versions(app)
    if published and components(published[-1]) > components(archived):
        raise AppleError(f'Version {archived} sorts below {published[-1]}, already on TestFlight. The build would '
                         "upload, then sit under an older heading in the tester's app. Raise MARKETING_VERSION.")
    print(f'==> version {archived} (highest published: {published[-1] if published else "none"})')


HEADER = 'build\tuploaded_at\tapp_commit\tsdk_commit'


def atomic_write(path, text):
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as out:
        out.write(text)
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, path)


def ledger_rows(path):
    if not path.exists():
        return HEADER + '\n', {}
    text = path.read_text()
    lines = text.splitlines()
    if not lines or not text.endswith('\n') or lines[0] not in (HEADER, HEADER + '\tnote'):
        raise AppleError('Incomplete release ledger. Inspect it before releasing.')
    rows = {}
    for line in lines[1:]:
        fields = line.split('\t')
        if (len(fields) not in (4, 5) or not fields[0].isdecimal() or fields[0] in rows
                or not all(re.fullmatch('[a-f0-9]{40}', value) for value in fields[2:4])):
            raise AppleError('Invalid or duplicate release ledger entry')
        datetime.datetime.fromisoformat(fields[1].replace('Z', '+00:00'))
        rows[fields[0]] = fields[1:4]
    return text, rows


def confirmed_receipt(directory, app, build):
    path = directory / f'upload-{app}-{build}.json'
    receipt = json.loads(path.read_text()) if path.exists() else None
    if not isinstance(receipt, dict) or receipt.get('confirmed') is not True or receipt.get('submitted') is not True:
        raise AppleError('No confirmed upload receipt for this build. Do not assign by build number alone.')
    source = receipt['source']
    if (source['app'] != app or source['build'] != build or not source['version']
            or not re.fullmatch('[a-f0-9]{64}', source['sha256'])
            or not re.fullmatch('[a-f0-9]{32}', receipt['checksum'])
            or not all(re.fullmatch('[a-f0-9]{40}', source[k]) for k in ('app_commit', 'sdk_commit'))):
        raise AppleError('The upload receipt does not match this release')
    resource_id(receipt['upload'])
    resource_id(receipt['file'])
    stamp = receipt['submitted_at']
    if not stamp.endswith('Z'):
        raise AppleError('Expected a UTC commit time')
    datetime.datetime.fromisoformat(stamp.replace('Z', '+00:00'))
    return receipt, [stamp, source['app_commit'], source['sdk_commit']]


def progress(directory, app, build, app_commit, sdk_commit):
    """'upload' while this build number still needs its upload, 'finish' once Apple confirmed it.

    Reads only local files, so a number that cannot be used stops the release
    before it leaves a tag or spends an archive.
    """
    recorded = ledger_rows(directory / 'alfonso-builds.tsv')[1].get(build)
    receipt = directory / f'upload-{app}-{build}.json'
    if recorded is not None:
        if not receipt.exists():
            raise AppleError(f'Build {build} is already recorded, and not by this way of releasing. Do not reuse it.')
        if confirmed_receipt(directory, app, build)[1] != recorded:
            raise AppleError(f'The ledger line and the upload receipt of build {build} disagree. Inspect both.')
        # What is left depends only on the receipt, so other work may have
        # moved the checkouts since the upload.
        return 'finish'
    if receipt.exists():
        source = json.loads(receipt.read_text())['source']
        if [source['app_commit'], source['sdk_commit']] != [app_commit, sdk_commit]:
            raise AppleError(f'The upload of build {build} was started from app {source["app_commit"]} and '
                             f'sdk {source["sdk_commit"]}. Check out exactly those two commits to resume it.')
    return 'upload'


def discard_export_reservation(directory, app, version, build, since):
    """Remove the empty reservation that Xcode's export made for this build.

    Xcode 27.3 reserves the build number while it exports, even when it only
    writes a file and isn't asked to manage the number. The upload refuses a
    reservation it didn't make, so this one goes first. Only a reservation made
    since this release's export began, and that nobody has put a file into, is
    removed; anything else is left for a person to look at.
    """
    if (directory / f'upload-{app}-{build}.json').exists():
        raise AppleError('This build has an upload receipt. Its reservation is not the export\'s.')
    expected = expected_build({'build': build, 'version': version})
    query = urlencode({**{f'filter[{k}]': v for k, v in expected.items()}, 'limit': 200})
    lookup = f'/v1/apps/{app}/buildUploads?{query}'
    rows = call('GET', lookup)['data']
    if rows == []:
        return
    if len(rows) != 1:
        raise AppleError(f'Apple lists {len(rows)} reservations for build {build}. Inspect them in App Store Connect.')
    uid = identifier(rows[0], 'buildUploads')
    attrs = rows[0]['attributes']
    made = datetime.datetime.fromisoformat(attrs['createdDate'].replace('Z', '+00:00')).timestamp()
    # Apple's clock and this one may differ a little.
    if (reservation_state(rows[0], expected, uid) != WRITABLE or attrs.get('uploadedDate') is not None
            or made < int(since) - 60 or call('GET', f'/v1/buildUploads/{uid}/buildUploadFiles')['data'] != []):
        raise AppleError(f'Apple holds a reservation for build {build} that this export did not make. '
                         'Inspect it in App Store Connect.')
    call('DELETE', f'/v1/buildUploads/{uid}')
    for _ in range(10):
        if call('GET', lookup)['data'] == []:
            return print(f'    removed the empty reservation Xcode made for build {build}')
        time.sleep(3)
    raise AppleError(f'Apple still lists the removed reservation of build {build}. Start the release again in a minute.')


def submit(directory, app, version, build, ipa, app_commit, sdk_commit, verified_digest):
    if not all(re.fullmatch('[a-f0-9]{40}', value) for value in (app_commit, sdk_commit)):
        raise AppleError('Expected exact app and SDK revisions')
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    ledger = directory / 'alfonso-builds.tsv'
    receipt = directory / f'upload-{app}-{build}.json'
    text, rows = ledger_rows(ledger)
    if build in rows:
        raise AppleError('This build number is already recorded. Do not reuse it.')
    uid = upload(call, Path(ipa), receipt, app, version, build, app_commit, sdk_commit, verified_digest)
    confirmed, fields = confirmed_receipt(directory, app, build)
    if (confirmed['upload'] != uid or fields[1:] != [app_commit, sdk_commit]
            or confirmed['source']['sha256'] != verified_digest or confirmed['source']['version'] != version):
        raise AppleError('The receipt and verified export disagree')
    # Keep the original file commit time, never a later reconciliation time:
    # it is also the starting point for the next release's crash report list.
    atomic_write(ledger, text + '\t'.join([build] + fields) + '\n')
    print(f'==> File confirmed for build {build}. Processing and tester assignment still pending.')


def attached_build(receipt):
    uid = resource_id(receipt['upload'])
    record = call('GET', f'/v1/buildUploads/{uid}?include=build')['data']
    identifier(record, 'buildUploads', uid)
    attrs = record['attributes']
    source = receipt['source']
    if (attrs['cfBundleVersion'] != source['build'] or attrs['platform'] != 'IOS'
            or attrs['cfBundleShortVersionString'] != source['version']):
        raise AppleError('The processed upload is for another build')
    state = attrs['state']['state']
    if state == 'COMPLETE':
        link = record.get('relationships', {}).get('build', {}).get('data')
        if link:
            return identifier(link, 'builds')
    elif state not in ('AWAITING_UPLOAD', 'PROCESSING'):
        raise AppleError('Apple did not process this upload')
    return None


def agrees_with_linkage(record, name, kind, expected):
    relationships = record.get('relationships', {})
    if not isinstance(relationships, dict):
        return False
    relationship = relationships.get(name, {})
    if not isinstance(relationship, dict):
        return False
    if 'data' not in relationship:
        return True  # The endpoint already scopes the resource to its parent.
    data = relationship['data']
    return isinstance(data, dict) and data.get('type') == kind and data.get('id') == expected


def exact_build_attributes(record, source, build_id):
    identifier(record, 'builds', build_id)
    attrs = record['attributes']
    if attrs['version'] != source['build'] or not agrees_with_linkage(record, 'app', 'apps', source['app']):
        raise AppleError('Wrong build number or app for the reserved build')
    return attrs


def require_unexpired(source, build_id, attrs):
    # VALID does not imply unexpired. Read only the reserved build while its
    # expiration field propagates, without changing its export declaration.
    for attempt in range(4):
        if attrs.get('expired') is not None:
            break
        if attempt:
            time.sleep(30)
        print(f'Waiting for build {source["build"]} expiration status', flush=True)
        record = call('GET', f'/v1/builds/{build_id}')['data']
        current = exact_build_attributes(record, source, build_id)
        if current['processingState'] != 'VALID':
            raise AppleError('Could not confirm expiration for the same processed build')
        declared = attrs.get('usesNonExemptEncryption')
        if declared is not None and current.get('usesNonExemptEncryption') is not declared:
            raise AppleError('Could not confirm the same export declaration during expiration check')
        attrs = current
    if attrs.get('expired') is True:
        raise AppleError('Build expiration confirmed; the reserved build has expired')
    if attrs.get('expired') is not False:
        raise AppleError('Build expiration status is unconfirmed')
    return attrs


def declare_exemption(source, build_id):
    """Answer Apple's export compliance question for the reserved build: no non-exempt encryption."""
    path = f'/v1/builds/{build_id}'
    record = None
    refusal = ''
    try:
        record = call('PATCH', path, {'data': {'type': 'builds', 'id': build_id,
                                               'attributes': {'usesNonExemptEncryption': False}}}).get('data')
    except Refused as error:
        refusal = f'. Apple refused the answer (HTTP {error.status})'
    except InterruptedRequest:
        pass  # The answer may still have been recorded. The read below settles it.
    if not record or exact_build_attributes(record, source, build_id).get('usesNonExemptEncryption') is not False:
        record = call('GET', path)['data']
    attrs = exact_build_attributes(record, source, build_id)
    if attrs.get('usesNonExemptEncryption') is not False:
        raise AppleError('Could not confirm export compliance for the reserved build' + refusal)
    require_unexpired(source, build_id, attrs)
    print('Declared export compliance', flush=True)


class Undeclared(AppleError):
    """Apple has no answer to its export compliance question for this build."""


def beta_state(source, build_id, declared):
    """The internal testing state, or None while Apple is still working on it.

    `declared` says that this run answered the export compliance question. Other
    endpoints can keep showing the time before that answer for a while.
    """
    # Never substitute the newest build. A different version can even have the same number.
    query = urlencode({'filter[app]': source['app'], 'filter[id]': build_id,
                       'filter[preReleaseVersion.version]': source['version'],
                       'filter[preReleaseVersion.platform]': 'IOS', 'limit': 2})
    response = call('GET', '/v1/builds?' + query)
    if response.get('links', {}).get('next'):
        raise AppleError('Ambiguous build identity')
    rows = response['data']
    if not rows:
        return None
    if len(rows) != 1:
        raise AppleError('Ambiguous build identity')
    attrs = exact_build_attributes(rows[0], source, build_id)
    if attrs.get('expired') is True:
        raise AppleError('Build expiration confirmed; the reserved build has expired')
    if attrs['processingState'] == 'PROCESSING':
        return None
    if attrs['processingState'] != 'VALID':
        raise AppleError('The expected build did not pass Apple processing')
    attrs = require_unexpired(source, build_id, attrs)
    answer = attrs.get('usesNonExemptEncryption')
    if answer is None:
        if declared:
            return None
        raise Undeclared('No export encryption declaration on file')
    if type(answer) is not bool:
        raise AppleError('No valid export encryption declaration on file')
    detail = call('GET', f'/v1/builds/{build_id}/buildBetaDetail')['data']
    identifier(detail, 'buildBetaDetails')
    if not agrees_with_linkage(detail, 'build', 'builds', build_id):
        raise AppleError('The internal testing detail belongs to another build')
    state = detail['attributes']['internalBuildState']
    if state == 'PROCESSING' or (state == 'MISSING_EXPORT_COMPLIANCE' and declared):
        return None
    if state not in ('READY_FOR_BETA_TESTING', 'IN_BETA_TESTING'):
        raise AppleError('Internal testing is not available. Check the build in App Store Connect.')
    return state


def processed_build(receipt):
    """The reserved build's ID once it can be tested, and whether this run declared its export compliance."""
    source = receipt['source']
    deadline = time.monotonic() + 30 * 60
    attached = None
    declared = False
    while True:
        try:
            attached = attached or attached_build(receipt)
            if attached and beta_state(source, attached, declared):
                return attached, declared
        except (InterruptedRequest, NotSent) as error:
            # Only reads happen here, so asking again is safe. The upload is complete, and one lost
            # answer in half an hour of asking must not end the release.
            print(f'{error}. Asking again.', flush=True)
        except Undeclared:
            # Only when Apple has no answer on record, and only once per run.
            declare_exemption(source, attached)
            declared = True
            continue
        if time.monotonic() >= deadline:
            raise AppleError('Expected build not ready after 30 minutes. Check App Store Connect.')
        print('Waiting for the reserved build to finish processing', flush=True)
        time.sleep(30)


def assigned(path, tester):
    response = call('GET', path + '/individualTesters?limit=200')
    if any(identifier(t, 'betaTesters') == tester for t in response['data']):
        return True
    if response.get('links', {}).get('next'):
        raise AppleError('Only part of the tester list is available')
    return False


def has_internal_access(source, build_id, tester):
    # The group check is read-only and optional, so it may not hold up the release for long. A check that ran out of
    # time reads as "no access", and the assignment that then follows is refused by Apple for a tester of such a group.
    deadline = time.monotonic() + 60

    def get(path):
        if time.monotonic() >= deadline:
            return []
        try:
            response = call('GET', path, deadline=deadline)
        except AppleError:
            return []
        rows = response.get('data')
        return rows[:200] if isinstance(rows, list) and 'errors' not in response else []

    def matches(record, kind, expected):
        return isinstance(record, dict) and record.get('type') == kind and record.get('id') == expected

    query = urlencode({'filter[app]': source['app'], 'limit': 200})
    for group in get('/v1/betaGroups?' + query):
        if not isinstance(group, dict):
            continue
        try:
            group_id = identifier(group, 'betaGroups')
        except AppleError:
            continue
        attrs = group.get('attributes')
        if (not isinstance(attrs, dict) or attrs.get('isInternalGroup') is not True
                or not agrees_with_linkage(group, 'app', 'apps', source['app'])):
            continue
        path = f'/v1/betaGroups/{group_id}'
        if not any(matches(row, 'betaTesters', tester) for row in get(path + '/betaTesters?limit=200')):
            continue
        # Asks for this one build. The group's whole list has hundreds, and Apple takes many seconds for a page of it.
        only = urlencode({'filter[app]': source['app'], 'filter[id]': build_id, 'filter[betaGroups]': group_id, 'limit': 2})
        if any(matches(row, 'builds', build_id) and agrees_with_linkage(row, 'app', 'apps', source['app'])
               for row in get('/v1/builds?' + only)):
            return True
    return False


def assign(receipt, email, pending):
    source = receipt['source']
    build_id, declared = processed_build(receipt)
    path = f'/v1/builds/{build_id}'
    query = urlencode({'filter[email]': email, 'filter[apps]': source['app'], 'limit': 2})
    response = call('GET', '/v1/betaTesters?' + query)
    testers = response['data']
    if (response.get('links', {}).get('next') or len(testers) != 1 or testers[0]['attributes']['email'] != email
            or testers[0]['attributes'].get('state') not in ('ACCEPTED', 'INSTALLED')):
        raise AppleError('Expected exactly one active tester for this app')
    tester = identifier(testers[0], 'betaTesters')
    target = {'build': build_id, 'tester': tester}
    if pending.exists() and json.loads(pending.read_text()) != target:
        raise AppleError('A previous assignment was for a different build or tester')

    membership_observed = False

    def observed_access():
        nonlocal membership_observed
        individual = assigned(path, tester)
        current_membership = individual or has_internal_access(source, build_id, tester)
        # Remember membership to prevent a redundant write, not to prove
        # access: the tester may have since been removed from the build.
        membership_observed = membership_observed or current_membership
        if membership_observed:
            active = beta_state(source, build_id, declared) == 'IN_BETA_TESTING'
            if current_membership and active:
                access = 'tester assignment' if individual else 'existing internal group access'
                print(f'Build {source["build"]}: {access} confirmed; internal testing active.')
                return True, membership_observed
        return False, membership_observed

    for attempt in range(8):
        confirmed, suppress_assignment = observed_access()
        if confirmed:
            return
        if not suppress_assignment and not pending.exists():
            # Apple has returned 404 on the build endpoint during propagation
            # but accepted the tester endpoint. Never try the second endpoint
            # if the first request could have landed, even across a restart.
            for url, kind, value in [(path + '/relationships/individualTesters', 'betaTesters', tester),
                                     (f'/v1/betaTesters/{tester}/relationships/builds', 'builds', build_id)]:
                if not beta_state(source, build_id, declared):
                    break
                atomic_write(pending, json.dumps(target))
                try:
                    call('POST', url, {'data': [{'type': kind, 'id': value}]})
                except AppleError as error:
                    if isinstance(error, Refused) and error.status in (404, 409):
                        pending.unlink()
                        continue
                    if not_sent(error):
                        pending.unlink()
                        raise
                    if not isinstance(error, InterruptedRequest):
                        raise
                break
        if attempt != 7:
            time.sleep(30 if pending.exists() else 120)
    if observed_access()[0]:
        return
    raise AppleError('Could not confirm tester assignment and active testing. Inspect the build before retrying.')


def finish(directory, app, expected, email):
    receipt, fields = confirmed_receipt(directory, app, expected)
    if ledger_rows(directory / 'alfonso-builds.tsv')[1].get(expected) != fields:
        raise AppleError('No matching release ledger entry. Resume the verified upload first.')
    pending = directory / f'assignment-{app}-{expected}.json'
    with pending.with_suffix('.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        check_app(app)
        assign(receipt, email, pending)


def check_app(app):
    response = call('GET', f'/v1/apps/{app}?fields[apps]=bundleId')
    identifier(response['data'], 'apps', app)
    if response['data']['attributes']['bundleId'] != 'io.cortexkit.alfonso':
        raise AppleError('Wrong App Store Connect application')


def check(directory, app):
    """Every kind of read a release starts with, and nothing else."""
    check_app(app)
    print(f'Uploader signature and token accepted. App {app} is the right one.')
    rows = ledger_rows(directory / 'alfonso-builds.tsv')[1]
    print(f'Release ledger: {len(rows)} builds' + (f', last {list(rows)[-1]}' if rows else ''))
    published = published_versions(app)
    print('Published versions: ' + (', '.join(published) or 'none'))
    if published:
        version = published[-1]
        query = urlencode({'filter[app]': app, 'filter[preReleaseVersion.version]': version,
                           'filter[preReleaseVersion.platform]': 'IOS', 'sort': '-uploadedDate', 'limit': 200})
        builds = call('GET', '/v1/builds?' + query)['data']
        numbers = [row['attributes']['version'] for row in builds]
        highest = max(numbers, key=build_number, default='0')
        # The same check, over every page, that a release runs before its first write.
        free = str(build_number(highest)[0] + 1)
        check_build_number(call, {'app': app, 'version': version, 'build': free})
        print(f'Highest build of version {version}: {highest if numbers else "none"}. {free} is not taken there.')
    print('==> check passed. Nothing was archived, tagged or uploaded.')


def crashes(directory, app, build):
    """List the crash reports testers sent since the release before this build was uploaded."""
    rows = ledger_rows(directory / 'alfonso-builds.tsv')[1]
    earlier = list(rows)[:list(rows).index(build)]
    if not earlier:
        print('TestFlight crash reports: no earlier release in the ledger to count from.')
        return
    since = rows[earlier[-1]][0]
    label = f'since build {earlier[-1]} was uploaded ({since})'

    def moment(text):
        return datetime.datetime.fromisoformat(text.replace('Z', '+00:00'))

    page = 50
    reply = crash_reports(app, page)
    versions = {item['id']: item['attributes'].get('version')
                for item in reply.get('included', []) if item.get('type') == 'builds'}
    reports = [row for row in reply.get('data', []) if moment(row['attributes']['createdDate']) > moment(since)]
    if not reports:
        print(f'TestFlight crash reports {label}: none.')
        return
    print(f'TestFlight crash reports {label}: {len(reports)}')
    if len(reports) == page:
        print(f'  (only the newest {page} are listed)')
    for report in reports:
        attrs = report['attributes']
        link = ((report.get('relationships') or {}).get('build') or {}).get('data') or {}
        comment = (attrs.get('comment') or '').strip().replace('\n', ' ')
        print(f'  {attrs["createdDate"][:16].replace("T", " ")}Z  build {versions.get(link.get("id"), "?")}'
              f'  iOS {attrs.get("osVersion")}  {attrs.get("deviceModel")}  "{comment[:80]}"  id {report["id"]}')
    print('  Read one: scripts/asc-api.py GET /v1/betaFeedbackCrashSubmissions/<id>/crashLog')


def main():
    stage, app, *args = sys.argv[1:]
    directory = Path.home() / '.appstoreconnect'
    if not app.isdecimal():
        raise AppleError('Invalid app number')
    if stage == 'version':
        return version_check(app, *args)
    if stage == 'discard-reservation':
        return discard_export_reservation(directory, app, *args)
    if stage == 'submit':
        return submit(directory, app, *args)
    if stage == 'finish':
        expected, email = args
        if not expected.isdecimal():
            raise AppleError('Invalid build number')
        return finish(directory, app, expected, email)
    if stage == 'preflight':
        return check_app(app)
    if stage == 'progress':
        return print(progress(directory, app, *args))
    if stage == 'crashes':
        return crashes(directory, app, *args)
    if stage == 'check':
        return check(directory, app, *args)
    raise AppleError('Unknown release stage')


if __name__ == '__main__':
    # A fixture must use its own stand-in for this file, never the vault and Apple.
    if 'ALFONSO_OFFLINE_FIXTURE' in os.environ:
        sys.exit('error: the App Store Connect stages do not run in an offline fixture')
    run(main)
