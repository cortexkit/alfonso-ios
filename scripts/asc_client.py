"""App Store Connect requests and the separate, unauthenticated-by-us data transfer."""

import http.client
import json
import os
import pwd
import re
import stat
import subprocess
import sys
import time
from pathlib import Path


class AppleError(Exception):
    pass


class NotSent(AppleError):
    """The local prerequisite failed before any Apple request was possible."""
    proved_not_sent = True


class InterruptedRequest(AppleError):
    """The request may have arrived. Only repeat a read or a part PUT."""


class Refused(AppleError):
    def __init__(self, status):
        super().__init__(f'Apple refused the request (HTTP {status})')
        self.status = status


# The installed uploader is the only source of a token: a signed app that asks
# CortexKit's vault. scripts/release-vault/native/build-uploader.sh builds and
# installs it. There is no other place to look and nothing to fall back to.
CODESIGN = '/usr/bin/codesign'
UPLOADER = 'Library/Application Support/Alfonso Release/AlfonsoUploader.app'
REQUIREMENT = ('identifier "io.cortexkit.alfonso.release-uploader" and anchor apple generic '
               'and certificate leaf[subject.OU] = "5R5846NBPW"')
_verified = set()


def home_folder():
    # From the user database: HOME can be set to another folder.
    return Path(pwd.getpwuid(os.geteuid()).pw_dir)


def uploader(timeout):
    """The installed uploader's program, once codesign has confirmed the app in this process."""
    home = home_folder()
    app = home / UPLOADER
    program = app / 'Contents' / 'MacOS' / 'AlfonsoUploader'
    if program in _verified:
        return program
    try:
        path = home
        for part in program.relative_to(home).parts:
            path = path / part
            mode = os.lstat(path).st_mode
            if not (stat.S_ISREG(mode) if path == program else stat.S_ISDIR(mode)):
                raise NotSent('The installed uploader is not a plain app folder')
        checked = subprocess.run([CODESIGN, '--verify', '--strict', '-R', '=' + REQUIREMENT, str(app)],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 timeout=timeout, check=False)
    except FileNotFoundError:
        raise NotSent('The TestFlight uploader is not installed') from None
    except (OSError, subprocess.TimeoutExpired):
        raise NotSent('Could not check the installed uploader') from None
    if checked.returncode:
        raise NotSent('The installed uploader does not have the expected signature')
    _verified.add(program)
    return program


def vault_token(*, timeout=30):
    # Read a fresh token for each API request. Processing and tester assignment
    # can take longer than the entire lifetime of the first token.
    deadline = time.monotonic() + timeout
    program = uploader(timeout)
    read_fd, write_fd = os.pipe()
    try:
        with os.fdopen(read_fd, 'rb') as reader:
            with os.fdopen(write_fd, 'wb'):
                reply = subprocess.run([str(program), 'token', str(write_fd)], pass_fds=(write_fd,),
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                       timeout=max(deadline - time.monotonic(), 0), check=False)
            raw = reader.read(4097)
    except (OSError, subprocess.TimeoutExpired):
        raise NotSent('Could not start or complete the local vault check') from None
    if reply.returncode or len(raw) > 4096 or not re.fullmatch(rb'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', raw):
        raise NotSent('The vault did not return a usable App Store Connect token')
    return raw.decode('ascii')


def exchange(host, method, target, headers, data, *, timeout=120):
    # HTTPSConnection does not follow redirects. Do not echo request URLs,
    # headers, exception details or response bodies: part URLs can be signed.
    conn = http.client.HTTPSConnection(host, timeout=timeout)
    try:
        conn.request(method, target, body=data, headers=headers)
        response = conn.getresponse()
        raw = response.read()
        if response.status >= 500 or response.status in (408, 429):
            raise InterruptedRequest(f'Apple could not confirm the request (HTTP {response.status})')
        if not 200 <= response.status < 300:
            raise Refused(response.status)
        return raw
    except (OSError, http.client.HTTPException, ValueError):
        raise InterruptedRequest('Apple did not confirm the request') from None
    finally:
        conn.close()


def call(method, path, body=None, *, deadline=None):
    if not path.startswith('/v1/'):
        raise AppleError('Expected an App Store Connect API path')
    return api_request(method, path, body, deadline=deadline)


def crash_reports(app, limit):
    if not app.isdecimal() or not isinstance(limit, int) or not 1 <= limit <= 200:
        raise AppleError('Invalid crash report query')
    path = (f'/v1/apps/{app}/betaFeedbackCrashSubmissions'
            f'?limit={limit}&sort=-createdDate&include=build&fields%5Bbuilds%5D=version')
    return api_request('GET', path, None)


# Seconds before a read that got no answer is asked again.
READ_WAITS = (5, 20, 60)


def api_request(method, path, body, *, deadline=None):
    # A read changes nothing at Apple, so it can be asked again. Any other
    # request may have arrived, and its caller has to look before repeating it.
    waits = iter(READ_WAITS if method == 'GET' and deadline is None else ())
    while True:
        try:
            return ask_once(method, path, body, deadline=deadline)
        except InterruptedRequest:
            wait = next(waits, None)
            if wait is None:
                raise
            time.sleep(wait)


def ask_once(method, path, body, *, deadline=None):
    def timeout(cap):
        if deadline is None:
            return {}
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise NotSent('The optional read ran out of time')
        return {'timeout': min(cap, remaining)}

    headers = {'Authorization': 'Bearer ' + vault_token(**timeout(30)), 'Content-Type': 'application/json'}
    raw = exchange('api.appstoreconnect.apple.com', method, path, headers,
                   json.dumps(body).encode() if body is not None else None, **timeout(120))
    try:
        result = json.loads(raw) if raw else {}
    except ValueError:
        raise InterruptedRequest('Invalid App Store Connect response') from None
    if not isinstance(result, dict) or result.get('errors'):
        raise InterruptedRequest('Unexpected App Store Connect response')
    return result


def put_part(url, headers, data):
    # The upload service receives only the headers from Apple's instructions,
    # never the bearer token used to create the reservation.
    target = (url.path or '/') + ('?' + url.query if url.query else '')
    exchange(url.hostname, 'PUT', target, headers, data)


def run(main):
    try:
        return main()
    except AppleError as error:
        sys.exit(f'error: {error}')
    except (KeyError, TypeError, ValueError, OSError, AttributeError, IndexError):
        sys.exit('error: release input or Apple response was unreadable')
