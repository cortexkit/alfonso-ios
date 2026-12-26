# Secrets accessibility references

The SwiftUI recorder is in commit `397da4a4a` on top of `dfe5d83f0`; the production views were still SwiftUI when recorded. These 408 dumps cover 34 states, light and dark, on iPhone 17 Pro (402 × 874 pt), iPad Air 11-inch (M3) portrait (820 × 1180 pt) and iPad landscape (1180 × 820 pt), at Large and Accessibility Extra Large. PNGs, native captures, and the visual review live in the ignored `uikit-port/secrets` review folder, not in the reference pack.

| Surface | Captured states |
| --- | --- |
| Vault discovery | Finding, no vault, disagreement, incomplete, known home unreachable, found, found with an unanswered computer |
| Inventory | Reading, failed, cannot read because of key conflict, cannot read without secure hardware, empty, cards and grants, named agent and flow grant, stale, search without matches, after revoke |
| Confirmations | Delete and revoke, with the sheet visible |
| Add a secret | API key in each of five places, API key errors, extra host, site login, site login errors, extra site, sudo, lost store answer with a sealed retry, duplicate name, inactive form |
| Remote pairing | Vault-hold paragraph and copyable command |

## Text and accessibility

`SecretPageType` in the original used semantic system text styles. The native `SecretTypography` keeps the style and design for sheet titles (title 2), card names (title 3), grant names and actions (subheadline, rounded and semibold), prose (subheadline), hints and errors (footnote), inputs (body), chip labels (footnote, rounded and semibold), grant times and other facts (caption, rounded with tabular digits), and section labels (caption, rounded and bold). The phone's old Accessibility Extra Large sudo choice truncated “Password for sudo on Studio”; that is the only allowed native label truncation in the comparison.

On iPad the regular confirmation form is accessibility-modal. The frozen capture includes the underlying list followed by the five sheet elements; the replay compares the last five in that recorded order, with ordinals rebased to start at zero, and checks that no other elements are reachable while the form is up. After dismissal the separate full list reference must still match. The phone compares its complete capture and also checks the list after dismissal.

The inactive form now covers its body with opaque paper instead of blurring the entered values, and hides the covered body from accessibility. Only the original Cancel and Store bar is compared in the inactive capture. The active form still compares its complete tree. The shield test checks the drawn field areas and accessibility values before and after the inactivity notification, with the same input focused.

## Reproduce

Use an unpaired simulator of the matching geometry and run:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
source scripts/build-env.sh
TEST_RUNNER_ALFONSO_SECRETS_CAPTURE=after SIM_UDID="$UDID" \
  scripts/run-suite.sh '-only-testing:AlfonsoTests/SecretRenderTests'
```

Use `ALFONSO_SECRETS_CAPTURE=before` through `TEST_RUNNER_ALFONSO_SECRETS_CAPTURE` on the recorder commit to recreate the original matrix. For iPad, set `xcrun devicectl device orientation set --device "$UDID" portrait` or `landscapeRight` before each separate run. The ordinary replay needs only the committed accessibility dumps; PNG diff output is enabled by the presence of the local before images.
