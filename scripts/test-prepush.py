#!/usr/bin/env python3
"""Exercise gate ordering and exit status without starting a simulator."""

import os
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True


class PrepushTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(os.environ, PATH=f"{self.root}/bin:{os.environ['PATH']}")
        self.env.pop("TEST_LOG", None)
        self.env.pop("ALFONSO_SIM_POOL_CLAIMED", None)
        self.write(".gitignore", ".cortexkit/internal-docs/\n")
        self.write("Alfonso.xcodeproj/project.pbxproj", "committed project\n")
        for name in ("Alfonso", "AlfonsoShare", "AlfonsoNotificationService"):
            (self.root / name).mkdir()
        self.write("bin/xcodegen", "#!/bin/bash\necho generated\n"
                   "if [ \"${DRIFT:-0}\" = 1 ]; then echo drift >> Alfonso.xcodeproj/project.pbxproj; fi\n", True)
        self.write("bin/xcrun", "#!/bin/bash\necho \"Xcode ${XCODE_MAJOR:-27}.0\"\necho 'Build version fixture'\n", True)
        shutil.copy2(ROOT / "scripts/prepush.sh", self.root / "prepush-original")
        self.write("scripts/prepush.sh", (self.root / "prepush-original").read_text(), True)
        (self.root / "prepush-original").unlink()
        shutil.copy2(ROOT / "scripts/check-cortexkit-layout.sh", self.root / "scripts/check-cortexkit-layout.sh")
        shutil.copy2(ROOT / "scripts/swift_results.py", self.root / "scripts/swift_results.py")
        self.write("scripts/check-dependency-state.sh", "#!/bin/bash\necho dependency\nexit ${DEPENDENCY_EXIT:-0}\n", True)
        self.write("scripts/check-path-deps.py", "print('path checks')\n")
        self.write("scripts/check-sample-pins.py", "print('sample checks')\n")
        self.write("scripts/check-fail-closed.py", "print('fail-closed checks')\n")
        self.write("scripts/check-nested-macros.py", "print('nested checks')\n")
        self.write("scripts/words.py", "import os, sys\n"
                   "print('words fixture:', *sys.argv[1:])\n"
                   "raise SystemExit(int(os.getenv('WORDS_EXIT', '0')))\n")
        self.write("scripts/licenses.sh", "#!/bin/bash\necho license list\nexit ${LICENSES_EXIT:-0}\n", True)
        self.write("scripts/test-asc-release.py", "import os\n"
                   "print('App Store Connect stages fixture')\n"
                   "raise SystemExit(int(os.getenv('TESTFLIGHT_STAGES_EXIT', '0')))\n")
        self.write("scripts/test-release-wrapper.py", "import os, sys\n"
                   "print('release wrapper fixture:', *sys.argv[1:])\n"
                   "raise SystemExit(int(os.getenv('TESTFLIGHT_WRAPPER_EXIT', '0')))\n")
        self.write("scripts/test-suite-parts.py", "print('suite parts fixture')\n")
        self.write("scripts/test-translations.py", "print('translations fixture')\n")
        self.write("scripts/developer-dir.sh", ":\n")
        self.write("scripts/build-env.sh", "# No Xcode needed for orchestration tests.\n")
        self.write("scripts/claim-simulator.sh", "#!/bin/bash\n"
                   "mkdir -p .cortexkit/internal-docs\n"
                   "echo \"$1\" >> .cortexkit/internal-docs/claims\n"
                   "if [ \"$1\" = claim ]; then echo fake-udid; exit ${CLAIM_EXIT:-0}; fi\n", True)
        self.write("scripts/run-suite.sh", "#!/bin/bash\n"
                   "printf '%s %s\\n' \"${SIM_UDID:-}\" \"${ALFONSO_SIM_POOL_CLAIMED:-}\""
                   " > .cortexkit/internal-docs/suite-simulator\n"
                   "{ for i in {1..9}; do echo \"✔ Test check$i() passed after 1 second.\"; done\n"
                   "echo '\u200b✔ Test sized(width:) with 2 test cases passed after 1 second.'\n"
                   "echo '↷ Test onTablet() skipped.'\n"
                   "if [ -z \"${OMIT_RESULT:-}\" ]; then echo '\u200b\u200b➜ Test keyboard() skipped: requires keyboard'; fi\n"
                   "echo '✔ Test run with 12 tests in 3 suites passed after 1 second.'\n"
                   "if [ -z \"${OMIT_KEYBOARD:-}\" ]; then\n"
                   "  printf '\\n==> software keyboard phase\\n'\n"
                   "  echo '✔ Test keyboard() passed after 1 second.'\n"
                   "  echo '✔ Test entry() passed after 1 second.'\n"
                   "  echo '✔ Test run with 2 tests in 1 suite passed after 1 second.'\n"
                   "fi; } > \"$TEST_LOG\"\n"
                   "exit ${SUITE_EXIT:-0}\n", True)
        self.git("init", "-q")
        self.git("add", ".")
        self.git("-c", "user.name=Gate Test", "-c", "user.email=gate@example.invalid", "commit", "-qm", "fixture")

    def write(self, path, text, executable=False):
        destination = self.root / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(text)
        if executable:
            destination.chmod(0o755)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def run_gate(self, *args, **env):
        return subprocess.run(["bash", "scripts/prepush.sh", *args], cwd=self.root,
                              env=dict(self.env, **env), text=True, capture_output=True)

    def test_linked_sdk_and_incomplete_checkouts(self):
        check = ROOT / "scripts/check-dependency-state.sh"

        def verify(folder, expected):
            result = subprocess.run([check, folder], cwd=self.root, text=True, capture_output=True)
            self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
            return result.stdout

        source = "clients/subc-client-swift/Package.swift"
        verify(self.root, 2)
        self.write(source, "// fixture\n")
        self.git("add", source)
        self.git("-c", "user.name=Gate Test", "-c", "user.email=gate@example.invalid", "commit", "-qm", "Add package")
        linked = self.root / "copy"
        self.git("worktree", "add", "--quiet", "--detach", str(linked), "HEAD")
        self.assertIn("state:  clean", verify(linked, 0))
        self.assertIn("state:  clean", verify(self.root, 0))
        verify(linked / "clients", 2)
        (linked / source).write_text("// edited locally\n")
        self.assertIn(source, verify(linked, 1))
        (linked / ".git").write_text("gitdir: /missing-gate-fixture\n")
        verify(linked, 2)

    def test_swift_size_boundary_and_explicit_exemptions(self):
        self.write("Alfonso/Boundary.swift", "// line\n" * 5000)
        self.write("AlfonsoTests/LargeTests.swift", "// line\n" * 5001)
        self.write("Alfonso/Resources/ProviderNames.generated.swift", "// line\n" * 5001)
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Swift file sizes: 1 hand-written files checked", result.stdout)

    def test_oversized_swift_in_every_shipped_root_refuses_fast_phase(self):
        for root in ("Alfonso", "AlfonsoShare", "AlfonsoNotificationService"):
            with self.subTest(root=root):
                path = f"{root}/Nested/Large.swift"
                self.write(path, "// line\n" * 5000 + "// final line")
                result = self.run_gate("--fast", "--allow-dirty")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn(f"{path}: 5001 lines (limit 5000)", result.stderr)
                self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
                self.assertNotIn("generated\n", result.stdout)
                (self.root / path).unlink()

    def test_generated_suffix_alone_does_not_exempt_hand_written_files(self):
        self.write("Alfonso/Other.generated.swift", "// line\n" * 5001)
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("Alfonso/Other.generated.swift: 5001 lines", result.stderr)

    def assert_import_refused(self, source, module="SwiftUI", path="Alfonso/Nested/New.swift",
                              fast=True):
        self.write(path, source + "\n")
        args = ["--fast"] if fast else []
        result = self.run_gate(*args, "--allow-dirty")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertRegex(result.stderr, rf"{path}:\d+: import {module}\b")
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
        self.assertNotIn("generated\n", result.stdout)
        self.assertFalse((self.root / ".cortexkit/internal-docs/claims").exists())

    def test_refuses_each_swiftui_family_module(self):
        for module in ("SwiftUI", "SwiftUICore", "Charts", "_AVKit_SwiftUI", "_PhotosUI_SwiftUI",
                       "_Future_Library_SwiftUI", "_🔥_SwiftUI"):
            with self.subTest(module=module):
                self.assert_import_refused(f"import {module}", module)

    def test_refuses_imports_in_every_shipped_root_in_both_modes(self):
        for root in ("Alfonso", "AlfonsoShare", "AlfonsoNotificationService"):
            for fast in (True, False):
                with self.subTest(root=root, fast=fast):
                    path = f"{root}/Nested/New.generated.swift"
                    self.assert_import_refused("import SwiftUI", path=path, fast=fast)
                    (self.root / path).unlink()

    def test_refuses_imports_with_attributes(self):
        for attrs in ("@preconcurrency", "@_exported", "@_implementationOnly", "@testable",
                      "@_spi(Testing)", "@_weakLinked", "@_spiOnly", "@Other.Custom",
                      '@Custom(value: f(") import SwiftUI"))',
                      "@_spi(Testing)\n@preconcurrency @_exported\npublic"):
            with self.subTest(attrs=attrs):
                self.assert_import_refused(f"{attrs} import SwiftUI")

    def test_refuses_imports_with_access_levels(self):
        for access in ("private", "fileprivate", "internal", "package", "public", "open"):
            with self.subTest(access=access):
                self.assert_import_refused(f"{access} import SwiftUI")

    def test_refuses_imports_of_each_declaration_kind(self):
        for kind in ("typealias", "struct", "class", "enum", "protocol", "let", "var", "func"):
            with self.subTest(kind=kind):
                self.assert_import_refused(f"import {kind} SwiftUI.SomeDeclaration")

    def test_refuses_imports_at_statement_boundaries(self):
        for source in ("    import SwiftUI", "#if false\n  import SwiftUI\n#endif",
                       "import SwiftUI.Submodule", "import `SwiftUI`", "import UIKit;import SwiftUI",
                       "import SwiftUI // trailing comment", "import/* separator */SwiftUI",
                       'let example = "\\(describe(\"not the end of the string\"))"; import SwiftUI',
                       'let example = #"not a comment: //"#; import SwiftUI'):
            with self.subTest(source=source):
                self.assert_import_refused(source)

    def test_ignores_imports_inside_comments_and_literals(self):
        for source in ("// import SwiftUI", "/*\nimport SwiftUI\n*/",
                       "/* /* nested */\nimport SwiftUI\n*/",
                       'let example = "; import SwiftUI"',
                       'let example = "escaped quote: \\"; import SwiftUI"',
                       'let example = """\nimport SwiftUI\n"""',
                       'let example = #"a literal quote: "; import SwiftUI"#',
                       'let example = ##"""\nimport SwiftUI\n"""##',
                       'let example = "\\(describe("; import SwiftUI"))"',
                       'let example = #/; import SwiftUI/#'):
            with self.subTest(source=source):
                self.write("Alfonso/Example.swift", source + "\nimport UIKit\n")
                result = self.run_gate("--fast", "--allow-dirty")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_allows_non_refused_modules_and_test_sources(self):
        self.write("Alfonso/Example.swift", "import AVKit; import PhotosUI\n"
                   "import SwiftUITestSupport\nimport _Something_SwiftUIHelpers\n"
                   "import Other.SwiftUI\n")
        self.write("AlfonsoTests/Example.swift", "import SwiftUI\n")
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_swift_check_failure_cannot_report_a_pass_under_macos_bash(self):
        self.write("Alfonso/Unreadable.swift", "// line\n")
        (self.root / "Alfonso/Unreadable.swift").unlink()
        (self.root / "Alfonso/Unreadable.swift").symlink_to("missing.swift")
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])

    def test_unbound_variable_in_size_phase_fails_under_macos_bash(self):
        script = self.root / "scripts/prepush.sh"
        marker = "echo '==> hand-written Swift file sizes'"
        self.assertEqual(script.read_text().count(marker), 1)
        script.write_text(script.read_text().replace(
            marker, 'echo "$ALFONSO_UNSET_FOR_TEST"\n' + marker))
        self.git("add", ".")
        self.git("-c", "user.name=Gate Test", "-c", "user.email=gate@example.invalid", "commit", "-qm", "size phase trap probe")
        result = subprocess.run(["/bin/bash", "scripts/prepush.sh", "--fast"], cwd=self.root,
                                env=self.env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
        self.assertIn("the gate stopped before it finished", result.stderr)

    def test_fast_names_commit_and_skips_simulator(self):
        result = self.run_gate("--fast")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("words fixture: check", result.stdout.splitlines())
        self.assertIn("App Store Connect stages fixture", result.stdout)
        self.assertIn(self.git("rev-parse", "HEAD"), result.stdout.splitlines()[-1])
        self.assertIn("tree=clean phase=fast: 0 tests in 0 suites", result.stdout)
        self.assertFalse((self.root / ".cortexkit/internal-docs/claims").exists())

    def test_bad_words_stop_fast_gate_before_simulator(self):
        result = self.run_gate("--fast", WORDS_EXIT="8")
        self.assertEqual(result.returncode, 8, result.stdout + result.stderr)
        self.assertIn("words fixture: check", result.stdout.splitlines())
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
        self.assertFalse((self.root / ".cortexkit/internal-docs/claims").exists())

    def test_testflight_test_failure_stops_gate_before_simulator(self):
        for variable, shown in (("TESTFLIGHT_STAGES_EXIT", "App Store Connect stages fixture"),
                                ("TESTFLIGHT_WRAPPER_EXIT", "release wrapper fixture:")):
            with self.subTest(variable):
                result = self.run_gate(**{variable: "7"})
                self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
                self.assertIn(shown, result.stdout)
                self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
                self.assertFalse((self.root / ".cortexkit/internal-docs/claims").exists())

    def test_fast_runs_only_wrapper_test_classes_that_exist(self):
        result = self.run_gate("--fast")
        [line] = [line for line in result.stdout.splitlines() if line.startswith("release wrapper fixture:")]
        chosen = line.split(":")[1].split()
        self.assertTrue(chosen)
        tests = (ROOT / "scripts/test-release-wrapper.py").read_text()
        for name in chosen:
            self.assertIn(f"\nclass {name}(", tests)

    def test_dirty_tree_refuses_before_generation(self):
        self.write("untracked", "dirty")
        result = self.run_gate("--fast")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("generated", result.stdout)

    def test_allow_dirty_is_labelled(self):
        self.write("untracked", "dirty")
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("tree=dirty", result.stdout.splitlines()[-1])

    def test_ignored_tracked_worker_file_refuses(self):
        self.write(".cortexkit/internal-docs/leak", "not allowed")
        self.git("add", "-f", ".cortexkit/internal-docs/leak")
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("tracked .cortexkit files outside the allowlist", result.stderr)
        self.assertNotIn("generated", result.stdout)

    def test_generation_drift_refuses_before_dependencies(self):
        result = self.run_gate("--fast", DRIFT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("xcodegen changed", result.stderr)
        self.assertNotIn("==> dependency and sample checks", result.stdout)

    def test_allow_dirty_does_not_erase_project_edits(self):
        self.write("Alfonso.xcodeproj/project.pbxproj", "hand edit")
        result = self.run_gate("--fast", "--allow-dirty")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.root / "Alfonso.xcodeproj/project.pbxproj").read_text(), "hand edit")

    def test_first_dependency_failure_stops_fast_phase(self):
        result = self.run_gate("--fast", DEPENDENCY_EXIT="9")
        self.assertEqual(result.returncode, 9)
        self.assertNotIn("path checks", result.stdout)

    def test_outdated_license_list_stops_fast_phase(self):
        result = self.run_gate("--fast", LICENSES_EXIT="1")
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("App Store Connect stages fixture", result.stdout)

    def test_old_xcode_refuses_before_generation(self):
        result = self.run_gate("--fast", XCODE_MAJOR="26")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CI requires stable Xcode 27.0", result.stderr)
        self.assertNotIn("generated\n", result.stdout)

    def test_queued_build_waits_for_its_simulator_before_setup(self):
        # Two occupied slots force the wrapper to put the simulator to rest.
        # The first wait releases one slot. Stop in the setup hook, before
        # the wrapper could launch the real Xcode.
        self.write("alfonso-build-slots/2/pid", str(os.getpid()))
        self.write("bin/sleep", "#!/bin/bash\nrm alfonso-build-slots/1/pid && rmdir alfonso-build-slots/1\n", True)
        self.write("bin/xcrun", '#!/bin/bash\necho "$*" >> steps\n'
                   'if [ "$2" = bootstatus ]; then exit "$BOOT_STATUS"; fi\n', True)
        for status in (0, 1):
            with self.subTest(boot_status=status):
                self.write("alfonso-build-slots/1/pid", str(os.getpid()))
                self.write("steps", "")
                env = dict(self.env, ALFONSO_BUILD_SLOT_ROOT=str(self.root), BOOT_STATUS=str(status),
                           ALFONSO_XCODEBUILD_AFTER_SLOT="echo setup >> steps; exit 1")
                run = subprocess.run(["/bin/bash", ROOT / "scripts/bin/xcodebuild", "test", "-jobs", "1",
                                      "-destination", "platform=iOS Simulator,id=test-device"],
                                     cwd=self.root, env=env, text=True, capture_output=True, timeout=20)
                self.assertNotEqual(run.returncode, 0)
                self.assertFalse((self.root / "alfonso-build-slots/1").exists(), run.stderr)
                expected = ["simctl shutdown test-device", "simctl bootstatus test-device -b"]
                if status == 0:
                    expected.append("setup")
                self.assertEqual((self.root / "steps").read_text().splitlines(), expected, run.stderr)

    def test_busy_test_slot_outlives_the_stale_limit_but_a_silent_slot_does_not(self):
        # A long test run keeps printing to the wrapper. Give the other build
        # the same age but no output. Stop at setup without starting Xcode.
        owner = str(os.getpid())
        self.write(f"alfonso-build-slots/.alive.{owner}", "1")
        self.write("alfonso-build-slots/1/pid", owner)
        self.write("alfonso-build-slots/2/pid", str(os.getppid()))
        slots = self.root / "alfonso-build-slots"
        for slot in ("1", "2"):
            os.utime(slots / slot, (1, 1))
        hook = 'for n in 1 2; do if [ "$(cat alfonso-build-slots/$n/pid)" = "$PPID" ]; then echo "$n" > selected; fi; done; exit 1'
        run = subprocess.run(["/bin/bash", ROOT / "scripts/bin/xcodebuild", "test", "-jobs", "1"],
                             cwd=self.root, env=dict(self.env, ALFONSO_BUILD_SLOT_ROOT=str(self.root),
                                                     ALFONSO_XCODEBUILD_AFTER_SLOT=hook),
                             text=True, capture_output=True, timeout=15)
        self.assertNotEqual(run.returncode, 0)
        self.assertEqual((self.root / "selected").read_text().strip(), "2", run.stderr)
        self.assertEqual((slots / "1/pid").read_text(), owner)

    def test_a_late_exit_cannot_release_another_builds_slot(self):
        # The old job finishes after its slot has been reassigned. A setup
        # failure exercises the same cleanup as the end of a test run.
        owner = str(os.getpid())
        hook = f'mv alfonso-build-slots/1 old; mkdir alfonso-build-slots/1; echo {owner} > alfonso-build-slots/1/pid; exit 1'
        run = subprocess.run(["/bin/bash", ROOT / "scripts/bin/xcodebuild", "test", "-jobs", "1"],
                             cwd=self.root, env=dict(self.env, ALFONSO_BUILD_SLOT_ROOT=str(self.root),
                                                     ALFONSO_XCODEBUILD_AFTER_SLOT=hook),
                             text=True, capture_output=True, timeout=15)
        self.assertNotEqual(run.returncode, 0)
        self.assertTrue((self.root / "old/pid").exists(), run.stderr)
        current = self.root / "alfonso-build-slots/1/pid"
        self.assertTrue(current.exists(), "The previous job deleted its successor's claim")
        self.assertEqual(current.read_text().strip(), owner)

    def test_full_gate_reports_counts_and_releases_claim(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("phase=full: 12 tests in 3 suites", result.stdout.splitlines()[-1])
        self.assertIn("software keyboard: 2 tests in 1 suite", result.stdout.splitlines()[-1])
        self.assertIn("12 tests in 3 suites (10 passed, 2 skipped)", result.stdout.splitlines()[-1])
        self.assertIn("2 tests in 1 suite (2 passed, 0 skipped)", result.stdout.splitlines()[-1])
        self.assertEqual((self.root / ".cortexkit/internal-docs/claims").read_text(), "claim\nrelease\n")

    def test_a_passing_headline_cannot_hide_a_missing_result_or_phase(self):
        for omission in ("OMIT_RESULT", "OMIT_KEYBOARD"):
            with self.subTest(omission=omission):
                result = self.run_gate(**{omission: "1"})
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])

    def test_suite_exit_overrules_passing_summary(self):
        result = self.run_gate(SUITE_EXIT="7")
        self.assertEqual(result.returncode, 7)
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
        self.assertIn("12 tests in 3 suites", result.stdout.splitlines()[-1])
        self.assertIn("release", (self.root / ".cortexkit/internal-docs/claims").read_text())

    def test_full_gate_marks_the_simulator_it_claimed(self):
        result = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / ".cortexkit/internal-docs/suite-simulator").read_text(), "fake-udid 1\n")

    def test_failed_claim_does_not_run_suite(self):
        result = self.run_gate(CLAIM_EXIT="8")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("12 tests", result.stdout)

    def test_an_unbound_variable_under_macos_bash_fails_the_gate(self):
        # macOS's /bin/bash 3.2 exits 0 when `set -u` meets an unbound variable
        # while an EXIT trap is set; the gate must still report a failure.
        self.write("scripts/build-env.sh", "echo \"$ALFONSO_UNSET_FOR_TEST\"\n")
        self.git("add", ".")
        self.git("-c", "user.name=Gate Test", "-c", "user.email=gate@example.invalid", "commit", "-qm", "unbound")
        result = subprocess.run(["/bin/bash", "scripts/prepush.sh"], cwd=self.root,
                                env=self.env, text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("PREPUSH failed", result.stdout.splitlines()[-1])
        self.assertNotIn("12 tests", result.stdout)


class SimulatorRuntimeTests(unittest.TestCase):
    def status(self, device, supported):
        phone = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro'
        tablet = 'com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M3'
        prefix, model = ('Pool', phone) if device == 'iphone' else ('iPad Pool', tablet)
        runtimes = [{
            'identifier': 'limited', 'name': 'iOS 27.2', 'version': '27.2', 'isAvailable': True,
            'supportedDeviceTypes': [{'name': 'iPhone Duo'}],
        }]
        if supported:
            runtimes.append(dict(runtimes[0], identifier='general', supportedDeviceTypes=[
                {'name': 'iPhone 17 Pro', 'identifier': phone},
                {'name': 'iPad Air 11-inch (M3)', 'identifier': tablet},
            ]))
        devices = [{'name': f'Alfonso 27.2 {prefix} {i}', 'deviceTypeIdentifier': model,
                    'udid': f'general-{i}', 'isAvailable': True} for i in range(1, 5)]
        with tempfile.TemporaryDirectory() as folder:
            stub = Path(folder) / 'xcrun'
            stub.write_text('''#!/bin/bash
case "$*" in
  'simctl list runtimes --json') echo "$RUNTIMES" ;;
  'simctl list devices --json') echo "$DEVICES" ;;
  *) touch "$ALFONSO_SIM_CLAIM_ROOT/unexpected"; exit 1 ;;
esac
''')
            stub.chmod(0o755)
            env = dict(os.environ, PATH=folder + os.pathsep + os.environ['PATH'],
                       ALFONSO_SIM_CLAIM_ROOT=folder, ALFONSO_SIM_RUNTIME='27.2', ALFONSO_SIM_DEVICE=device,
                       RUNTIMES=json.dumps({'runtimes': runtimes}), DEVICES=json.dumps({'devices': {'general': devices}}))
            result = subprocess.run(['bash', 'scripts/claim-simulator.sh', 'status'], cwd=ROOT, env=env,
                                    capture_output=True, text=True)
            self.assertFalse((Path(folder) / 'unexpected').exists(), 'tried to create or boot a different device')
            return result

    def test_device_specific_runtime_does_not_hide_the_compatible_one(self):
        for device in ('iphone', 'ipad'):
            with self.subTest(device=device):
                result = self.status(device, supported=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('slot 1  general-1  free', result.stdout)

    def test_unsupported_runtime_is_not_reported_as_a_busy_pool(self):
        result = self.status('iphone', supported=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('iPhone 17 Pro', result.stderr)
        self.assertIn('27.2', result.stderr)


class SwiftResultTests(unittest.TestCase):
    def test_a_log_that_cannot_be_counted_takes_xcodes_complete_record(self):
        from swift_results import counts, from_xcode

        # Diagnostics of the app stand in the middle of result lines and the other way round.
        warning = '2026-12-17 15:09:53.323086+0100 Alfonso[49918:164914802] interrupted'
        summary = '✔ Test run with 3 tests in 1 suite passed after 2 seconds.\n'
        log = (f'✔ T{warning}\nest first() passed after 1 second.\n{warning[:30]}✔ Test second() passed after 1 second.\n{warning[30:]}\n'
               '➜ Test last() skipped: requires keyboard\n' + summary)
        def case(name, result='Passed'):
            return dict(name=name, nodeIdentifier='Example/' + name, nodeType='Test Case', result=result)
        def plan(children):
            return dict(testNodes=[dict(nodeType='Test Plan', result='Passed', children=children)])

        why = dict(name='Test skipped', nodeType='Failure Message')
        rows = [case('first()'), case('second()'), dict(case('last()', 'Skipped'), children=[why])]
        with self.assertRaises(ValueError):
            counts(log)
        repaired = log + from_xcode(log, plan(rows))
        self.assertTrue(repaired.startswith(log))
        self.assertEqual(counts(repaired), '3 tests in 1 suite (2 passed, 1 skipped)')
        for bad in [rows[:-1], rows + rows[:1], rows + [case('other()')], rows[1:] + [case('first()', 'Failed')],
                    [dict(rows[0], children=[dict(nodeType='Arguments', result='Failed')]), *rows[1:]],
                    [dict(rows[0], children=[dict(nodeType='Failure Message')]), *rows[1:]]]:
            with self.subTest(rows=bad), self.assertRaises(ValueError):
                from_xcode(log, plan(bad))
        for bad in [log + '✘ Test first() failed\n', log + summary, log.replace(summary, '')]:
            with self.subTest(log=bad), self.assertRaises(ValueError):
                from_xcode(bad, plan(rows))
        with self.assertRaises(ValueError):
            counts('✘ Test first() recorded an issue\n' + repaired)

    def test_a_declared_known_issue_is_a_pass(self):
        from swift_results import counts, from_xcode

        # Swift Testing marks these with another sign than "✔". Seen in a full check of 27 Dec 2026.
        log = ('━ Test first() recorded a known issue at Example.swift:7:9: Expectation failed: isReady\n'
               '━ Test first() passed after 1 second with 1 known issue.\n✔ Test second() passed after 1 second.\n'
               '━ Test run with 2 tests in 1 suite passed after 2 seconds with 1 known issue.\n')
        self.assertEqual(counts(log), '2 tests in 1 suite (2 passed, 0 skipped)')
        first = dict(name='first()', nodeIdentifier='Example/first()', nodeType='Test Case', result='Expected Failure',
                     children=[dict(name='Expectation failed: isReady', nodeType='Failure Message')])
        second = dict(name='second()', nodeIdentifier='Example/second()', nodeType='Test Case', result='Passed')
        tree = dict(testNodes=[dict(nodeType='Test Plan', result='Expected Failure', children=[first, second])])
        self.assertEqual(counts(log.replace('✔ Test sec', '✔ Test s') + from_xcode(log, tree)), '2 tests in 1 suite (2 passed, 0 skipped)')
        with self.assertRaises(ValueError):
            counts('✘ Test first() recorded an issue\n' + log)

    def test_incomplete_or_retried_runs_do_not_pass(self):
        from swift_results import counts

        success = "✔ Test sample() with 1 test case passed after 1 second.\n"
        summary = "✔ Test run with 1 test in 1 suite passed after 1 second.\n"
        self.assertEqual(counts(success + summary), "1 test in 1 suite (1 passed, 0 skipped)")
        # Every test bundle that runs has a summary of its own.
        self.assertEqual(counts((success + summary) * 2), "2 tests in 2 suites (2 passed, 0 skipped)")
        for text in ["➜ Test sample() skipped.\n" + summary, success, summary,
                     success + summary * 2, success * 2 + summary,
                     "✘ Test sample() recorded an issue\n" + success + summary]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                counts(text)


class SoftwareKeyboardResultTests(unittest.TestCase):
    PENDING = "pending()"
    SENT = "sent(turns:)"
    PASSED = (
        "✔ Test pending() passed after 1 second.\n"
        "\u200b✔ Test sent(turns:) with 2 test cases passed after 2 seconds.\n"
        "✔ Test run with 2 tests in 1 suite passed after 3 seconds.\n"
    )

    def run_check(self, text, *filters):
        scratch = ROOT / "target/scratch"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as work:
            log = Path(work) / "test.log"
            log.write_text(text)
            return subprocess.run(
                [sys.executable, "-B", str(ROOT / "scripts/check-software-keyboard-results.py"), str(log), *filters],
                text=True, capture_output=True,
            )

    def test_parameterized_pass_line_uses_full_signature_and_ignores_summary(self):
        result = self.run_check(self.PASSED, f"-only-testing:Tests/Suite/{self.PENDING}",
                                f"-only-testing:Tests/Suite/{self.SENT}")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_signature_fails_even_when_other_filters_pass(self):
        result = self.run_check(self.PASSED, f"-only-testing:Tests/Suite/{self.PENDING}",
                                f"-only-testing:Tests/Suite/{self.SENT}", "-only-testing:Tests/Suite/sent()")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected sent() to pass once; found 0 passes", result.stderr)

    def test_rejects_the_current_skip_marker_even_after_all_expected_passes(self):
        result = self.run_check(self.PASSED + "\u200b\u200b➜ Test another() skipped: no keyboard.\n",
                                f"-only-testing:Tests/Suite/{self.PENDING}",
                                f"-only-testing:Tests/Suite/{self.SENT}")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("skipped another()", result.stderr)

    def test_rejects_skipped_duplicated_and_unexpected_functions(self):
        result = self.run_check(self.PASSED + "✔ Test pending() passed after 1 second.\n"
                                "↷ Test sent(turns:) skipped.\n"
                                "✔ Test unexpected() passed after 1 second.\n",
                                f"-only-testing:Tests/Suite/{self.PENDING}",
                                f"-only-testing:Tests/Suite/{self.SENT}",
                                f"-only-testing:Tests/OtherSuite/{self.SENT}")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected pending() to pass once; found 2 passes", result.stderr)
        self.assertIn("duplicate function signature in the list: sent(turns:)", result.stderr)
        self.assertIn("skipped sent(turns:)", result.stderr)
        self.assertIn("unexpected pass: unexpected()", result.stderr)


class FailClosedTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("fail_closed", ROOT / "scripts/check-fail-closed.py")
        assert spec is not None and spec.loader is not None
        self.check = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.check)

    def test_a_trap_without_the_flag_is_refused(self):
        text = "#!/usr/bin/env bash\nset -euo pipefail\ntrap cleanup EXIT\n"
        self.assertEqual(len(self.check.problems("scripts/x.sh", text)), 3)

    def test_a_fail_closed_trap_passes(self):
        text = ("#!/usr/bin/env bash\nset -euo pipefail\nfinished=0\n"
                "cleanup() { [ \"$finished\" != 1 ] && exit 1; }\ntrap cleanup EXIT\nfinished=1\n")
        self.assertEqual(self.check.problems("scripts/x.sh", text), [])

    def test_scripts_without_nounset_or_a_trap_are_ignored(self):
        self.assertEqual(self.check.problems("a.sh", "#!/bin/bash\ntrap x EXIT\n"), [])
        self.assertEqual(self.check.problems("b.sh", "#!/bin/bash\nset -u\ntrap - EXIT\n"), [])

    def test_every_tracked_script_is_fail_closed(self):
        self.assertEqual(self.check.main(), 0)


class NestedMacroTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("nested_macros", ROOT / "scripts/check-nested-macros.py")
        assert spec is not None and spec.loader is not None
        self.check = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.check)

    def test_a_check_inside_the_same_check_is_found_by_its_line(self):
        self.assertEqual(self.check.nested("let a = 1\nlet b = try #require(f(\n    try #require(c)))\n"), [2])
        self.assertEqual(self.check.nested('#expect(a, "\\(#expect(b))")'), [1])

    def test_texts_comments_and_neighbours_are_not_taken_for_one(self):
        for source in ('#expect(try #require(a) == b)', '#expect(a == "#expect(")', '#expect(a == #"C:\\"#)\n#expect(b == #"\""#)',
                       '#expect(a, "\\(b("x")) (")\n#expect(c)', '#expect(a.contains(/f\\(x/))\n#expect(b)', '#expect(a) // (\n#expect(b)'):
            self.assertEqual(self.check.nested(source), [], source)

    def test_a_check_of_nothing_but_a_call_with_a_key_path_is_found(self):
        self.assertEqual(self.check.rethrowing('let a = 1\n#expect(!page.options.contains(where: \\.allows))\n'), [2])
        self.assertEqual(self.check.rethrowing('try #require(all.allSatisfy(\\.isOpen), "why")'), [1])
        for source in ('#expect(a.contains { $0.allows })', '#expect(a.map(\\.id) == b)', '#expect(a.contains(where: \\.x) && b)', '#expect(a.filter(\\.x).count == 1)'):
            self.assertEqual(self.check.rethrowing(source), [], source)

    def test_a_check_that_can_never_fail_is_found(self):
        optional = self.check.optional_parameters(
            "func take(computer: String, session: UInt64, kind: Kind?) -> Bool {\nfunc opens(_ one: Kind?) throws -> Bool {\n"
            "func plain(_ one: Kind) -> Bool {\nfunc found(_ one: Kind?) -> Int {")
        self.assertEqual(optional, {("take", "kind"), ("opens", "_")})
        for source in ('#expect(!gate.take(computer: a, session: 1, kind: .init(module: m, code: "x")))', 'try #require(a.b.opens(.init(c)), "why")'):
            self.assertEqual(self.check.blind("let a = 1\n" + source, optional), [2], source)
        for source in ('#expect(gate.take(computer: a, session: 1, kind: Kind(module: m)))', '#expect(a.plain(.init(c)))', '#expect(a.opens(.north))',
                       '#expect(a.opens(b))\nlet c = d.opens(.init(c))'):
            self.assertEqual(self.check.blind(source, optional), [], source)


if __name__ == "__main__":
    unittest.main()
