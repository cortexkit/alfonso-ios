# Chat side screen accessibility references

The original screens were rendered from `b06e47db481fe30606ff0e3d0268ea5682d1c124` with only the recording and profiling harness added (`c666f2886`). The matching PNGs are review artifacts, not Git fixtures. The comparisons always use the checked-in accessibility data (`.ax.json`), with a one-point frame tolerance.

| Surface | Captured states |
| --- | --- |
| Details, Context tab | Unpaired computer, steps loading, empty cache history, failed read, each reason cache steps are unavailable, context loading/unavailable/failed, unmanaged with a provider total, and the pinned long-session context with 50 steps. These captures use the native tabbed page. |
| Search | Idle, loading, no matches, failure, 200 highlighted hits, and results with a next cursor. |
| Opened result | Reading, failure, and loaded around a result with earlier/later controls and a return to newest. |
| Conversation | Loading, empty, failed, refused, short, initially focused, 300 messages loaded through a known focus, and a first page with an earlier cursor. |
| Transcript | Folded empty, one-word, and long system prompts, the opened reader, and the waiting, expanded, refused, moved, and uncertain send-problem popovers. |

The `-axl` suffix is Accessibility Extra Large. It covers areas using semantic sizes. All checked-in captures name their light/dark appearance and their geometry: 402 × 874 (phone), 820 × 1180 (iPad Air 11-inch M3 portrait), or 1180 × 820 (the same iPad in native landscape right), all on iOS 26.5.

The earlier-page fixture uses four messages on its first reply and holds the older reply until after the recording. The original 50-row first page could capture before the SwiftUI lazy stack had finished placing its bottom; those captures are under `.cortexkit/internal-docs/uikit-port/chat-side/superseded-peer-earlier/`.

A second `ChatSideReferenceTests` run on the SwiftUI code captured the opened system prompt at Accessibility Extra Large and the expanded send-problem card. Expanded and tall popovers are recorded after four consecutive passes with identical bounds and accessibility trees. The earlier captures, taken while the disclosure was still animating, are under `.cortexkit/internal-docs/uikit-port/chat-side/superseded-popover/`.

The original lazy stacks can vend elements well outside the viewport and can append unrealized elements after the visible rows. Reference replay compares all the visible fields and order, including the bar and any controls. The loaded conversation also has a separate test for all 300 rows in logical reading order and for requesting older rows when accessibility scrolling reaches the top.

To reproduce a before recording, use the revision with the original screen and the `ChatSideReferenceTests` recorder. Set `TEST_RUNNER_ALFONSO_RECORD_CHAT_SIDE=1`. For the phone, claim a pool simulator with `scripts/claim-simulator.sh claim <label> <pid>` and set `SIM_UDID` to the UDID it prints; for the iPad, boot the dedicated iPad simulator and rotate it to the requested orientation with `xcrun devicectl device orientation set --device "$SIM_UDID" landscapeRight` (or `portrait`). Then run `scripts/run-suite.sh '-only-testing:AlfonsoTests/ChatSideReferenceTests' -parallel-testing-enabled NO`. The before/after PNGs and the pixel review stay under `.cortexkit/internal-docs/uikit-port/chat-side/`.
