# Signed removal of another device

`routes.json` records requests and replies through the real account and rendezvous
workers using fixed clocks and invented accounts, keys, tokens and codes. It includes
the phone, Connected Devices computer and `ck account` paths in both approval modes,
plus the browser's declined hand-back, a changed target set and signed retries after
a lost response. The `ck-*` headers in each sample are HTTP metadata, not extra JSON
members. Redo signatures from the challenge fields and the roster's existing
authorize transcript.

From `workers/rendezvous`, run `bun run vitest run --config test/removals-other.config.mjs`
to compare the samples byte for byte. Set `UPDATE_REMOVALS_OTHER_VECTORS=1` for the
same command to regenerate the JSON and its `SHA256SUMS` from the worker replies.
