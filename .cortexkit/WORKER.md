# Worker guide: alfonso-ios

This is an iOS app. Its builds and tests need Xcode and an iOS simulator, so a worker runs them on this Mac, never on the build server. The full suite runs on GitHub for every commit that is to land.

## Gates: builds and tests

- **Run locally, never on a remote runner.** Don't pass the bash tool's `runon` parameter for Swift builds or tests. The Linux build server (`runon: linux`) has no Xcode, and the macOS runner (`runon: macos`) has no Xcode or simulator, so a Swift build or test sent there fails without testing anything.
- **Setup, in each Bash shell:** `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, then `source scripts/build-env.sh` (it needs Bash). It sets `IBToolNeverDeque=1` and puts a wrapper in front of `xcodebuild`. The wrapper waits for one of two shared build slots, and stops a test run that hangs after printing its summary.
- **Simulator:** claim one with `UDID=$(scripts/claim-simulator.sh claim <label>)` and release it with `scripts/claim-simulator.sh release <label>` when done. Never use a simulator another run holds. Each runtime has a pool of four iPhones and a separate pool of one iPad: iOS 26.5 by default, or iOS 27 with `ALFONSO_SIM_RUNTIME=27.0`. If one runtime's pool is full, try the other, then retry every 60 seconds yourself. Don't ask your parent engineering agent to find you a slot.
- **iPad renders or references:** use `UDID=$(ALFONSO_SIM_DEVICE=ipad scripts/claim-simulator.sh claim <label>)`, or set `ALFONSO_SIM_DEVICE=ipad` on `scripts/run-suite.sh` to have it claim and release for you. Pass the same device and runtime settings to `status` and `release` as to `claim`. Never create or delete your own simulator.
- **Hold a simulator only while a run is going.** This Mac is shared with the whole fleet, and every booted simulator costs it CPU. Batch your test runs, then release the claim and shut the simulator down (`xcrun simctl shutdown <udid>`) as soon as each batch ends. Never hold a claim while you write code.
- **Real taps and screen reads on a simulator:** use AXe (`axe`, or `/opt/homebrew/bin/axe`). `axe describe-ui --udid <UDID>` prints the accessibility tree with frames, `axe tap -x <x> -y <y> --udid <UDID>` taps a point, and `axe tap --label <label> --udid <UDID>` taps an element by its label. Use it when a check needs a touch UIKit itself handles, such as a tap outside a popover; a hosted test's hit-test is not a real tap. Read the tree to confirm you're on the expected screen before every tap.
- **Tests:** `scripts/run-suite.sh "-only-testing:AlfonsoTests/<Suite>"`, one filter per suite you touched. A single test needs trailing parentheses: `AlfonsoTests/<Suite>/<test>()`. Never run the full suite or the full `scripts/prepush.sh`: the parent runs the full gate once, over several merged deliveries. A filtered run that takes more than about 15 minutes means the filter is too broad.
- **On-screen keyboard tests:** `ALFONSO_SOFTWARE_KEYBOARD_TESTS=1` enables tests or assertions that need the real on-screen keyboard. Add each such test's full `-only-testing:` identifier on its own line in `scripts/software-keyboard-tests.txt`. The full suite runs this list separately using the tracked `scripts/simulator-hardware-keyboard.swift` helper to disconnect and reconnect the claimed simulator's hardware keyboard. Add `--software-keyboard` to a filtered run to include the phase, or pass it alone to run only the list.
- **A failure that looks unrelated:** rerun that one test by name on your base commit, never the suite, and report both results.
- **Verdict:** take it from the swift-testing line `Test run with N tests in M suites passed|failed`, never from XCTest's "Executed 0 tests". In a sandboxed shell, `xcodebuild test` may print that line and then hang. The wrapper stops it after a quiet minute, and that line's verdict stands.
- **Project file:** after adding or moving files, regenerate it with `xcodegen generate`. Never edit `Alfonso.xcodeproj` by hand.
- **Release builds for measuring:** add `SWIFT_COMPILATION_MODE=singlefile` and `-jobs 4` to the Release flags (`-configuration Release ENABLE_TESTABILITY=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG`). Release's default whole-module optimisation compiles the entire app in one compiler process. One such build reached 14.7 GB of memory and 18 minutes on one core, slowing the whole Mac. Single-file mode keeps `-O`, so the code you measure is the same. If a measuring build would still take more than about 10 minutes, measure on a Debug build with signposts around each step you suspect (for example a read, a layout pass, or drawing an image) and say so: which step takes the time matters more than the absolute numbers.
- **Stale SubcFed build output:** if a build fails because a SubcFed member doesn't exist, although the SubcFed source has it, the build reused an older compiled copy. Delete that run's derived data folder and build again.

## Code rules

- **UIKit port references:** Commit accessibility references only. Render before PNGs from the commit you start the port from, before editing the screen, and keep them under `.cortexkit/internal-docs/uikit-port/` as review artifacts.
- **No SwiftUI:** the app and both extensions are UIKit only. `scripts/prepush.sh --fast` refuses any import of `SwiftUI`, `SwiftUICore`, `Charts`, or a module beginning with `_` and ending in `_SwiftUI` in `Alfonso/`, `AlfonsoShare/` and `AlfonsoNotificationService/`, with no exceptions. Use UIKit for all UI; `AVKit` and `PhotosUI` are allowed.
- **Source-scan tests:** before deleting, renaming or rewriting any existing line, search the whole repository, `AlfonsoTests` included, for its exact text. Source-scan tests match code text, and they often live in suites your filter doesn't select.
- Hand-written files stay under 5,000 lines; split by area before adding more.
- **Proofs:** a bug fix gets one test that fails without the fix. Feature work gets no mutation runs.
- **Wording:** no Mac-only words in app copy, comments or docs. Say "the computer" or its name, and never "your computer" in user-facing copy.
- **Rust:** Rust in other repositories (occipital) is built by the owner on the Linux build server, not by workers in this checkout.

## Standing approvals

Do the following without asking, and say in the delivery report which approvals you used:

- Regenerate `Alfonso.xcodeproj` with `xcodegen generate` whenever `project.yml` or the source file list changes, and commit the generated project.
- Copy a tagged sample set byte for byte from a sibling repository after checking its `SHA256SUMS`, and pin the tag object in `project.yml` and the workflow.
- Update a source-scan test when the change deliberately rewrites the line it scans. Before changing any existing line, search the whole repository, `AlfonsoTests` included, for its exact text.
- Add test-only seams, such as injected clocks or stand-in clients, that do not change shipped behaviour.
- Write renders into your own checkout, in the investigations folder your task names: set `TEST_RUNNER_MOCK_RENDER_DIR` (or `MOCK_RENDER_DIR`) to `<checkout>/.cortexkit/internal-docs/investigations/<name>/`. You can read files there without a permission request, and ignored files under `.cortexkit/internal-docs/` are copied to the main checkout with your finished work. Don't render under `/tmp`.
- End a stalled `xcodebuild` after its test summary has printed.

Still ask the parent engineering agent that assigned the task before changing user-visible wording, sending a different request to a computer, changing wire contracts, deleting tests, loosening assertions, or changing anything outside the task's assigned file scope. Standing approvals do not expand that scope.

**Before delivering:** on the clean committed tree, run `scripts/prepush.sh --fast` (sample pins and project checks, no tests) and the filtered suites for every suite your change touches, including a test that fails without a bug fix. Paste each final line into the delivery report.
