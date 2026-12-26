#!/usr/bin/env python3
"""Lists the crash reports testers sent from TestFlight since a release.

When the beta app crashes, TestFlight offers to send the report with a
comment, and App Store Connect keeps it with the build, OS and device.
Nothing announces a new one, so a crash on a fresh build can go unseen until
someone looks. This script lists them on demand, through the vault.

    scripts/testflight-crashes.py 249        # since the release before build 249
    scripts/testflight-crashes.py            # since the newest release
    scripts/testflight-crashes.py --since 2026-08-20T00:00:00Z

The release before a build, and its upload time, come from the release
ledger that testflight-release.sh writes (~/.appstoreconnect/alfonso-builds.tsv).
"""
from __future__ import annotations

import importlib.util
import json
import os
import sys
import urllib.request
from datetime import datetime
from pathlib import Path

APP_ID = os.environ.get("ASC_APP_ID", "6794609541")
LEDGER = Path.home() / ".appstoreconnect/alfonso-builds.tsv"
PAGE = 50

# asc-api.py provides the vault-backed App Store Connect token. Its name has a
# hyphen, so it can't be imported by name; it is loaded from its path instead.
_spec = importlib.util.spec_from_file_location("asc_api", Path(__file__).with_name("asc-api.py"))
asc_api = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(asc_api)


def parse_time(text: str) -> datetime:
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def release_before(build: str | None) -> tuple[str, str] | None:
    """The build number and upload time of the release before `build`, or of
    the newest release when `build` is None or isn't in the ledger."""
    rows = [line.split("\t") for line in LEDGER.read_text().splitlines()[1:] if line.strip()]
    numbers = [row[0] for row in rows]
    index = numbers.index(build) if build in numbers else len(rows)
    if index == 0:
        return None
    previous = rows[index - 1]
    return previous[0], previous[1]


def get(path: str) -> dict:
    request = urllib.request.Request(
        f"https://api.appstoreconnect.apple.com{path}",
        headers={"Authorization": f"Bearer {asc_api.token()}"})
    with urllib.request.urlopen(request) as response:
        return json.loads(response.read())


def main() -> int:
    args = sys.argv[1:]
    if args[:1] == ["--since"] and len(args) == 2:
        since, label = args[1], f"since {args[1]}"
    elif len(args) <= 1:
        previous = release_before(args[0] if args else None)
        if previous is None:
            print("TestFlight crash reports: no earlier release in the ledger to count from.")
            return 0
        since, label = previous[1], f"since build {previous[0]} was uploaded ({previous[1]})"
    else:
        print(__doc__)
        return 2

    cutoff = parse_time(since)
    reply = get(f"/v1/apps/{APP_ID}/betaFeedbackCrashSubmissions"
                f"?limit={PAGE}&sort=-createdDate&include=build&fields%5Bbuilds%5D=version")
    versions = {item["id"]: item["attributes"].get("version")
                for item in reply.get("included", []) if item.get("type") == "builds"}
    reports = [s for s in reply.get("data", []) if parse_time(s["attributes"]["createdDate"]) > cutoff]

    if not reports:
        print(f"TestFlight crash reports {label}: none.")
        return 0
    print(f"TestFlight crash reports {label}: {len(reports)}")
    if len(reports) == PAGE:
        print(f"  (only the newest {PAGE} are listed)")
    for report in reports:
        attributes = report["attributes"]
        build_id = ((report.get("relationships") or {}).get("build") or {}).get("data", {}).get("id")
        comment = (attributes.get("comment") or "").strip().replace("\n", " ")
        print(f"  {attributes['createdDate'][:16].replace('T', ' ')}Z  build {versions.get(build_id, '?')}"
              f"  iOS {attributes.get('osVersion')}  {attributes.get('deviceModel')}"
              f"  \"{comment[:80]}\"  id {report['id']}")
    print("  Read one: scripts/asc-api.py GET /v1/betaFeedbackCrashSubmissions/<id>/crashLog")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
