# fleet-two-call-v3

Producers: **Entorhinal** and **prefrontal-core**. Consumers: the phone and desktop
fleet views. Contract: [fleet-two-call.md](../../docs/contracts/fleet-two-call.md).

## Cutover from v2

Core now serves `fleet.status`, not `agent.fleet_residence`. There is no alias.
Rows keep the previous residence, board, ask and activity shapes; `work` adds
`campaigns` alongside `masons`, `sidekicks` and `consults`. Core's token is now
`<process epoch>:<view version>`, not a hash of the projected rows. A current
token returns only `{token, unchanged: true}`. A process restart invalidates it.
The request files use the new method and the captured token.

The Entorhinal side is byte-identical to v2: `entorhinal-served.json`,
`entorhinal-export.rs.txt`, `prepare-entorhinal.py` and the identity request
files are preserved. Those records came from Entorhinal's real `ProjectsHandler`
at revision `c3ea4b9`; the SHA-256 of its original `agent_reads.rs` was
`afcb46fddd2edf58a502296649681dc3faa12a116abc85d6cfbf970401ac4d03`.
No Entorhinal regeneration is needed for this core-only cutover. The v2 directory
is retired; [v1](../fleet-two-call-v1/README.md) remains a historical record.

## Contents and provenance

- `core-served.json`: full, unchanged, invalid-request and unactivated-registry
  replies from the real `FleetView::read`. The Rust exporter in
  `crates/prefrontal-core-module/tests/it/fleet_contract_vectors.rs` seeds the
  integration fixture, cuts to the identity replica, activates it, and builds a
  view with busy, idle and unknown activity. Board status and a live lane,
  running work and attributed asks come from the real store projections.
- `entorhinal-served.json`: identity full/unchanged/refusal replies, agent list
  and avatar reads from the prior handler export. Identity and core have
  independent token domains.
- `join.json`: both exact full replies plus results from the production
  `joinAgentFleetResidence` and `AgentFleetJoinCache`. Identity is the left side:
  dormant `…1` has a null residence; identity-only `…2` has no residence field;
  `…3` is active and busy; `…4` is sleeping and idle. Core-only `…5` is dropped.
  Duplicate cases refuse; a failed half retains a warm complete join and refuses
  a cold join. State labels are annotations, not joined wire fields.
- `generate-join.mjs`: invokes those shared client functions, not a second join
  implementation.
- `contract.test.js`: replays replies, joins, omissions, duplicate/failure cases
  and avatar records, and verifies the directory checksums.
- `request.*.json`: complete route method envelopes.
- `SHA256SUMS`: exact bytes of the README, contract test, replies and generators.

Captured core epochs are deliberately not normalized. The Rust parity test
compares rows and refusals, and checks full/unchanged token equality within the
same view rather than pinning a random process nonce. Avatar fingerprints,
optional versions and sparse ordered avatar-read results retain v2's meaning.

## Regeneration

From the worktree root, serialize Cargo commands and run the exporter on Linux:

```sh
FLEET_VECTOR_OUTPUT="$PWD/test-vectors/fleet-two-call-v3/core-served.json" \
  cargo nextest run -p prefrontal-core-module --test it \
  -E 'test(=fleet_contract_vectors::export_contract_vectors)' --success-output immediate
```

Request `test-vectors/fleet-two-call-v3/core-served.json` as a returned path on a
remote run. Then run the tracked generator locally (it writes tracked files):

```sh
bun test-vectors/fleet-two-call-v3/generate-join.mjs
```

Copy the exported unchanged request token into
`request.fleet-status-unchanged.json`. Refresh each listed SHA256SUMS digest from
the actual published file bytes. Verify with:

```sh
cargo nextest run -p prefrontal-core-module --test it -E 'test(/^fleet_contract_vectors::/)'
bun test test-vectors/fleet-two-call-v3/contract.test.js
```
