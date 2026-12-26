#!/usr/bin/env python3
"""Check pinned source tags and held sample bytes before compiling Swift.

A producer is the repository that publishes a sample set (for example the
prefrontal repository for core's samples). A pin records the producer's
tag object and the commit it points at. Git's tree records the blob IDs for
the copied files, so they can be checked without downloading the blobs.
"""

import argparse
from collections import defaultdict
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
OBJECT = r"[0-9a-f]{40}"
SOURCE_PREFIX = "https://github.com/cortexkit"
# Public checkouts cannot fetch these sources; their held manifests still apply.
PRIVATE_REPOSITORIES = frozenset({"cortexkit-cloud", "prefrontal-archive"})


def git(directory, *args, input=None):
    result = subprocess.run(["git", "-C", str(directory), *args], text=True,
                            input=input, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        raise ValueError(f"{directory}: git {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout.strip()


def repository_path(root, name):
    adjacent = root.parent / name
    if adjacent.is_dir():
        return adjacent
    # A linked worktree may not be beside the main checkout and its sibling clones.
    common = Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir"))
    return common.parent.parent / name


def project_sample_pins(root):
    """Read producer tag objects, commits and sample directories from XcodeGen metadata.

    Each entry is keyed by its tag. A tag that publishes several sample
    directories needs one entry per directory, so such an entry is keyed by
    its own name and names the tag in an extra `tag` field. An optional `file`
    selects one file relative to `directory`, instead of the whole directory.
    """
    text = (root / "project.yml").read_text()
    section = re.search(r"(?ms)^samplePins:\n(.*?)(?=^\S|\Z)", text)
    pins = {}
    if section:
        for name, body in re.findall(r"(?ms)^  ([\w.-]+):\n(.*?)(?=^  [\w.-]+:|\Z)", section[1]):
            if name in pins:
                raise ValueError(f"duplicate sample pin: {name}")
            fields = dict(re.findall(r"(?m)^    (\w+):\s*([^\s#]+)", body))
            fields.setdefault("tag", name)
            if (set(fields) - {"file"} != {"tag", "repository", "commit", "tagObject", "directory", "fixtures"}
                    or not all(re.fullmatch(OBJECT, fields[key]) for key in ["commit", "tagObject"])
                    or not re.fullmatch(r"[a-z0-9][a-z0-9-]*", fields["repository"])
                    or not re.fullmatch(r"[\w./-]+", fields["tag"])):
                raise ValueError(f"invalid sample pin for {name}")
            pins[name] = fields
    return pins


def sample_blobs(repository, tree, filename=None):
    """Read names and blob IDs from the tree without accessing blob contents."""
    command = ["git", "-C", str(repository), "--literal-pathspecs", "ls-tree", "-rz", tree]
    if filename is not None:
        command.extend(["--", filename])
    result = subprocess.run(command, capture_output=True)
    if result.returncode:
        raise ValueError(f"{repository}: cannot list sample tree {tree}: {os.fsdecode(result.stderr).strip()}")
    listing = result.stdout
    if not listing or not listing.endswith(b"\0"):
        path = f"{tree}/{filename}" if filename is not None else tree
        raise ValueError(f"{repository}: missing or incomplete sample tree or file {path}")
    for row in listing[:-1].split(b"\0"):
        metadata, name = row.split(b"\t", 1)
        _, kind, oid = metadata.split()
        name = os.fsdecode(name)
        if kind != b"blob" or not name or (filename is not None and name != filename):
            raise ValueError(f"{repository}: expected a sample file at {tree}/{name}")
        yield name, oid.decode("ascii")


def fetch_repository(repository, tags, address_prefix):
    if not repository.exists():
        repository.parent.mkdir(parents=True, exist_ok=True)
        git(repository.parent, "init", "--bare", repository.name)
    # Explicit, forced refspecs detect moved tags even when the cache is reused.
    # Reading them from stdin keeps every repository to one fetch of any size.
    refspecs = "".join(f"+refs/tags/{tag}:refs/tags/{tag}\n" for tag in sorted(tags))
    git(repository, "fetch", "--depth=1", "--filter=blob:none", "--no-tags", "--stdin",
        f"{address_prefix.rstrip('/')}/{repository.name}.git", input=refspecs)


def check_project_samples(root, fetch=None, address_prefix=SOURCE_PREFIX):
    """Verify tag objects, their peeled commits, and the exact held file bytes."""
    by_repository = defaultdict(list)
    for pin in project_sample_pins(root).values():
        by_repository[pin["repository"]].append(pin)
    sets = files = 0
    for name, pins in sorted(by_repository.items()):
        repository = fetch / name if fetch is not None else repository_path(root, name)
        if name in PRIVATE_REPOSITORIES and (fetch is not None or not repository.is_dir()):
            print(f"sample checks: {name}: sets not compared with their private source: {len(pins)}")
            continue
        if fetch is not None:
            fetch_repository(repository, {pin["tag"] for pin in pins}, address_prefix)
        elif not repository.is_dir():
            raise ValueError(f"{repository}: missing public sample repository; run with --fetch <folder>")
        for pin in pins:
            tag = pin["tag"]
            ref = f"refs/tags/{tag}"
            tag_object = git(repository, "rev-parse", "--verify", ref)
            if tag_object != pin["tagObject"]:
                raise ValueError(f"{repository}: {tag} moved: expected tag object {pin['tagObject']}, got {tag_object}")
            actual = git(repository, "rev-parse", "--verify", f"{ref}^{{commit}}")
            if actual != pin["commit"]:
                raise ValueError(f"{repository}: {tag} moved: expected commit {pin['commit']}, got {actual}")
            directory = pin["directory"]
            for path, produced in sample_blobs(repository, f"{actual}:{directory}", pin.get("file")):
                held = root / "AlfonsoTests/Fixtures" / pin["fixtures"] / path
                data = held.read_bytes()
                blob = hashlib.sha1(f"blob {len(data)}\0".encode("ascii"))
                blob.update(data)
                if blob.hexdigest() != produced:
                    raise ValueError(f"{held}: differs from {tag}:{directory}/{path}")
                files += 1
            sets += 1
    print(f"sample checks: pinned sets matched: {sets}; producer files matched: {files}")


def check_manifests(root):
    share_v2 = root / "AlfonsoTests/Fixtures/share-v2-vectors-v1.1/SHA256SUMS"
    if hashlib.sha256(share_v2.read_bytes()).hexdigest() != "b30f6054d0d0772d84b3e283f2b9c3b633603ecb74330082382eb5f514bf109b":
        raise ValueError(f"{share_v2}: published manifest changed")
    files = 0
    producer_only = 0
    manifests = sorted((root / "AlfonsoTests/Fixtures").rglob("SHA256SUMS"))
    for manifest in manifests:
        for row in manifest.read_text().splitlines():
            if not row.strip() or row.startswith("#"):
                continue
            match = re.fullmatch(r"([0-9a-f]{64})\s+\*?(.+)", row)
            if not match:
                raise ValueError(f"{manifest}: invalid SHA256SUMS row: {row}")
            path = manifest.parent / match[2]
            if not path.resolve().is_relative_to(manifest.parent.resolve()):
                raise ValueError(f"{manifest}: sample path escapes its directory: {match[2]}")
            # Some producer manifests also list their own test code, which the
            # phone does not vendor. Swift tests enforce each corpus's inventory.
            if not path.exists():
                producer_only += 1
                continue
            actual = hashlib.sha256(path.read_bytes()).hexdigest()
            if actual != match[1]:
                raise ValueError(f"{path}: SHA256SUMS mismatch: expected {match[1]}, got {actual}")
            files += 1
    if not manifests or not files:
        raise ValueError("no sample manifests or files checked")
    return len(manifests), files, producer_only


def check_bundled_names(root):
    """Refuse two files of one name in a target's resources: Xcode copies them into one flat folder and stops.

    A new sample folder usually brings a README.md or SHA256SUMS. Tests read samples from their source
    folder, so the folder only needs its line among the excludes of the AlfonsoTests target.
    """
    project = (root / "Alfonso.xcodeproj/project.pbxproj").read_text()
    phases = re.findall(r"isa = PBXResourcesBuildPhase;.*?files = \((.*?)\);", project, re.S)
    if not phases:
        raise ValueError("no resources found in the generated project")
    for phase in phases:
        names = re.findall(r"/\* (.+) in Resources \*/", phase)
        repeated = sorted({name for name in names if names.count(name) > 1})
        if repeated:
            raise ValueError("more than one bundled file is named " + ", ".join(repeated)
                             + "; exclude the new sample folder from AlfonsoTests in project.yml and run xcodegen")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fetch", type=Path, metavar="FOLDER",
                        help="fetch pinned public tags into bare repositories in FOLDER")
    args = parser.parse_args(argv)
    try:
        check_bundled_names(ROOT)
        manifests, files, producer_only = check_manifests(ROOT)
        check_project_samples(ROOT, fetch=args.fetch)
    except (OSError, ValueError) as error:
        print(f"sample checks: ERROR {error}", file=sys.stderr)
        return 1
    print(f"sample checks: {files} held files matched {manifests} SHA256SUMS manifests "
          f"({producer_only} unvendored entries; Swift checks required inventories)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
