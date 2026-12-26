# Fleet signing keys, v1 (revision 3)

`vectors.json` and `SHA256SUMS` are copied byte for byte from the account service
repository (`cortexkit/cortexkit-cloud`), from the untagged fleet vectors commit
`db633ca611bcb03e8bd9d8808f19b7f51a4158f7`, under
`test-vectors/fleet-keys-v1/`. From this directory, run `shasum -a 256 -c SHA256SUMS`
to verify the copy. The corresponding `docs/fleet-keys-contract.md` has SHA-256
`51b3ca050a72f83054537566fde866aa78b49ad444a5e4c331961e0f970a6b32`.

There is no `samplePins` entry in `project.yml`: `scripts/check-sample-pins.py`
requires a producer tag that CI fetches, and this revision has no tag. The
fixture root and keys are public test values, not production trust anchors.
