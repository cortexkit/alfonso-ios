# Shared paper pieces — accessibility references

The SwiftUI views were captured before the UIKit implementation at `d4d194aded36867847649702d257e2681174665d`. Each piece is isolated in the same 402 × 874 pt scene-backed window in light and dark appearance. Files ending in `-ax-xl` use Accessibility Extra Large for pieces with semantic text styles. The count pills and empty list message reproduce their inline SwiftUI compositions without the surrounding room row or share form. The unlabelled creature is decorative, so both of its accessibility trees are empty.

`SharedPiecesReferenceTests` compares the UIKit gallery by default. It also compares the existing native dock and chat against their own captures from the same base; the room continues to use the existing shell test and reference. The tests exercise fitted sheet presentation separately from the content capture.

Only accessibility JSON is versioned. Before, after and pixel-difference pictures are review artifacts under `.cortexkit/internal-docs/uikit-port/shared/`. The before pictures go in `before/` under the same stem as the reference. `TEST_RUNNER_ALFONSO_WRITE_SHARED_REPLAY=1` asks the tests to save the after captures even when accessibility matches. A missing before picture never skips accessibility comparison.
