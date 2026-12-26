# Shell furniture accessibility references

These 18 dumps were captured from `9dd2343bb57a848b9b9dcad611ba42666d671094` using the live root with fixture clients. The six phone dumps were captured before the port at 402 × 874 pt; the 12 iPad dumps were captured later by building the unchanged baseline application in a detached scratch worktree. Each state was captured in light and dark at the default Dynamic Type size:

- Unpaired welcome with the transport set to `fixtures` and the connection-settings gear visible.
- An informational toast, without a subject or route.
- A routed `needsYou` toast with an unknown agent, a wrapping question and a kept note.

`ShellFurnitureReferenceTests` asserts the ordered accessibility dumps, the toast's explicitly declared identifier (the SwiftUI runtime omitted it from its dump), and touch delivery at the pairing controls. The same pairing surface also checks that changing the text size while it is visible resizes the bar and keeps its gear tappable. Reference pictures and diff artifacts are not tracked.

The iOS 26.5 iPad Air 11-inch (M3) was physically oriented in portrait (820 × 1180 pt) and landscape right (1180 × 820 pt), using its existing key window. Enable `ApplicationAccessibilityEnabled` and `AccessibilityEnabled` in `com.apple.Accessibility` before restarting a fresh simulator, as described in `../shell/shell-reference-notes.md`. Merely changing the window dimensions does not rotate its accessibility coordinate space.
