# Testing

The suite is Swift Testing, in one test bundle for each area (`AlfonsoTests/<Area>/`), run on an iOS simulator. One script, `scripts/run-suite.sh`, defines what a green run is for every caller, local or CI, and it gates every landing on `main` (see [CONTRIBUTING.md](../CONTRIBUTING.md#landing-on-main)). A TestFlight release doesn't run it; the shipped commit passes it before it lands on `main` (see [Releasing](releasing.md)). This guide covers running it, the simulator pool, fixture verification, mutation checks, and what CI runs.

## Where a test goes

- **A suite goes into the folder of its area,** such as `AlfonsoTests/ChatA/` or `AlfonsoTests/Rooms/`. Every folder is a bundle of its own, so a change to one suite compiles that area only. Two halves of one area (`ChatA`, `ChatB`) exist only to keep a bundle small; put a new suite into the smaller one.
- **What suites of two areas need goes into `AlfonsoTestSupport/`,** a framework that every bundle links: sample readers, scripted computers, waits. A bundle can't use another bundle's files. Helpers for one area stay in its folder. A change to the shared framework compiles all bundles again.
- **Samples and references stay in `AlfonsoTests/Fixtures/`** and are read from the source folder: `TestFolders.fixtures`, `TestFolders.tests` and `TestFolders.repository` lead there, wherever the test file lies.
- **A filter names the suite.** `scripts/run-suite.sh RootRouterTests` and the older form `-only-testing:AlfonsoTests/RootRouterTests` both find its bundle (`scripts/test_bundles.py`). Only the named bundles are built, through a scheme of their own that `scripts/narrow-scheme.py` writes for the run. Whether the other bundles still compile after a change of an interface, only a full run says.

## Prerequisites

- macOS with Xcode and an iOS simulator runtime. CI builds with Xcode 27.3, and a release archives with the Xcode selected on the macOS machine that builds it. The simulator pool asks for iOS 26.5 by default.
- `xcodegen`, which generates `Alfonso.xcodeproj` from `project.yml`, and `python3`.
- A checkout of `cortexkit/subconscious` beside this one. `project.yml` takes the transport SDK as a local Swift package at `../subconscious/clients/subc-client-swift`, so nothing builds without it.
- Git access to `cortexkit/avatar`, which Swift Package Manager fetches for `AvatarKit`.

## Run the suite

Run `scripts/prepush.sh --fast` on the clean committed tree before handing over a change, plus the filtered suites affected by the change. The full `scripts/prepush.sh` gate runs the same fast checks first, then the simulator suite; it is for the merged batch. The fast checks enforce the [absolute app-target import rule](architecture.md#rules-that-bite), check that the generated project is current, and [verify fixture checksums and source pins](#fixture-sources). `python3 scripts/test-prepush.py` tests the shell gate itself, including refusal of SwiftUI-family imports. The gate's final line names the commit and Swift Testing counts; paste it into the delivery report. `--allow-dirty` is for iteration, not clean-commit approval.

```sh
scripts/run-suite.sh
```

The script generates the project, claims a pool simulator, runs `xcodebuild test` for the `Alfonso` scheme in Debug, and releases the simulator on exit. It reports passes and skips separately for each phase, for example `12 tests in 3 suites (10 passed, 2 skipped)`. It exits 0 only when all of these hold:

- `xcodebuild` succeeded;
- at least one test passed and the passes and skips account for the full Swift Testing total;
- no test failed or recorded an issue anywhere in the log, even if a retry later passed.

On failure it exits 1, prints up to twelve failure lines and the path of the full log.

The full suite is built once and then runs on four pool simulators at the same time, since nearly every test runs on the main thread and one simulator uses little more than one core. `scripts/test-shards.py` plans the parts from the times in `scripts/suite-seconds.json`: three parts name their suites, and the fourth runs everything they don't name, so a suite that nobody listed still runs. A suite always stays in one part. With fewer free simulators there are fewer parts. The times only decide how even the parts are; take new ones from a full run now and then with `scripts/test-shards.py learn`. For named suites the run stays on one simulator unless `ALFONSO_TEST_PARTS` asks for more. `scripts/test-suite-parts.py` tests the plan and the adding up.

The simulator shares its general pasteboard with the clipboard of the computer running it, so no test reads or writes it. Reading it can also hang a test run: iOS may stop to ask for paste permission, and nobody answers in a test host. Copy-action tests inject a private named pasteboard and remove it afterwards. Paste tests put their items on a private pasteboard too, and catch the composer's ordinary text paste through its `ordinaryPaste` hook before UIKit would read the general pasteboard. A source-scan test (`PasteboardSafetyTests`) fails on any general-pasteboard access in the tests.

| Variable | Effect |
|---|---|
| `DEVELOPER_DIR` | The Xcode to use. Unset, the script uses the selected Xcode, or `/Applications/Xcode.app` when the selection has no `simctl`. |
| `SIM_UDID` | Run on this simulator instead of claiming one. You must own it exclusively. |
| `ALFONSO_SIM_DEVICE=ipad` | Claim an iPad when using the pool. Unset or `iphone` claims an iPhone. |
| `ALFONSO_SIM_POOL=0` | Skip the pool and use an available iPhone, preferring the runtime that matches the Xcode SDK. CI sets this. |
| `ALFONSO_TEST_PARTS` | On how many pool simulators the tests run at once. Unset, 4 for the full suite and 1 for named suites. |
| `ALFONSO_SIMSLIM` | The path of [simslim](https://github.com/MobAI-App/simslim). Set, a pool simulator is booted without the background services that no test needs, which saves about 3 GB of memory. They stay off until `simslim off <udid>`. |
| `TEST_LOG` | Where to write the `xcodebuild` log. Defaults to a temporary file. |
| `DERIVED_DATA` | Passed to `xcodebuild` as `-derivedDataPath`. Unset, the suite uses its own folder inside the checkout, `DerivedData/suite` (ignored by git), which is removed with the checkout. An app-only build in Xcode's default folder leaves a stale `SubcFed.swiftmodule` that a later test build would compile against. |
| `ALFONSO_FRAME_PNGS` | Exported to the tests as `TEST_RUNNER_ALFONSO_FRAME_PNGS` (default `0`). |

To run an affected suite locally, pass its exact suite type to the runner. A source file may declare more than one suite, and source-scan tests in other files may read the changed code. Pass a filter for each affected suite.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
source scripts/build-env.sh
scripts/run-suite.sh "-only-testing:AlfonsoTests/RootRouterTests" \
  "-only-testing:AlfonsoTests/HostedNavigationTests"
```

A single Swift Testing function needs its trailing `()`, for example `"-only-testing:AlfonsoTests/RootRouterTests/homeWaitsForTheWarmUpOnlyUntilOneHasFinishedOnThisInstall()"`. Use the Swift Testing summary for the verdict, not XCTest's `Executed 0 tests` line.

Tests that need the on-screen keyboard use `ALFONSO_SOFTWARE_KEYBOARD_TESTS=1` in the test process. To add one, put its full `-only-testing:Target/Suite/function()` identifier (including any argument labels) on its own line in [`scripts/software-keyboard-tests.txt`](../scripts/software-keyboard-tests.txt). Use a distinct function signature for each entry: Swift Testing prints the signature but not the suite path on each test result. A full run always runs that list as a second phase on the same simulator, with the hardware keyboard disconnected until the phase finishes, and reports a separate Swift Testing summary. Add `--software-keyboard` to a filtered run to include the phase, or run `scripts/run-suite.sh --software-keyboard` to run only the listed tests.

To save review pictures, run `TEST_RUNNER_MOCK_RENDER_DIR=/path/to/renders scripts/run-suite.sh -only-testing:AlfonsoTests/<Suite>`; xcodebuild passes `TEST_RUNNER_`-prefixed variables to the test process. Tests that previously wrote to the checkout's research or investigations folders now write to named subfolders of that directory; other mock-render tests write directly there. For before-and-after Markdown table pictures, run twice with different `TEST_RUNNER_MOCK_RENDER_DIR` values.

## Hosted UIKit tests and references

Hosted tests mount the actual controllers in a `UIWindow` and can supply fixture clients instead of a paired computer. `RootRouterTests` and `HostedNavigationTests` exercise the real root and sheet navigation, including which screen receives a push or back action. `SceneLifecycleTests` covers the app and scene delegates and the DEBUG fixture that opens home, every menu section, the bell, and a destination of each root route type.

`AlfonsoTestSupport/UIKitComparison.swift` compares the mounted window with the checked-in `.ax.json` references under `AlfonsoTests/Fixtures/uikit-port/`. It checks visible labels for truncation, including button titles; only text visibly cut in the original belongs in a reference's truncation exceptions. Commit the accessibility captures and their notes, not PNGs. The comparison works without a reference PNG and writes a pixel diff when a local one is present. Set `TEST_RUNNER_ALFONSO_UIKIT_PORT_REFERENCE_PNG_DIR` to the folder holding reference pictures to compare against them.

Accessibility and pixels do not prove that controls receive touches. For changed screens, hit-test the hosted window at visible control centres (as `RootRouterTests` does for home) or verify the controls on a running fixture. For text entry, verify that typing leaves the field focused and the keyboard up. Capture overlays while visible and check their placement, and review the pictures for truncation, colour and disabled states. Exercise scroll views with enough rows to reach the bottom, so a safe-area gap cannot hide behind an empty list.

PDFKit looks for text and form fields in every visible page of a hosted PDF, on a background queue, and keeps the document until it has finished, which takes seconds in the simulator. A test that checks a closed PDF is released must stop that first, as the release tests in `PDFReaderTests` do with `PDFPageAnalysisBlocker`; otherwise it times PDFKit rather than the app.

## The simulator pool

Two callers installing onto one simulator kill each other's runs: an install replaces the app and terminates the running instance, which reads as a flake in the victim's own test. `scripts/claim-simulator.sh` hands out one simulator per caller.

```sh
scripts/claim-simulator.sh claim <owner>     # prints a booted UDID
scripts/claim-simulator.sh release <owner>   # shuts it down and frees the slot
scripts/claim-simulator.sh status            # lists slots and holders
```

- The default pool has four `iPhone 17 Pro` devices named `Alfonso <runtime> Pool <n>`. The iPad pool has one `iPad Air 11-inch (M3)` named `Alfonso <runtime> iPad Pool 1`. Pool devices are created on demand and kept between claims.
- `ALFONSO_SIM_RUNTIME` picks the iOS runtime (default `26.5`). Pools and claims are separate by runtime and by device kind. When the requested runtime is not installed, the newest available one is used.
- A claim is an atomic `mkdir` under `alfonso-sim-claims/<runtime>/` for iPhones or `alfonso-ipad-sim-claims/<runtime>/` for iPads. Both are in the user's temp folder as `getconf DARWIN_USER_TEMP_DIR` names it, not in `$TMPDIR`. A worker's sandboxed shell gets a new `$TMPDIR` on every call and loses it when the call ends, so a claim kept there would last one call and protect nothing. `ALFONSO_SIM_CLAIM_ROOT` overrides the folder. An owner that already holds a slot gets the same slot back. A claim older than 90 minutes is reclaimed.
- When the selected pool is full, `claim` exits 1 and says so; `status` names the holders.

For iPad renders or references, claim from the pool. Workers must not create or delete their own simulators. Use the same device kind and runtime for claim, status and release:

```sh
owner="ipad-reference-$$"
UDID=$(ALFONSO_SIM_DEVICE=ipad scripts/claim-simulator.sh claim "$owner")
ALFONSO_SIM_DEVICE=ipad scripts/claim-simulator.sh status
# Use "$UDID" for the render or reference, then release the slot.
ALFONSO_SIM_DEVICE=ipad scripts/claim-simulator.sh release "$owner"
```

Always release what you claim. `scripts/run-suite.sh` and `scripts/mutation-check.sh` release their own claims on exit.

## Fixture sources

Swift tests read the held samples under `AlfonsoTests/Fixtures/`, not the source repositories. The `samplePins` section of `project.yml` names the tagged source for each byte-exact copy. `python3 scripts/check-sample-pins.py` checks the held `SHA256SUMS` manifests and uses sibling clones to verify the pinned tag IDs, commits, and file bytes against Git's blob IDs.

Without sibling clones, run `python3 scripts/check-sample-pins.py --fetch <folder>` to fetch just the public pinned tags and their trees into bare repositories, without downloading file contents. `prefrontal-archive` and `cortexkit-cloud` are private: `--fetch` skips both, and the local check skips either if its clone is missing. The check reports how many sets it did not compare with each private source. Their held checksums and Swift tests still run without access to those repositories.

A few sets are changed or partial copies. They are checked against their own `SHA256SUMS` here and aren't pinned to a source.

## From a sandboxed worker

A Fonso's worker runs inside a macOS sandbox, and macOS refuses to start a sandbox inside another whose profile has even one deny rule, as a worker's always does. Xcode starts its own sandboxes for package manifests, package plugins and Swift macros, so inside a worker every build fails with `sandbox_apply: Operation not permitted`. `scripts/build-env.sh`, which `scripts/run-suite.sh` and `scripts/mutation-check.sh` source, checks for that refusal and only then turns Xcode's sandboxes off; the worker's own sandbox still bounds what those steps can do. A worker also can't read GitHub credentials, so there packages resolve only from the local package cache, at the versions the project already pins. On a developer's macOS machine and on CI nesting works, so these scripts build as before.

A worker's shell also gets a new `$TMPDIR` on every call, so state that has to outlive one call can't live there. That is why simulator claims are kept in the per-user temp folder instead (see [The simulator pool](#the-simulator-pool)).

`scripts/build-env.sh` puts `scripts/bin` first on `PATH`. Its `xcodebuild` wrapper admits two builds at a time per user, including runs under `timeout`. It stores slots and queue tickets in the per-user temporary folder unless `ALFONSO_BUILD_SLOT_ROOT` names another. Only the oldest live ticket can take a slot. The wrapper drops tickets whose process is gone or that have not been updated for a minute.

A waiter can reclaim a slot if the owner process is gone, its process ID is still missing after a minute, or the slot is over 45 minutes old. **A test run that has produced output in the last five minutes keeps its slot even after 45 minutes.** Reclaiming a slot does not stop the old process. A late exit cannot release the new owner's slot.

A test that waits for something that never comes doesn't cost the run. When no test has printed a line for five minutes (eight on GitHub), the wrapper saves the app's stacks as `stuck-*.sample.txt` beside the logs and ends the app (`scripts/lib/stuck-test.sh`). Xcode counts that test as failed and goes on with the next one. After five such tests, or when there is no app to end, the whole run stops.

For `test` and `test-without-building`, the wrapper stops a run that falls silent for a minute after the Swift Testing summary and uses the summary’s verdict. This handles sandboxed runs where Xcode cannot signal the simulator’s test runner. Five minutes of silence during a test fails the run and reports the last test that started.

## Proving a fix

A passing test proves nothing if it would also pass without the fix. For a bug fix, show once that the new test fails on the code before the fix. `scripts/mutation-check.sh <file> <old-text-file> <new-text-file> [expected-test]` replaces one passage of the file (the fixed code) with another (the code before the fix), runs the tests, and restores the file from a copy outside the working tree whatever happens. It exits 0 when the named test failed, 3 when no test failed, 4 when a different test failed, and 2 when it couldn't run the check.

## What CI runs

**Tests** ([`.github/workflows/tests.yml`](../.github/workflows/tests.yml)) runs on GitHub's own machines on every push to `main`, `train/**` and `try/**`, and daily at 04:23 UTC. The daily run exists because the app builds against the SDK's default-branch tip, so a commit that was green can turn red with no change here. Runs are grouped per ref; a newer push to the same ref cancels the older run.

It has three kinds of jobs. One macOS machine alone would take hours, so the tests are spread:

- **checks** (Linux) compares the held samples with their public sources and tests the checking scripts themselves.
- **build** (macOS, Xcode 27.3) checks out `cortexkit/subconscious` beside this repository, builds the app and its tests once with `scripts/ci-suite.sh build`, and passes them on.
- **tests** (macOS 26, 13 machines) runs what was built: twelve parts of the suite on an iOS 26.5 iPhone simulator, planned by `scripts/test-shards.py`, and the tests that need the on-screen keyboard. The simulator runs without the background services that no test needs (`scripts/lib/slim-simulator.sh`), because these machines have only 7 GB of memory.

The job **suite** is green only when all of them are. Each machine uploads its log, and the stacks of a test that got stuck.

A page that differs from its recording is uploaded, too, as a picture and as its accessibility elements. If the page changed on purpose, `scripts/take-changed-pages.sh <run-id>` downloads the pictures to look at, and with the names of the pages it takes them as the new recordings.

This workflow is the gate for landing on `main` through `scripts/train-push.sh`. See [CONTRIBUTING.md](../CONTRIBUTING.md#landing-on-main).

To follow a run from a terminal, `scripts/watch-ci.sh [run-id|sha]` watches the run for the given commit (default `HEAD`) and exits non-zero as soon as any job fails.

### Narrowing the suite gate

`scripts/run-suite.sh` forwards the test filters to `xcodebuild test`, so a claimed simulator can use the same summary and failure checks for an affected-suite run:

```sh
owner="pairing-check-$$"
udid=$(scripts/claim-simulator.sh claim "$owner" $$)
trap 'scripts/claim-simulator.sh release "$owner"' EXIT
SIM_UDID="$udid" scripts/run-suite.sh -only-testing:AlfonsoTests/StoredFedSettingsTests
```

The serialized `StoredFedSettingsTests` parent binds an isolated preferences suite as well as isolated sender keys for each test. Shared-preferences tests inject separate App Group and operational fallback suites; they never open the real App Group defaults or container.
