# Ask page accessibility references

Captured with `UIKitComparison.capture` from the original ask views at `4cb1cdc43da31bc33d3be020a59c12a17d7c489c`, with only the recording test and the profile fixture added. The test opened the original page from a SwiftUI navigation stack. The simulator's application accessibility was enabled before recording.

Each state was captured in light and dark at 402 × 874 pt on iPhone 17, and at 820 × 1180 and 1180 × 820 pt on iPad Air 11-inch (M3), iOS 26.5. The offline state is also captured at Accessibility Extra Large; its system unavailable view uses Dynamic Type. The other captures use Large.

- Opening: loading, gone, and offline with retry.
- Ordinary ask: pending with options, free-text-only, decision stakes and explanatory prose, a clarification thread with all three speakers, and evidence with links and openable and unopenable files.
- Terminal outcome: answered, delivering, dismissed with a note, cancelled, proceeded, and recorded form rounds.
- Form: recommended defaults, choice controls, a custom answer, an unknown kind, and earlier rounds. Choice controls and earlier content are captured after scrolling.
- Minimum profile fixture: a 2,000-word Markdown body, six photo attachments, and six questions.

Only accessibility JSON is tracked. The original images are under `.cortexkit/internal-docs/uikit-port/ask/before/`.
