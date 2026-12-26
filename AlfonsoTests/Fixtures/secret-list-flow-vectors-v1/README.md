# secret-list-flow-v1

`secret-list-flow-v1.json` is copied byte for byte from cortexkit/claustrum,
`crates/credentials-core/tests/vectors/secret-list-flow-v1.json`, at tag
`secret-list-flow-vectors-v1` (commit
`5bfa593b19ea888787797743a78a85c01738c334`, on `master`). Its SHA-256 is
`f375497e666d8d83f9d31dfd5c631b6852aadff0b047e38eec6b36949648a7b7`.

The four cases cover an API key with a flow grant, its last-use timestamp,
an API key with both agent and flow grants, and a website login with a flow
grant. `SecretFlowGrantTests` verifies the whole-file hash and each case's
`reply_sha256`, then decodes the exact `reply_b64url` bytes through the live
transport-envelope and secret-list decoders. The readable `reply` objects
are not re-encoded as test inputs.

Tests read the fixture from its source path. `project.yml` excludes this
folder from the flat test bundle so its README does not collide with other
fixtures' files.
