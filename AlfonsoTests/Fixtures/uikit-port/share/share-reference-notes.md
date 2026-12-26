# Share sheet before the UIKit port

These are accessibility captures of the original SwiftUI picker and confirmation from `60f86674c7b48f848d405a11990d25ab130ae88c`, in the app's hosted test window. The fixtures use synthetic local share content and targets; they do not contact a computer.

The capture matrix uses light and dark on the 402 × 874 pt iPhone 17 Pro and the iPad Air 11-inch (M3) at 820 × 1180 pt in portrait and 1180 × 820 pt in landscape right. All devices run iOS 26.5. Default size is `.large`; `-axxl` means `.accessibilityExtraLarge`. The larger captures cover the note, search, sending line, refused draft, file preview, the confirmation line and its overflow count. The picker also scales the link detail, hints and row details with their original text styles; the rounded preview/row titles and section labels stay fixed.

The stems name the original branches: missing and empty target listings, blank content, picked targets, titled/untitled links, overlong text, no matching search, progress, the twenty-target list (including its end while scrolled), target cap, one and several photos, file and mixed attachments, attachment refusal, uncertain results and editable rejected text, delivery, hand-off, mixed success, and confirmation overflow. The picker holds its result rows on screen when at least one result is uncertain or refused. The existing render tests also exercise reduced-motion confirmation.

The matching PNGs are local under `.cortexkit/internal-docs/uikit-port/share/before/`, not part of git. A missing PNG does not skip the accessibility comparison.
