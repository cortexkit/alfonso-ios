# Menu page accessibility references

Recorded from `f00a4642f92a98d0ef8e056f9f04caea66266350` using fixture data in place of live computers and a test that renders each screen in the app's own window, before replacing any of the SwiftUI screens. The recording commit is `7fd72a263c6b83d7ca0ce87745f3f5068d132d42`. Only the accessibility dumps are versioned. The local `before`, `after`, `diff` and `contact-sheets` directories are under `.cortexkit/internal-docs/uikit-port/menus/`.

The 192 captures use iOS 26.5: iPhone 17 Pro at 402 × 874 pt, and a dedicated iPad Air 11-inch (M3) at 820 × 1180 pt and 1180 × 820 pt. Capture each iPad orientation in a separate run after setting it with `xcrun devicectl device orientation set --device "$SIM_UDID" portrait` or `landscapeRight`. Each state uses light and dark appearances. Computers and Flows use fixed-size type; computer details and fitted confirmations also replay at Accessibility Extra Large.

| Surface | States |
|---|---|
| Computers | Empty and populated; checking, connected, not answering, alerts off and a wrapped title |
| Computer | Checking; connected locally; not answering with Retry and alerts off; relay with unavailable local network, removal available and removal confirmation |
| Flows | Reading, unavailable, failed, stale list, populated with an install hold, empty, removed-empty, workspace- and agent-filtered empty states, incomplete workspace membership |
| Flow sheet | Reading, failed and filled with both author-text blocks and no recent runs; installed flow opened from the live Secrets button over an offline vault |
| Shell output | Waiting, no output, unreadable live output, lines with withheld output, ended and PTY with a cursor |

Permissions has its own native matrix under `../permissions/` now that it opens from the home menu. Run `scripts/run-suite.sh '-only-testing:AlfonsoTests/PermissionsReferenceTests'` to replay it.

No native label in this matrix is exempted from the shared truncation check. The iPad confirmation checks compare the active panel exactly, with the underlying computer page also checked without the panel. The original capture walked dimmed background views behind the system sheet that VoiceOver itself would not reach. The native panel checks that no background element is exposed and none of the background controls can be tapped while the panel is up.

Run `scripts/run-suite.sh '-only-testing:AlfonsoTests/MenuPagesReferenceTests'`. Set `TEST_RUNNER_ALFONSO_WRITE_MENU_RENDERS=1` to retain native pictures and dumps. The harness always checks accessibility and only produces pixel diffs when local before pictures are available. The original recording routines survive in the recording commit, not the app.
