"""Write or check Alfonso/Resources/THIRD-PARTY-NOTICES.md. Run it through scripts/licenses.sh."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
# The commit of cortexkit/commons whose notices program writes the file. Change
# it only here, then run `scripts/licenses.sh write`.
NOTICES_COMMIT = "be2db88f2601ba590d79ad54589f8aa60b988c3e"
NOTICES_PATH = ".github/actions/third-party-notices"
TARGET = "aarch64-apple-ios"
# The Rust libraries in the app: the package in Package.resolved, which is also
# the name of the repository, and the crates that its xcframeworks are built
# from. The build scripts there use the crates' default features.
RUST_CRATES = {
    "avatar": ("crates/avatar-ffi", "crates/avatar-3d-ffi"),
    "mermaid-kit": ("bridge",),
    "occipital": ("crates/occipital-ffi",),
}
# The Rust libraries whose workspace is in this repository. Package.resolved
# doesn't name a local package, so its Cargo.lock says what is in the library.
LOCAL_RUST_CRATES = {"Packages/SignedKit": ("bridge",)}
RESOLVED = Path("Alfonso.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
OUTPUT = Path("Alfonso/Resources/THIRD-PARTY-NOTICES.md")
RECORD = Path("licenses/written-for.json")


class LicensesError(Exception):
    """A reason why the notices can't be written or aren't current."""


def git(repository, *args, **options):
    result = subprocess.run(["git", "-C", str(repository), *args], capture_output=True, **options)
    if result.returncode:
        raise LicensesError(f"git {args[0]} failed in {repository}: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout


def sibling(root, name):
    """Find another repository's checkout beside this one, or beside the main checkout from a worktree."""
    adjacent = root.parent / name
    if adjacent.exists():
        return adjacent
    common = Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip())
    path = common.parent.parent / name
    if not path.exists():
        raise LicensesError(f"no checkout of {name} beside this repository")
    return path


def unpack(root, name, commit, directory, *paths):
    """Copy a commit's files out of a sibling repository without touching its checkout."""
    repository = sibling(root, name)
    if subprocess.run(["git", "-C", str(repository), "cat-file", "-e", commit + "^{commit}"],
                      capture_output=True).returncode:
        raise LicensesError(f"{repository} doesn't have commit {commit}; run git fetch there")
    directory.mkdir(parents=True)
    subprocess.run(["tar", "-x", "-C", str(directory)], check=True,
                   input=git(repository, "archive", "--format=tar", commit, "--", *paths))
    return directory


def pinned_packages(root):
    """Return the commit of every Swift package that Package.resolved names."""
    pins = json.loads((root / RESOLVED).read_text(encoding="utf-8"))["pins"]
    return {pin["identity"]: pin["state"]["revision"] for pin in pins}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def input_files(root):
    """Return the checksum of every file in licenses/ that the notices are made from."""
    folder = root / "licenses"
    skip = {"README.md", RECORD.name, ".DS_Store"}
    return {path.relative_to(folder).as_posix(): digest(path.read_bytes())
            for path in sorted(folder.rglob("*")) if path.is_file() and path.name not in skip}


def local_locks(root):
    """Return the checksum of the Cargo.lock of every Rust library that is built from this repository."""
    return {package: digest((root / package / "Cargo.lock").read_bytes()) for package in LOCAL_RUST_CRATES}


def make_record(root, notices):
    return {
        "local_packages": local_locks(root),
        "notices_program": NOTICES_COMMIT,
        "packages": pinned_packages(root),
        "texts": input_files(root),
        "notices": digest(notices),
    }


def record_bytes(record):
    return (json.dumps(record, indent=2, sort_keys=True) + "\n").encode()


def check_lock(root):
    """Refuse a Package.resolved that is behind a commit named in project.yml.

    Xcode would move it in the middle of a release, and the list would name the licenses of the older commit.
    """
    locked = pinned_packages(root)
    packages = re.findall(r"^    url: https://\S+/([\w.-]+?)(?:\.git)?\n(?:    #.*\n)*    revision: ([0-9a-f]{40})$",
                          (root / "project.yml").read_text(encoding="utf-8"), re.MULTILINE)
    stale = [f"{name} at {commit}" for name, commit in packages if locked.get(name.lower()) != commit]
    if stale:
        raise LicensesError("Package.resolved doesn't have what project.yml names: " + ", ".join(stale))


