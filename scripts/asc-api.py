#!/usr/bin/env python3
"""Minimal App Store Connect API caller.

Exists because provisioning work (app groups, capabilities, profiles) is
otherwise portal-only clicking, and a script leaves a record of what was asked
for and what came back. Its token comes from CortexKit's vault, through the
installed uploader.

    ./scripts/asc-api.py GET  /v1/bundleIds
    ./scripts/asc-api.py POST /v1/bundleIdCapabilities '{"data": ...}'
"""
import json
import sys
import urllib.error
import urllib.request

from asc_client import AppleError, vault_token


def token() -> str:
    return vault_token()


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    method, path = sys.argv[1].upper(), sys.argv[2]
    body = sys.argv[3].encode() if len(sys.argv) > 3 else None

    try:
        request = urllib.request.Request(
            f"https://api.appstoreconnect.apple.com{path}",
            data=body,
            method=method,
            headers={"Authorization": f"Bearer {token()}",
                     "Content-Type": "application/json"})
        with urllib.request.urlopen(request) as response:
            raw = response.read()
            print(json.dumps(json.loads(raw), indent=2) if raw else f"{response.status} (no body)")
        return 0
    except urllib.error.HTTPError as error:
        # Apple's error bodies name the exact field or entitlement at fault, so
        # they are the useful part of a failure rather than noise.
        print(f"HTTP {error.code}", file=sys.stderr)
        print(error.read().decode(), file=sys.stderr)
        return 1
    except AppleError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
