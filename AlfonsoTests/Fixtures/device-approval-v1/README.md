# Device approval vectors

Byte-for-byte copies of the published device-approval vectors the phone is
tested against. `DeviceApprovalVectorTests` checks each file's SHA-256, so a
copy that drifts from its tag fails.

| File | Source repository | Tag | Path at the tag | SHA-256 |
|---|---|---|---|---|
| `phone.json` | subconscious | `device-approval-phone-v1-v1.0` | `vectors/device-approval-phone-v1/phone.json` | `05a33e06f4a4d27fc49ea6d5389d6be5ed7346767fd1b74d47932446b861feb2` |
| `rendezvous.json` | callosum | `device-approval-vectors-v1.1` | `test-vectors/device-approval/rendezvous.json` | `931da5aefc104993d21d66f674caf1b41fa62c0c97c6f7a49bf783c942e2ddf0` |
| `device-approval-notices.jsonl` | callosum | `rdv-device-approval-notices-v1.0` | `test-vectors/rdv-wire/device-approval-notices.jsonl` | `b42af5617e6f3fdd0db4d1d5a7bb2e1544265be418a5af6e1119cd153dc30ecb` |

To refresh a copy, take the file from its tag with `git show <tag>:<path>` and
update the digest in the test.
