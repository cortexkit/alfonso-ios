# Pairing accessibility references

Most dumps are from the original SwiftUI screens, captured before the UIKit port at `bacadd6068d8b438ee1d5d491c20571a29481c90` (the original screen code at `c9aed72c82a7d11a82310b847a80c20ef22ced21` with isolated fixture inputs). The first-run computer list and account read failure, and the standalone remote-pairing instructions, were recorded from UIKit after the typed code was removed. Each state is recorded in light and dark at default size and Accessibility Extra Large, on a 402 × 874 pt phone and on an 11-inch iPad Air (M3) at 820 × 1180 and 1180 × 820 pt. PNGs and pixel reports are kept outside git.

| Screen | Recorded states |
| --- | --- |
| First run | Welcome, paired, device removed |
| Add this phone | Email, code, enrolling, email failure, enrollment finished, notification setup warning, account preparing |
| Pair a computer | Computers online/offline, no offerings, account read failed |
| QR pairing | Scanner preview, permission request, permission denied, no camera, checking, refused, name collision, dialing, words for a fresh pairing, words for an app proof, human confirmation, saving, paired, proof request, proof unavailable, proof recorded, proof declined, failed, cancelled |
| Remote pairing | Instructions with the copy-command row, empty, connecting, comparison, waiting, code mismatch, retry, check again, non-retryable failure, saving |
| Add a computer sheet | Computers available, none, account read failed |

The static scanner fixture uses the scanner controller's unavailable path. The permission state inputs bypass the system alert, not the scanner's missing-camera callback. The preview image stands in for the camera, which the simulator does not have. None of these fixtures use an enrolled account or send a pairing request.

The email (method chooser), code, enrolling, email failure, notification warning, and signed-in references were re-recorded from the native sign-in pages after the inline form was replaced. Use `TEST_RUNNER_ALFONSO_PAIRING_REVIEW=1` with `PairingReferenceTests` on each geometry to capture their accessibility dumps in the review `after` folder. The account-preparing wait keeps its original reference.

The approved paper design changes only layout and appearance for welcome, sign-in, the first computer list, QR, paired and removed. The default-size accessibility comparison on those pages keeps the exact reading order and all non-frame fields. At Accessibility Extra Large the old list did not mount every row; replay requires the mounted original leaves as an ordered subsequence and the complete native tree to equal its default-size tree. Buttons that become reachable in the new viewport are checked in the window. The approval wait, remote pairing and add-computer sheet did not get the design exception.

To reproduce the capture, check out the original recording revision, use `TEST_RUNNER_ALFONSO_RECORD_PAIRING_REFERENCES=1` and run `scripts/run-suite.sh '-only-testing:AlfonsoTests/PairingReferenceTests/pairingReferenceMatrix()'`. On a fresh iPad simulator, enable application accessibility and restart before recording. Use `xcrun devicectl device orientation set --device "$SIM_UDID" portrait` or `landscapeRight` before the respective run. At the port revision, set `TEST_RUNNER_ALFONSO_PAIRING_REVIEW=1` to retain the replay renders, and `TEST_RUNNER_ALFONSO_PAIRING_DIFFS=1` to write the optional pixel regions.
