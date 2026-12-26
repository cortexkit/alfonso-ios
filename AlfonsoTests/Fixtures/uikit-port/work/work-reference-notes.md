# Work references

The SwiftUI references were rendered from `c367ed8dbd612025401b244383cbb062d431f3f2` with the fixture and capture harness but before editing either screen. The committed references contain accessibility only. The corresponding PNGs are in the review artifacts at `.cortexkit/internal-docs/uikit-port/work/before/`.

| Screen | States |
| --- | --- |
| Work graph | Missing computer, loading, unsupported operation, retryable first failure, each of the three permanent refusals, empty graph, finished graph, live truncated graph, retained stale graph |
| Work transcript | Missing computer, loading, empty, failed, and populated with 30 alternating turns |

Each state is captured in light and dark on iPhone 17 Pro (402 × 874 pt) and iPad Air 11-inch (M3), both portrait and landscape right. Transcript states that show the conversation title also have accessibility extra large captures. Graph labels have fixed sizes. The transcript collection presents a mixture of native and virtual accessibility objects; its populated fixture waits for actual message cells before starting the render, rather than mistaking the toolbar for content.
