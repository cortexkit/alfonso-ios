# Needs you accessibility references

The original references came from the SwiftUI bell and hosted board notes. The recorder first ran before the port at `89a7318cb09ffadf7fe1a4173d53563cc9ecf162`. The final legacy replay at `b00c8fbc8073e184e1ee8be4ce8567053e37fe22` allowed the selected chip to finish scrolling and restored the in-memory device-approval key status after the Account capture, so the Account card did not leak into later states.

Each of 18 states has a light and dark reference, at Large and Accessibility Extra Large, on iOS 26.5: iPhone 17 Pro portrait (402 × 874 pt) and iPad Air 11-inch (M3) portrait (820 × 1180 pt) and landscape right (1180 × 820 pt). Marks of age use fixed future epochs so they do not depend on the recording day.

States: All with a computer problem and a notice failure sentence; populated Approvals, Asks and Notices; opened urgent notice with attachments; muted notices; the mute options content; no notice store; All with read notices only; empty All, Approvals, Asks and Notices; a failed initial notices read; Account with an action-key setup card; board ask, approval and unreadable note. The mute options reference captures the content at the default sheet height; production fits the sheet to the content.

To record on the legacy revision, use `TEST_RUNNER_ALFONSO_RECORD_BELL_REFERENCES=1` and `scripts/run-suite.sh '-only-testing:AlfonsoTests/BellReferenceTests'` after selecting the simulator. The native test always compares with the committed accessibility evidence. It optionally writes review pictures and diffs when `TEST_RUNNER_ALFONSO_WRITE_BELL_REVIEW=1`. The pictures and diff files belong in the ignored review folder, not in the reference pack.

All, Approvals and Account were recaptured in UIKit when the bell's approval rows began to reuse the card's headline and asker and show time left instead of elapsed age. The approval in those fixtures has no deadline, so its row no longer speaks “now.” Board note and ask references were unchanged.
