# Settings and Diagnostics accessibility references

The Diagnostics references were recorded before the UIKit rewrite from base `c9abae8c4b1ef73230d6ffae77ec6ea16045af2b`, with the original fixture seeds and launch profiler. The Settings references were recorded when Settings became a menu.

Only `.ax.json` files are versioned. Original and native pictures and pixel diffs stay under `.cortexkit/internal-docs/uikit-port/settings/`.

## Geometry and type

The Settings menu and pages have light and dark captures on iOS 26.5 at 402 × 874 pt, at the default and largest accessibility text sizes. Other supported geometries compare the same accessible reading order rather than the phone frames.

Diagnostics has light and dark captures at 402 × 874 pt, 820 × 1180 pt, and 1180 × 820 pt. The report also has captures at Accessibility Extra Large.

## States

| Screen | States |
| --- | --- |
| Settings | Menu, menu with Diagnostics, Look & Feel, and App Permissions |
| Diagnostics | Presented sheet, identity loading and failure, shown sealing key, connection reports, re-enrollment available and armed, avatar failure with the 3D robots row, and push notification reports |

The Diagnostics fixtures use the RFC 7748 public-key vector, a second fixed public value for the sealing-key branch, a fixed push address in a test-only report, and fixed dates for diagnostic rows. The original recorder is `SettingsPortReferenceTests/recordOriginalStates()` at the recording revision; native replay does not rewrite these files.

To record a deliberate change to the Settings menu or its pages:

```bash
export TEST_RUNNER_ALFONSO_RECORD_SETTINGS_MENU_REFERENCES=1
SIM_UDID="$UDID" scripts/run-suite.sh '-only-testing:AlfonsoTests/SettingsPortReferenceTests/settingsMenuAndPagesMatchTheReferences()'
```

`TEST_RUNNER_ALFONSO_SETTINGS_REPLAY_STATES` accepts a comma-separated subset of the raw state names. `TEST_RUNNER_ALFONSO_WRITE_SETTINGS_RENDERS=1` also writes review pictures to `.cortexkit/internal-docs/uikit-port/settings/after/`; it does not change accessibility references by itself.
