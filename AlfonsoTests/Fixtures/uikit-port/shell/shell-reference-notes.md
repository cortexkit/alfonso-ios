# Shell references before the UIKit port

Each stem has a committed `.ax.json` dump in layout points. `ShellReferenceTests` records the existing SwiftUI stack and presents the bell as a real sheet. Its normal run checks the 78 accessibility references without reading any pictures. The matching 2x before PNGs are uncommitted review artifacts under `.cortexkit/internal-docs/uikit-port/shell/`.

The `chat-details` stems now record the native Details page on its Context tab. The phone's home title button also names Details.

| Size (pt) | Simulator (iOS 26.5) | Settings device name |
| --- | --- | --- |
| 402 × 874 | iPhone 17 Pro, portrait | `Alfonso 26.5 Pool 1` |
| 820 × 1180 and 1180 × 820 | iPad Air 11-inch (M3), portrait and native landscape right | `Alfonso s02a iPad Air M3 Reference` |

Replay tests inject the corresponding device name into Settings. Diagnostics uses the same synthetic X25519 public key at every size, in both capture and replay. `ShellReferenceTests` checks that the rendered tree contains the fixture key and refuses to record with a saved pairing or account email.

The capture uses the bundled home fleet, a populated form ask, a populated verified-words room, a bell sheet containing the ask, Settings with one computer, and a pushed `PageTopBar` example with a trailing action. It also captures the computer page, pushed diagnostics, approval card, work graph, work transcript, chat details, and peer thread. The last four use offline or unavailable data, not a paired computer. The home fleet derives its sample ages from fixed offsets at creation. The ask has a fixed future date so its age stays “now,” and the approval countdown uses a fixed clock. Locale is `en_US` and Dynamic Type is `.large`. Permissions now has its own native matrix in `../permissions/`.

To reproduce the **before** captures, use the revision containing the original screens, claim or create the appropriate unpaired device, and run:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
source scripts/build-env.sh
export TEST_RUNNER_ALFONSO_RECORD_SHELL_REFERENCES=1
SIM_UDID="$UDID" scripts/run-suite.sh '-only-testing:AlfonsoTests/ShellReferenceTests/shellReferenceMatrix()'
```

Set `TEST_RUNNER_ALFONSO_RECORD_SHELL_REFERENCES=diagnostics` to record only Diagnostics, which is still the original SwiftUI screen.

Run once per geometry. For the iPad, set the native orientation with `xcrun devicectl device orientation set --device "$UDID" portrait` or `landscapeRight` before each run. A fresh dedicated simulator may need application accessibility enabled before booting the app: `xcrun simctl spawn "$UDID" defaults write com.apple.Accessibility ApplicationAccessibilityEnabled -bool YES` and the same command with `AccessibilityEnabled`, followed by a simulator restart. The recorder will not save an empty accessibility tree. Render before PNGs from the starting commit of the port, before editing the screen.

`ask-1180x820-light.ax.json` was recaptured at `8af555600fe8a9774fae461c208480f67e37e5ba` after the push settled; this removed the outgoing home tree and left the 18 ask entries unchanged except for their reading-order offset.

The comparison harness always compares accessibility. If it finds a matching before PNG, it also writes `<stem>.diff.png` and `<stem>.diff.json` under the ignored review folder. Set `TEST_RUNNER_ALFONSO_UIKIT_PORT_REFERENCE_PNG_DIR` to use before PNGs from another directory; when a picture is absent there, the harness also checks the ignored review folder.
