#!/usr/bin/env python3
"""Run with python3 scripts/test-licenses.py (no network, cargo or sibling repositories required)."""

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("licenses", ROOT / "scripts/licenses.py")
licenses = importlib.util.module_from_spec(spec)
spec.loader.exec_module(licenses)

# Stands in for the shared program. Its output names the crates it was given
# and what their files say, so a test can tell which commit they came from.
PROGRAM = '''
import argparse
import json
from pathlib import Path

PINNED_LICENSES = {"LicenseRef-Pinned": "checksum"}


class NoticesError(Exception):
    pass


def load_toml(path):
    return json.loads(path.read_text())


def parse_args(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("mode")
    for name in ("--manifest-paths", "--target", "--program-name"):
        parser.add_argument(name)
    return parser.parse_args(argv)


def install_cargo_about(directory, archive_cache=None):
    return "cargo-about in " + archive_cache.name


def generate_notices(options, about=None):
    lines = [options.program_name, options.target, about]
    for manifest in options.manifest_paths.splitlines():
        text = Path(manifest).read_text().strip()
        if text == "refuse":
            raise NoticesError("unknown license")
        lines.append(text)
    lines.append(Path("licenses/components.json").read_text())
    return "\\n".join(lines).encode()
'''


class LicensesTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temporary.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        self.addCleanup(sys.modules.pop, "notices", None)
        self.base = Path(temporary.name).resolve()
        self.root = self.base / "app"
        self.pins = {"google-package": "a" * 40}
        for name, crates in licenses.RUST_CRATES.items():
            files = {f"{crate}/Cargo.toml": f"{name} {crate} pinned" for crate in crates}
            files["library.a"] = "a large library"
            files["rust-toolchain.toml"] = '# Why\n[toolchain]\nchannel = "1.2.3"\n'
            self.pins[name] = self.repository(name, files)
        commons = self.repository("commons", {
            f"{licenses.NOTICES_PATH}/notices.py": PROGRAM,
            f"{licenses.NOTICES_PATH}/about.toml": '{"accepted": ["MIT"]}',
        })
        self.write("app/licenses/one.txt", "license one")
        self.write("app/licenses/README.md", "about this folder")
        self.write("app/Alfonso/Resources/.keep", "")
        for package, crates in licenses.LOCAL_RUST_CRATES.items():
            self.write(f"app/{package}/Cargo.lock", "locked")
            for crate in crates:
                self.write(f"app/{package}/{crate}/Cargo.toml", f"{package} {crate} of this repository")
        self.write_components(("One", "MIT", "https://example.org/tree/" + "a" * 40))
        self.write_pins()
        self.write("bin/rustc", "#!/bin/sh\n[ \"$RUSTUP_TOOLCHAIN\" = 1.2.3 ] && echo 'rustc 1.2.3 (abc 2026-01-01)'\n")
        (self.base / "bin/rustc").chmod(0o755)
        environment = {"PATH": f"{self.base}/bin:{os.environ['PATH']}", "ALFONSO_LICENSES_CACHE": str(self.base / "cache")}
        for patch in (mock.patch.dict(os.environ, environment),
                      mock.patch.object(licenses, "NOTICES_COMMIT", commons),
                      mock.patch.object(sys, "path", list(sys.path)),
                      # The stand-in program runs on the older Python that macOS has.
                      mock.patch.object(sys, "version_info", (3, 11))):
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, name, text):
        path = self.base / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def git(self, name, *args):
        return subprocess.run(["git", "-C", str(self.base / name), "-c", "user.name=Test", "-c",
                               "user.email=test@example.org", "-c", "commit.gpgsign=false", *args],
                              check=True, capture_output=True, text=True).stdout.strip()

    def repository(self, name, files):
        for path, text in files.items():
            self.write(f"{name}/{path}", text)
        self.git(name, "init", "-q")
        self.git(name, "add", ".")
        self.git(name, "commit", "-qm", "pinned")
        return self.git(name, "rev-parse", "HEAD")

    def write_pins(self):
        self.write(f"app/{licenses.RESOLVED}", json.dumps(
            {"pins": [{"identity": name, "state": {"revision": commit}} for name, commit in self.pins.items()]}))
        self.write("app/project.yml", "packages:\n" + "".join(
            f"  Kit{index}:\n    url: https://example.org/{name}.git\n    # Why\n    revision: {commit}\n"
            for index, (name, commit) in enumerate(self.pins.items())))

    def write_components(self, *entries):
        self.write("app/licenses/components.json", json.dumps(
            [{"name": name, "version": "1", "license": license_id, "source": source, "text_file": "one.txt"}
             for name, license_id, source in entries]))

    def run_mode(self, mode):
        # A real run is a new process, which imports the program afresh.
        sys.modules.pop("notices", None)
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            status = licenses.main([mode], root=self.root)
        return status, output.getvalue() + errors.getvalue()

    def assert_refused(self, mode, *parts):
        status, output = self.run_mode(mode)
        self.assertEqual(status, 1, output)
        for part in parts:
            self.assertIn(part, output)

    def assert_passes(self, mode):
        status, output = self.run_mode(mode)
        self.assertEqual(status, 0, output)
        return output

    def test_write_then_check_and_pins_pass(self):
        self.assert_passes("write")
        notices = (self.root / licenses.OUTPUT).read_text()
        for crate in ("avatar crates/avatar-ffi", "avatar crates/avatar-3d-ffi", "mermaid-kit bridge",
                      "occipital crates/occipital-ffi"):
            self.assertIn(crate + " pinned", notices)
        self.assertIn("Packages/SignedKit bridge of this repository", notices)
        self.assertIn("aarch64-apple-ios\ncargo-about in cache", notices)
        record = (self.root / licenses.RECORD).read_bytes()
        self.assert_passes("check")
        self.assertIn("5 packages and 2 files", self.assert_passes("pins"))
        self.assert_passes("write")
        self.assertEqual((self.root / licenses.OUTPUT).read_text(), notices)
        self.assertEqual((self.root / licenses.RECORD).read_bytes(), record)
        self.assertEqual(list((self.root / "target").iterdir()), [])

    def test_reads_the_pinned_commit_and_leaves_the_checkout_alone(self):
        self.write("occipital/crates/occipital-ffi/Cargo.toml", "a later commit")
        self.git("occipital", "commit", "-qam", "later")
        self.write("occipital/crates/occipital-ffi/Cargo.toml", "an unfinished edit")
        self.assert_passes("write")
        self.assertIn("occipital crates/occipital-ffi pinned", (self.root / licenses.OUTPUT).read_text())
        self.assertEqual((self.base / "occipital/crates/occipital-ffi/Cargo.toml").read_text(), "an unfinished edit")

    def test_finds_siblings_of_the_main_checkout_from_a_worktree(self):
        self.repository("main/app", {"file": "text"})
        self.write("main/occipital/file", "text")
        self.git("main/app", "worktree", "add", "-q", str(self.base / "elsewhere/tree"))
        self.assertEqual(licenses.sibling(self.base / "elsewhere/tree", "occipital"), self.base / "main/occipital")

    def test_a_commit_that_the_sibling_lacks_is_named(self):
        self.pins["avatar"] = "b" * 40
        self.write_pins()
        self.assert_refused("write", "avatar doesn't have commit " + "b" * 40, "git fetch")

    def test_pins_refuses_a_lock_that_is_behind_the_project(self):
        self.assert_passes("write")
        path = self.root / "project.yml"
        path.write_text(path.read_text().replace(self.pins["avatar"], "f" * 40))
        self.assert_refused("pins", "Package.resolved doesn't have what project.yml names: avatar at " + "f" * 40)

    def test_pins_names_each_moved_added_or_removed_package(self):
        self.assert_passes("write")
        self.pins["occipital"] = "c" * 40
        self.pins["new-package"] = "d" * 40
        del self.pins["avatar"]
        self.write_pins()
        self.assert_refused("pins", "packages: occipital", "packages: new-package", "packages: avatar")
        self.assertNotIn("mermaid-kit", self.run_mode("pins")[1])

    def test_pins_notices_other_crates_in_a_library_of_this_repository(self):
        self.assert_passes("write")
        self.write("app/Packages/SignedKit/Cargo.lock", "locked with one more crate")
        self.assert_refused("pins", "local_packages: Packages/SignedKit")
        self.assert_passes("write")
        self.assert_passes("pins")

    def test_only_the_copy_of_our_own_crates_gets_a_license(self):
        files = {"Cargo.toml": '[workspace]\nmembers = ["bridge", "other"]\n',
                 "bridge/Cargo.toml": '[package]\nname = "bridge"\n\n[dependencies]\nserde = "1"\n',
                 "other/Cargo.toml": '[package]\nname = "other"\nlicense.workspace = true\n'}
        for path, text in files.items():
            self.write(f"copy/{path}", text)
        licenses.name_a_license(self.base / "copy")
        now = {path: (self.base / "copy" / path).read_text() for path in files}
        self.assertEqual(now.pop("bridge/Cargo.toml"),
                         '[package]\nlicense = "MIT"\nname = "bridge"\n\n[dependencies]\nserde = "1"\n')
        self.assertEqual(now, {path: files[path] for path in now})

    def test_pins_notices_changed_texts_notices_and_program(self):
        self.assert_passes("write")
        self.write("app/licenses/one.txt", "another license")
        self.assert_refused("pins", "texts: one.txt")
        self.write("app/licenses/one.txt", "license one")
        self.write("app/licenses/README.md", "a clearer explanation")
        self.assert_passes("pins")
        with mock.patch.object(licenses, "NOTICES_COMMIT", "e" * 40):
            self.assert_refused("pins", "notices_program")
        with (self.root / licenses.OUTPUT).open("a") as file:
            file.write("an edit by hand")
        self.assert_refused("pins", "Changed:\n  notices\n")

    def test_pins_refuses_without_a_list(self):
        self.assert_refused("pins", "written-for.json is missing")
        self.assert_passes("write")
        (self.root / licenses.OUTPUT).unlink()
        self.assert_refused("pins", "THIRD-PARTY-NOTICES.md is missing")

    def test_check_shows_the_first_difference_and_changes_nothing(self):
        self.assert_passes("write")
        path = self.root / licenses.OUTPUT
        path.write_text(path.read_text().replace("mermaid-kit bridge pinned", "something else"))
        edited = path.read_bytes()
        self.assert_refused("check", "First difference in line 6", "committed: something else",
                            "fresh:     mermaid-kit bridge pinned")
        self.assertEqual(path.read_bytes(), edited)

    def test_check_refuses_a_record_that_is_out_of_date(self):
        self.assert_passes("write")
        self.write(f"app/{licenses.RECORD}", "{}\n")
        self.assert_refused("check", "written-for.json isn't what")

    def test_a_moved_swift_package_needs_its_entry_looked_at(self):
        self.pins["google-package"] = "f" * 40
        self.write_pins()
        self.assert_refused("write", "google-package at " + "f" * 40)
        self.assertFalse((self.root / licenses.OUTPUT).exists())

    def test_every_unaccepted_license_is_named(self):
        source = "https://example.org/tree/" + "a" * 40
        self.write_components(("One", "MIT", source), ("Two", "LicenseRef-Pinned", source),
                              ("Three", "LicenseRef-A", source), ("Four", "LicenseRef-B", source))
        self.assert_refused("write", "Three: LicenseRef-A", "Four: LicenseRef-B")
        self.assertNotIn("Two", self.run_mode("write")[1])

    def test_a_refusal_of_the_shared_program_is_passed_on(self):
        self.write("avatar/crates/avatar-ffi/Cargo.toml", "refuse")
        self.git("avatar", "commit", "-qam", "refused")
        self.pins["avatar"] = self.git("avatar", "rev-parse", "HEAD")
        self.write_pins()
        self.assert_refused("write", "the shared notices program refuses: unknown license")

    def test_a_missing_rust_version_is_named(self):
        self.write("bin/rustc", "#!/bin/sh\nexit 1\n")
        self.assert_refused("write", "rustup toolchain install 1.2.3")

    def test_shell_says_when_no_new_enough_python_is_there(self):
        commands = self.base / "commands"
        commands.mkdir()
        (commands / "dirname").symlink_to(shutil.which("dirname"))
        # Answers like a Python that is too old for the version test.
        self.write("commands/python3", "#!/bin/sh\nexit 1\n")
        (commands / "python3").chmod(0o755)
        result = subprocess.run(["/bin/bash", str(ROOT / "scripts/licenses.sh"), "write"],
                                env={"PATH": str(commands)}, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Python 3.11 or later is needed", result.stderr)


if __name__ == "__main__":
    unittest.main()
