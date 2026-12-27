# Approval card accessibility references

The original SwiftUI cards at `9b51eff86847e88fc7ce4a95119901ba6d022421` were captured before the port, using the live page in a navigation stack and replayed local replies. The 246 dumps cover 36 states in light and dark at 402×874, 820×1180 and 1180×820 points, plus five representative `.accessibilityExtraLarge` states at those same sizes and appearances. The suite selects the reference using the simulator's actual geometry; rotate the iPad from the shell before starting a run.

The original recorder's `gone` reply initially reproduced the unreachable state. The six unavailable-state references were corrected with a supplemental capture of the original SwiftUI branch, using its unchanged problem view, top inset and background. The replay now distinguishes a provider's not-found result from a failed read.

| Card | Captured states |
| --- | --- |
| Page | Loading, gone, computer not answering |
| Ordinary consent | Pending, details expanded, armed, declined, expired, withdrawn, awaiting execution, executed, not run, unverified, unreadable, danger zone folded |
| Flow and package | Flow installation, package installation |
| Sealed input | Readable empty field, unreadable input |
| Settings change | Typed, decline-only, unverified, expired |
| Sandbox escape | Background, foreground, unfaithful command, expired |
| Secret use | Single, batch, unreadable, declined, expired |
| Flow with secrets | Pending, unreadable, declined, expired |

The comparison uses `UIKitComparison` for public accessibility traits, frames, labels, values, custom actions, identifiers, reading order and native text fitting. `ApprovalCardReferenceTests` also checks the centre of each visible control and checks that consecutive key presses keep the native secure field attached and focused. PNGs and pixel-difference regions live in the separate review artifacts, not the test resources.

The 402×874 login approval references were recaptured in UIKit when the approval card began using “Copy a login” as the headline and the longer prompt as body text. The wider references retain the prompt as the headline because it fits in two lines there.

A later UIKit recapture updated only the states that moved when targets rose above sealed fields and unreadable text, flow explanations used the same fold, and device-owner checks moved to trailing badges. The affected states were sealed, sealed unreadable, generic unreadable, sandbox and foreground sandbox, secret and secret batch, and flow with secrets at the phone's Accessibility Extra Large size. Both appearances were compared at each reference geometry.

Since the rules and sentences of approvals come from the shared library, the cards that need no signature of their own (ordinary, flow and package, sealed input, sandbox escape) stand on one page, `ApprovalPageView`. Their iPhone references were taken anew from it, in both appearances. It has no iPad references yet, and the old ones of those states are gone.