def check_pins(root):
    """Compare the record with today's pins and texts. This needs neither cargo nor other repositories."""
    check_lock(root)
    for path in (RECORD, OUTPUT):
        if not (root / path).is_file():
            raise LicensesError(f"{path} is missing; run scripts/licenses.sh write")
    record = json.loads((root / RECORD).read_text(encoding="utf-8"))
    current = make_record(root, (root / OUTPUT).read_bytes())
    changed = []
    for key, now in current.items():
        before = record.get(key)
        if isinstance(now, dict) and isinstance(before, dict):
            changed += [f"{key}: {name}" for name in sorted({*now, *before}) if now.get(name) != before.get(name)]
        elif now != before:
            changed.append(key)
    if changed:
        raise LicensesError("the license list wasn't written for what is here now. Changed:\n  "
                            + "\n  ".join(changed)
                            + "\nRead licenses/README.md, then run scripts/licenses.sh write")
    return len(current["packages"]) + len(current["local_packages"]), len(current["texts"])


def check_swift_packages(root, components):
    """Refuse a Swift package whose entry in components.json was made for another commit.

    Nothing can read these packages' licenses for us, so a person has to look
    at them again whenever a pin moves.
    """
    sources = [entry.get("source", "") for entry in components]
    stale = [f"{name} at {commit}" for name, commit in sorted(pinned_packages(root).items())
             if name not in RUST_CRATES and not any(commit in source for source in sources)]
    if stale:
        raise LicensesError("licenses/components.json has no entry whose source names " + ", ".join(stale)
                            + ". Read that version's licenses as licenses/README.md describes, then update its entries")


def check_accepted(components, accepted):
    """Name every license that the shared program refuses, before the slow part. It stops at the first."""
    refused = [f"{entry['name']}: {entry['license']}" for entry in components
               if entry["license"] not in accepted and "file" not in entry]
    if refused:
        raise LicensesError(f"the shared notices program at {NOTICES_COMMIT} doesn't accept these licenses:\n  "
                            + "\n  ".join(refused))


def rust_toolchain(source):
    """Return the Rust version that occipital pins.

    The notices carry one version's list of the standard library. The libraries
    were built with two: avatar's with 1.99.0, the others with occipital's
    1.100.0. The two lists differ only in crates for other systems and for
    building or testing Rust, so the newer one covers what an iPhone gets.
    """
    for line in (source / "rust-toolchain.toml").read_text(encoding="utf-8").splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "channel":
            return value.strip().strip('"')
    raise LicensesError("occipital's rust-toolchain.toml names no channel")


def name_a_license(package):
    """Give the app's own crates in this copy a license, because cargo-about stops at a crate without one.

    The app is private and its crates name none. What is written here never
    reaches the list: the shared program leaves out the crates of the workspace
    itself, and names only the work of others in them.
    """
    for manifest in package.rglob("Cargo.toml"):
        text = manifest.read_text(encoding="utf-8")
        table = text.partition("[package]\n")[2].split("\n[", 1)[0]
        if table and not any(line.startswith("license") for line in table.splitlines()):
            manifest.write_text(text.replace("[package]\n", '[package]\nlicense = "MIT"\n', 1), encoding="utf-8")


