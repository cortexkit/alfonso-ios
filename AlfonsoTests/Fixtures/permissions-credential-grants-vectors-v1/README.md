# Vault credential grants in permissions/v1

Copied byte for byte from claustrum at the annotated tag
`permissions-credential-grants-vectors-v1` (tag object
`cd4263a23e6cea53915309999c86a4cc8793474e`, commit
`94b5c9a67dee40cc1041dff42f33ae7c75705d56`), file
`crates/credentials-core/tests/vectors/permissions-credential-grants-v1.json`,
sha256 `a19eab58680abbf53945d3bceaeb2403f8c5517b1ca1bffcce05e687eb92b3e8`.

Each case carries the vault's own `permissions.list` reply. The
`unfiltered_list` case holds agent, flow, module and enrolled holder rows,
including an enrolled program with the name the person approved and a grant on
a single credential whose long id is its subject label.
