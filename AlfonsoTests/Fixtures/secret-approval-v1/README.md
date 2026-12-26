# Agent secrets: approval and deposit samples v1

`secret-approval-v1.json` is the vault's own test vectors for the agent-secrets
phone channel, copied byte for byte from the claustrum repository at tag
`secret-approval-vectors-v1` (tag object `45e00928`, commit `cefc5c7`), path
`crates/credentials-core/tests/vectors/secret-approval-v1.json`: 11,580 bytes,
sha256 `efd4ba60641586e143bce81087e4f9f5aaf8a99ffede74190303da7d4495cc27`. The
vault generates this file from the same code that serves the channel, so a sample
that no longer matches its pinned digest means the wire changed under this app.
At this tag the approval statements carry `agent_id` (an identifier) rather
than an agent display name.

`SHA256SUMS` covers the JSON file and this README in `shasum -a 256` format;
verify with `shasum -a 256 -c SHA256SUMS` from this directory.

What the file holds:

- `approval_private_key_hex`: the fixed P-256 seed (`07` repeated) the four
  approval vectors are signed with. Test material only; the app never holds it.
- `vectors`: four cases, `approval`, `delete`, `batch-omitted` and
  `batch-unknown`. Each carries the statement bytes a computer hands out, their
  sha256, the canonical (RFC 8785 JCS) envelope, its sha256, a DER signature,
  the ordered per-item results, one tampered envelope for signature rejection,
  and whether a pending request was left out of the envelope.
- `deposit`: one sealed deposit sample, with the HPKE inputs (phone and computer
  X25519 scalars, the ephemeral IKM), the AAD and plaintext, the sealed `enc`
  and ciphertext, and the deposit digest the vault compares. The AAD, plaintext
  and digest reproduce exactly from those inputs and are compared byte for
  byte. The ciphertext opens under the sample's own keys (the computer's
  scalar and the phone's public key, in HPKE Auth mode) to that plaintext,
  which `SecretDepositVectorTests` checks. The phone does not reseal it and
  compare bytes, because CryptoKit draws its own ephemeral key for every seal
  rather than taking the sample's.

The `deposit` sample frames its fields with u64 little-endian length prefixes,
so a reader that has to skip a length must read eight bytes, never the ASCII
digits a hex dump shows. The rebuild test (`SecretDepositVectorTests`) derives
both the AAD and the plaintext from its inputs and compares them byte for byte
with the sample, which is what settles the framing.

This folder is read from its source path by the tests, so it stays out of the
flat test bundle (`project.yml`).
