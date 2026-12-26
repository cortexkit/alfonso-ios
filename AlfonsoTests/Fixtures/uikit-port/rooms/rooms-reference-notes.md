# Rooms accessibility references

Recorded on iOS 26.5 from 2f3d2269d12d82729b374ca9be313af76f4aecac with the DEBUG launch fixture and the test-only hooks that open each state, before the UIKit port. The iPhone 17 Pro measured 402 × 874 pt. The dedicated iPad Air 11-inch (M3) was captured at 820 × 1180 and 1180 × 820 pt. Each geometry has light and dark references, with accessibility-extra-large variants for text that scales.

The rooms list uses empty, waiting, delayed spinner, failed read, active channels and meetings, and folded and unfolded ended rooms. The sheet fixtures exercise the new-room draft, validation, failure and pending retry; members with status lines, empty and populated data; invite search and failures; and confirmation states. The floating-card fixtures exercise the switch off for everyone and named members, switch on, and the one-share and multiple-share cases. The accessibility dumps may include offscreen SwiftUI elements from stacks that build all their rows at once.

Only the accessibility dumps are versioned. PNGs stay in `.cortexkit/internal-docs/uikit-port/rooms/before/`; the comparison takes that directory as the optional image source.

The 402-point list, both with active rooms and with ended rooms unfolded, cuts the long room title after its second line. At accessibility-extra-large the 402-point share card cuts its two-line quoted excerpt, and the 402-point new-room form cuts its one-line placeholder. These exceptions appear in the original SwiftUI images and apply only to those captures.
