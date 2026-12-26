# Review reader UIKit references

The reference PNGs are not tracked. The accessibility dumps were captured from the original SwiftUI review reader and review sheets on iOS 26.5, in light and dark, on the iPhone 17 Pro and on the iPad Air 11-inch (M3) in portrait and landscape. The default-size references were recorded before the port; the enlarged-text references were recorded from the same original commit (`c16df224b`).

The matrix covers the document and attachment-pager children, the reader's review-check branches, the Markdown review with existing marks and history, the notes list, composer, reply thread and version reader. The list and Markdown history samples have 100 notes; the history sample also has 20 rounds. Notes, composer, thread and version sheets have additional `.accessibilityExtraLarge` references. The title and note section headings also have a test that changes the size while the screen stays open.

Run the tests with the documented Xcode environment and a claimed phone simulator, or a dedicated unpaired iPad whose orientation has been set from the shell:

```sh
scripts/run-suite.sh '-only-testing:AlfonsoTests/SheetRestyleTests' '-only-testing:AlfonsoTests/ReviewHistoryViewTests'
```

`TEST_RUNNER_ALFONSO_REVIEWS_CAPTURE=after` writes after pictures and full dumps to the review artifacts. Use `TEST_RUNNER_ALFONSO_REVIEWS_GEOMETRY=402x874`, `820x1180` or `1180x820` to require a capture geometry. The extended Markdown and note-list comparisons omit only prefetched elements wholly below the window. The production hierarchy keeps the sortable rows and accessibility scrolling.

The Markdown and document-page states expect the full “1 note not sent · 3 open · 2 on changed text” count, which can wrap beside Send. Thread references expect Add reply, and the refused thread shows the addressed draft, its error and the draft actions. These references use the UIKit captures for the changed elements and retain the original bodies where they did not change.

At the enlarged phone size, the original composer split Discard and Done inside words, and the original thread split Close and Mark done. The updated sheet bar keeps those words whole. The comparison checks every accessibility field and the body frames relative to the bar in those six states; the three bar frames themselves can reflow. The native test also checks the minimum action widths, visible text layout and the actual tap centers.

The `-reviews-profile-fixture` DEBUG launch argument opens the 60 KB document with 100 notes and 20 rounds. The first-open and repeat-open variants are `-reviews-profile-first-open` and `-reviews-profile-repeat-opens`. Timing results, PNGs and region-by-region notes belong to the local review artifacts, not this fixture directory.