def generate(root):
    """Return fresh notices for the commits in Package.resolved."""
    components = json.loads((root / "licenses/components.json").read_text(encoding="utf-8"))
    check_swift_packages(root, components)
    pins = pinned_packages(root)
    # Cargo looks for its settings in every folder above a crate. Inside this
    # repository there are none that could change the result.
    (root / "target").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="licenses-", dir=root / "target") as temporary:
        scratch = Path(temporary).resolve()
        program = unpack(root, "commons", NOTICES_COMMIT, scratch / "commons", NOTICES_PATH) / NOTICES_PATH
        sys.path.insert(0, str(program))
        sys.dont_write_bytecode = True
        import notices
        accepted = {*notices.load_toml(program / "about.toml")["accepted"], *notices.PINNED_LICENSES}
        check_accepted(components, accepted)

        manifests = []
        for name, crates in RUST_CRATES.items():
            if name not in pins:
                raise LicensesError(f"Package.resolved doesn't name {name}")
            # The prebuilt libraries make up most of these repositories' size.
            source = unpack(root, name, pins[name], scratch / name, ".", ":(exclude)*.a")
            manifests += [str(source / crate / "Cargo.toml") for crate in crates]
        for package, crates in LOCAL_RUST_CRATES.items():
            source = shutil.copytree(root / package, scratch / package,
                                     ignore=shutil.ignore_patterns("target", ".build", "*.xcframework"))
            name_a_license(source)
            manifests += [str(source / crate / "Cargo.toml") for crate in crates]
        toolchain = rust_toolchain(scratch / "occipital")
        os.environ.update(RUSTUP_TOOLCHAIN=toolchain, RUSTUP_AUTO_INSTALL="0", RUSTC_WRAPPER="",
                          CARGO_BUILD_RUSTC_WRAPPER="")
        try:
            found = subprocess.run(["rustc", "--version"], capture_output=True, text=True)
        except FileNotFoundError:
            raise LicensesError("rustc isn't on PATH; install Rust with rustup")
        if not found.stdout.startswith(f"rustc {toolchain} "):
            raise LicensesError(f"Rust {toolchain} is needed; run rustup toolchain install {toolchain}")

        # The program's command line downloads cargo-about on every run outside
        # GitHub. Calling its functions lets us keep the archive, whose checksum
        # it verifies each time, so that later runs work without a network.
        cache = os.environ.get("ALFONSO_LICENSES_CACHE") or Path.home() / "Library/Caches/alfonso-licenses"
        options = notices.parse_args(["generate", "--manifest-paths", "\n".join(manifests),
                                      "--target", TARGET, "--program-name", "Alfonso"])
        try:
            about = notices.install_cargo_about(scratch, archive_cache=Path(cache))
            return notices.generate_notices(options, about=about)
        except notices.NoticesError as error:
            raise LicensesError(f"the shared notices program refuses: {error}") from error


def compare(root, notices):
    """Refuse committed files that differ from freshly made ones."""
    for path, fresh in ((OUTPUT, notices), (RECORD, record_bytes(make_record(root, notices)))):
        committed = (root / path).read_bytes() if (root / path).is_file() else b""
        if committed == fresh:
            continue
        old, new = committed.splitlines(), fresh.splitlines()
        line = next((index for index, pair in enumerate(zip(old, new)) if pair[0] != pair[1]), min(len(old), len(new)))
        shown = [lines[line].decode(errors="replace")[:200] if line < len(lines) else "(end of file)"
                 for lines in (old, new)]
        raise LicensesError(f"{path} isn't what scripts/licenses.sh write makes now. First difference in line "
                            f"{line + 1}:\n  committed: {shown[0]}\n  fresh:     {shown[1]}")


def main(argv=None, root=ROOT):
    parser = argparse.ArgumentParser(prog="scripts/licenses.sh", description=__doc__)
    parser.add_argument("mode", choices=("write", "check", "pins"))
    mode = parser.parse_args(argv).mode
    try:
        if mode == "pins":
            packages, texts = check_pins(root)
            print(f"License list: written for these {packages} packages and {texts} files")
            return 0
        if sys.version_info < (3, 11):
            raise LicensesError("Python 3.11 or later is needed; run this through scripts/licenses.sh")
        # The shared program looks for licenses/ in the working directory.
        os.chdir(root)
        notices = generate(root)
        if mode == "write":
            (root / OUTPUT).write_bytes(notices)
            (root / RECORD).write_bytes(record_bytes(make_record(root, notices)))
            print(f"Wrote {OUTPUT} and {RECORD}")
        else:
            compare(root, notices)
            print(f"{OUTPUT} and {RECORD} match a fresh copy")
        return 0
    except (LicensesError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f"licenses: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
