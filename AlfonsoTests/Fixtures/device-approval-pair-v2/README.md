# Device-approval computer-pair samples

A byte-for-byte copy of the routes CLOUD recorded for a computer that joins
the account with one sign-in and one approval: the approver's list with the
pair card, its approval challenge and the approve. `DeviceApprovalPairTests`
checks the file's SHA-256, so a copy that drifts from its tag fails.

| File | Source repository | Tag | Path at the tag | SHA-256 |
|---|---|---|---|---|
| `pair-flow.json` | cortexkit-cloud | `device-approval-pair-vectors-v3` | `test-vectors/device-approval-pair/pair-flow.json` | `c60a517ef131fee711f3a138aedeb9853b4accbb5f32e60dfef5d7ca94c0817d` |

To refresh the copy, take the file from its tag with `git show <tag>:<path>`
and update the digest in the test.
