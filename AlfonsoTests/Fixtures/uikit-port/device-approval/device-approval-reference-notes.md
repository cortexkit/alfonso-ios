# Device approval references

These accessibility dumps were recorded from the original hosted screens on a 402 × 874-point phone and an 11-inch iPad Air (M3) at 820 × 1180 and 1180 × 820 points. Each state has light and dark captures at the default text size and Accessibility Extra Large (`-axl`). `DeviceApprovalRenderTests` and `JoiningApprovalRenderTests` replay the corresponding geometry. PNGs are review artifacts and are not tracked.

These dumps capture the original hosted screens. The removed `device-settings-removal-ready` and `device-settings-removal-unknown` dumps showed the old all-in-one Settings page. The confirmation sheet still uses the original references.

## Captured states

- Approval cards: enrollment with a predecessor, a held enrollment with a long device name, enrollment of this phone, removal, removal of this phone, token rotation, account merge, approved and removed results, approval-key setup and setup failure, key conflict, unknown answer and changed card.
- Code check: join and removal, each empty, partial, mismatched and matched.
- Security notice: verifying, verified enrollment, settled, and unavailable. The bell capture also shows the Account section with a pending enrollment and an ask below it.
- Settings: the removal confirmation.
- Joining: fresh wait, 48-hour wait, failed poll, account preparing, account changing while pending, failed withdrawal, approved and finishing, completed, signing-key mismatch, forget-key confirmation, withdrawn, cancelled, unavailable.

The device name in the held-enrollment phone capture is deliberately shortened to two lines in the original. Its full quoted name remains accessible. The code layouts keep the displayed digits separate from the field; the join sheet never displays the code it expects the reader to enter.

The native code-check sheet reads the device name and warning before the entry field and the available actions. A mismatch is read after the field. The original dumps remain unchanged; the code-check tests move those elements in the expected reading order while still comparing the original frames, labels, values and traits.

## Remove this phone in the Settings menu

The ready and unknown states render in the Settings menu in both appearances and at both text sizes. The checks require the correct accessible button and message, with non-overlapping frames between Storage and the version line inside the scrollable content. The tap check scrolls down to the actual card, verifies that the ready card opens the confirmation without sending a request, and verifies that the unknown card only rereads the removal status. `SettingsPortReferenceTests` compares the whole Settings menu at default and largest text sizes.
