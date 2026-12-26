# Chat media references

Recorded against `40fc4d560a9ae4ea55c7026f02e423626f415c9e` with the capture fixture only. The image viewport was already UIKit; the old diagnostic fixture hosted it through SwiftUI. The document reader, HTML page controls and notices, confirmation sheets, and video page were still SwiftUI.

`ChatMediaReferenceTests` captures both appearances on iOS 26.5, on an iPhone 17 Pro at 402 × 874 pt and on an iPad Air 11-inch (M3) at 820 × 1180 pt and 1180 × 820 pt. The test names the state in each file stem. The 60,000-byte Markdown report and unwrapped text extend well beyond the first viewport. HTML fixtures use synthetic bundles and the confirmations use an example.com URL; no real conversation or computer is involved.

Names ending in `-axl` capture the original with Accessibility Extra Large. Names ending in `-max` capture both confirmation sheets at the largest Dynamic Type setting. The sheets retain their original geometry and accessibility and draw the two actions as the app's quiet and primary buttons. The native comparison accepts the system player's generic “Media” or “Video” label; either occurs in the original captures.

Only `.ax.json` files are committed. The matching before/after PNGs and pixel regions are review artifacts in `.cortexkit/internal-docs/uikit-port/chat-media/`.
