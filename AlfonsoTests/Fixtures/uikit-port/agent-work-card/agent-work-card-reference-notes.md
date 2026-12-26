# Agent work card before the UIKit port

These accessibility dumps record the original SwiftUI work sheet from `d2ad219310522b887939455c73ce115e622eb595` with a test-only fixture client. The card is presented as a sheet at the large detent. The fixture records running, waiting, paused, delivered, failed, usage with counts, usage with unreported counts, a refused usage read, and a work item no longer listed. The long brief intentionally folds at six lines and offers Show all. The populated usage grid is taller than the phone viewport.

Each state has light and dark captures at Large and Accessibility Extra Extra Extra Large (`-axxxl`), on an iPhone 17 Pro (402 × 874 pt) and iPad Air 11-inch (M3) in portrait (820 × 1180 pt) and native landscape right (1180 × 820 pt), all on iOS 26.5. The before pictures are uncommitted under `.cortexkit/internal-docs/uikit-port/agent-work-card/before/`.

To recreate the before captures, use recorder revision `bbc28df59eb9f799ede2ff99266e1caea7ce352c` with `TEST_RUNNER_ALFONSO_RECORD_WORK_CARD=1` and run `scripts/run-suite.sh '-only-testing:AlfonsoTests/AgentWorkCardReferenceTests/workCardReferenceMatrix()' -parallel-testing-enabled NO` on each device. On iPad, set `xcrun devicectl device orientation set --device "$SIM_UDID" portrait` or `landscapeRight` before the corresponding run.
