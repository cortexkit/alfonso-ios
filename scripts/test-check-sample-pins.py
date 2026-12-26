#!/usr/bin/env python3
"""Exercise the fixture check with real repositories and fetches that omit file contents."""

from contextlib import redirect_stdout
import importlib.util
import io
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("sample_pins", ROOT / "scripts/check-sample-pins.py")
assert spec is not None and spec.loader is not None
pins = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pins)


class SamplePinsTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.root = self.base / "phone"
        self.root.mkdir()
        self.git(self.root, "init", "-q")
        self.repo = self.base / "prefrontal"
        self.repo.mkdir()
        self.git(self.repo, "init", "-q")
        self.git(self.repo, "config", "uploadpack.allowFilter", "true")
        self.git(self.repo, "config", "user.name", "Sample Test")
        self.git(self.repo, "config", "user.email", "samples@example.invalid")
        (self.base / "prefrontal.git").symlink_to(self.repo, target_is_directory=True)
        self.publish_file("a", "nested/line\nbreak", b"\x00\n\xff")
        self.publish_file("a", "empty", b"")
        self.publish_file("a", "trailing", b"end\n\n")
        self.publish_file("b", "sample.json", b'{"set": "b"}\n')
        self.git(self.repo, "add", "vectors")
        self.git(self.repo, "commit", "-qm", "sample sets")
        self.git(self.repo, "tag", "-am", "published", "sample-v1")
        self.git(self.repo, "tag", "unrelated-v1")
        self.commit = self.git(self.repo, "rev-parse", "HEAD")
        self.tag_object = self.git(self.repo, "rev-parse", "refs/tags/sample-v1")
        self.write_pins(self.entry())
        self.cache = self.base / "fetch"

    @staticmethod
    def git(directory, *args):
        return subprocess.check_output(["git", "-C", str(directory), *args], text=True).strip()

    def held(self, folder, name):
        return self.root / "AlfonsoTests/Fixtures" / folder / name

    def publish_file(self, folder, name, data):
        for path in (self.repo / "vectors" / folder / name, self.held(folder, name)):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

    def entry(self, name="sample-v1", folder="a", repository="prefrontal", **fields):
        values = {"repository": repository, "commit": self.commit, "tagObject": self.tag_object,
                  "directory": f"vectors/{folder}", "fixtures": folder, **fields}
        return f"  {name}:\n" + "".join(f"    {key}: {value}\n" for key, value in values.items())

    def write_pins(self, *entries):
        (self.root / "project.yml").write_text("samplePins:\n" + "".join(entries) + "packages:\n")

    def fetch(self):
        output = io.StringIO()
        with redirect_stdout(output):
            pins.check_project_samples(self.root, fetch=self.cache, address_prefix=self.base.as_uri())
        return output.getvalue()

    def test_one_fetch_gets_only_pinned_tags_and_no_blobs(self):
        self.git(self.repo, "tag", "sample-v2")
        self.write_pins(self.entry(), self.entry("sample-v2", folder="b", tagObject=self.commit))
        with mock.patch.object(subprocess, "run", wraps=subprocess.run) as runs:
            self.assertIn("pinned sets matched: 2; producer files matched: 4", self.fetch())
        fetches = [call for call in runs.call_args_list if call.args[0][3:4] == ["fetch"]]
        self.assertEqual(len(fetches), 1)
        self.assertIn("--depth=1", fetches[0].args[0])
        cache = self.cache / "prefrontal"
        self.assertEqual(self.git(cache, "for-each-ref", "--format=%(refname)"),
                         "refs/tags/sample-v1\nrefs/tags/sample-v2")
        local_types = self.git(cache, "cat-file", "--batch-all-objects", "--batch-check=%(objecttype)")
        self.assertIn("tree", local_types.splitlines())
        self.assertNotIn("blob", local_types.splitlines())

    def test_moved_tag_object_is_rejected_when_reusing_the_cache(self):
        self.assertNotEqual(self.tag_object, self.commit)
        self.fetch()
        self.git(self.repo, "tag", "-f", "sample-v1", "HEAD")
        with self.assertRaisesRegex(ValueError, "sample-v1 moved: expected tag object"):
            self.fetch()

    def test_commit_mismatch_is_rejected_even_when_tag_object_matches(self):
        self.git(self.repo, "commit", "--allow-empty", "-qm", "another commit")
        self.write_pins(self.entry(commit=self.git(self.repo, "rev-parse", "HEAD")))
        with self.assertRaisesRegex(ValueError, "sample-v1 moved: expected commit"):
            self.fetch()

    def test_changed_held_file_is_rejected(self):
        self.held("a", "trailing").write_bytes(b"end\n")
        with self.assertRaisesRegex(ValueError, "differs from sample-v1:vectors/a/trailing"):
            self.fetch()

    def test_missing_held_file_is_rejected(self):
        self.held("a", "trailing").unlink()
        with self.assertRaisesRegex(FileNotFoundError, "trailing"):
            self.fetch()

    def test_two_sets_can_name_the_same_tag(self):
        self.write_pins(self.entry(), self.entry("other-set", folder="b", tag="sample-v1"))
        self.assertIn("pinned sets matched: 2; producer files matched: 4", self.fetch())
        self.held("b", "sample.json").write_text('{"set": "changed"}\n')
        with self.assertRaisesRegex(ValueError, "differs from sample-v1:vectors/b/sample.json"):
            self.fetch()

    def test_file_pin_compares_one_file_without_requiring_its_neighbors(self):
        self.write_pins(self.entry(file="trailing"))
        self.held("a", "empty").unlink()
        self.assertIn("pinned sets matched: 1; producer files matched: 1", self.fetch())
        self.held("a", "trailing").write_bytes(b"different")
        with self.assertRaisesRegex(ValueError, "differs from sample-v1:vectors/a/trailing"):
            self.fetch()

    def test_missing_private_clone_and_fetch_mode_report_the_set_count(self):
        self.write_pins(self.entry(repository="prefrontal-archive"),
                        self.entry("other-set", repository="prefrontal-archive", folder="b", tag="sample-v1"))
        expected = "prefrontal-archive: sets not compared with their private source: 2"
        output = io.StringIO()
        with redirect_stdout(output):
            pins.check_project_samples(self.root)
        self.assertIn(expected, output.getvalue())
        (self.base / "prefrontal-archive").symlink_to(self.repo, target_is_directory=True)
        self.assertIn(expected, self.fetch())
        self.assertFalse((self.cache / "prefrontal-archive").exists())
        output = io.StringIO()
        with redirect_stdout(output):
            pins.check_project_samples(self.root)
        self.assertIn("pinned sets matched: 2; producer files matched: 4", output.getvalue())

    def test_missing_public_clone_suggests_fetch(self):
        self.write_pins(self.entry(repository="another-producer"))
        with self.assertRaisesRegex(ValueError, "another-producer: missing public.*--fetch"):
            pins.check_project_samples(self.root)

    def test_duplicate_sample_names_cannot_hide_a_pin(self):
        self.write_pins(self.entry(), self.entry(folder="b"))
        with self.assertRaisesRegex(ValueError, "duplicate sample pin: sample-v1"):
            pins.project_sample_pins(self.root)

    def test_manifest_checks_bytes_and_rejects_corruption(self):
        # The check requires the published share manifest to stay unchanged.
        share = "AlfonsoTests/Fixtures/share-v2-vectors-v1.1"
        shutil.copytree(ROOT / share, self.root / share)
        manifests, files, producer_only = pins.check_manifests(self.root)
        data = self.held("a", "trailing")
        data.write_bytes(b"hello")
        self.held("a", "SHA256SUMS").write_text(
            "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824  trailing\n")
        self.assertEqual(pins.check_manifests(self.root), (manifests + 1, files + 1, producer_only))
        data.write_bytes(b"broken")
        with self.assertRaisesRegex(ValueError, "SHA256SUMS mismatch"):
            pins.check_manifests(self.root)


if __name__ == "__main__":
    unittest.main()
