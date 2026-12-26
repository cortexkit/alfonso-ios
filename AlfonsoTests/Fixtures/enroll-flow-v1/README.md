# Device-approval server replies

Exact HTTP replies from the real account and rendezvous routes, for client decoders to pin.
These files are generated, never hand-edited, and this folder is not a vendored copy. Each
generator test regenerates its replies and fails unless they match the committed file byte
for byte; the update variable rewrites the file instead. Review any change before
committing it; an update is not a way to approve a changed reply.

| File | Generator | Regenerate with |
|---|---|---|
| `merge-list-replies.json` | `workers/rendezvous/test/held-merge.integration.ts` | `UPDATE_MERGE_LIST_REPLIES=1` |
| `enroll-flow.json` | `workers/rendezvous/test/enroll-flow.integration.ts` | `UPDATE_ENROLL_FLOW_REPLIES=1` |
| `machine-replies.json` | `workers/account/test/machine-approval-replies.test.ts` | `UPDATE_MACHINE_KEY_VECTORS=1` |

**Test-only keys.** Every key, seed, signature, device token, enrollment token, sign-in
context, JWT, attestation and MAC secret in these files comes from public test material
(fixed seeds and the test configuration's secrets), never from a production secret.

## `merge-list-replies.json`

Both merge-list routes, pinned by `workers/rendezvous/test/held-merge.integration.ts`.

## `enroll-flow.json`

The joining device's side of device approval: a new phone enrolls, waits, collects its
device token, refreshes its enrollment token or withdraws. Each case records the method,
path, `Authorization` value, request body, HTTP status, the `content-type`,
`cache-control` and `retry-after` reply headers when present, and the exact reply body.
`role` is `joining-device` for the new phone and `approver` for the installed phone that
approves it.

`workers/rendezvous/test/enroll-flow.integration.ts` produces it from the rendezvous
routes (`src/dev.ts`) with the real account `ApprovalAuthority` behind the service
binding, using the end-to-end harness in `test/held-merge.config.mjs`. Scenarios:

- `off` and `observe`: today's four-member `/v1/device/enroll` reply.
- `preparing`: the retryable `503 approval_unavailable` refusal.
- `enforced`: the account's first device gets the bootstrap active reply, then registers
  its phone action key (P-256). A second phone enrolls (pending), polls, is refused while
  waiting, refreshes, is approved by the first phone through
  `/v1/device/approvals/:id/approve`, and collects. A third phone withdraws its request.
- `enforced` 48-hour path: an account with no installed device, so nobody can approve.
  The clock moves past `activate_after_ms`, one pass of the account worker's minute cron
  (`runDeviceApprovalClock`) activates the request, and the phone collects. Seven days
  after issue its enrollment token is refused, and refresh still accepts it.

How the harness differs from production:

- The human bearer is the dev entry's fake verifier token `fake:<account>`, and the human
  enrollment routes also carry the dev operator header `X-Dev-Enroll-Secret`. Neither
  is part of the production request. The sign-in context is issued by the account
  worker's real `issueSigninContext` for that bearer.
- The harness has no account-to-rendezvous service binding, so approval projections are
  not pushed to rendezvous. The test applies them with the owner's own repair pull
  (`AccountDO.repairApprovals`). That is why the first collect after approval sees
  `503 activation_pending`, and its retry with the same proof succeeds.
- Clocks are fixed at `clock_ms` and moved only by the test. Both workers' `Date.now`
  and the account worker's SQLite clock expression read that clock, and
  `crypto.getRandomValues` in both workers is reseeded from each operation's name.
  Rendezvous ULIDs come from a monotonic factory, so with a frozen clock they increase
  in the order they are minted, and adding a case changes the ULIDs of later cases.

Regenerate from `workers/rendezvous`:

```sh
UPDATE_ENROLL_FLOW_REPLIES=1 ./node_modules/.bin/vitest run --config test/held-merge.config.mjs --max-workers=1 --no-isolate test/enroll-flow.integration.ts
```

## `machine-replies.json`

A JSON array. Each entry records one request and its reply: `route`, `case`, the account's
approval `mode`, `method`, `path`, the exact `request_body`, the reply `status`, the
`content-type`, `cache-control` and `retry-after` headers when present, and the exact reply
body in `reply_bytes`. It covers `POST /v1/machine/complete`, `POST /v1/machine/keys` and
`POST /v1/machine/keys/recover` in the `off`, `preparing` and `enforced` modes, and
`POST /v1/account/link` for an ordinary committed link and for a replay after the primary
account stopped being active.

The JWTs, attestations, sealed challenges and capabilities are signed or MACed with
`ACCOUNT_SIGNING_JWK` and `MACHINE_CHALLENGE_MAC_KEY` from `workers/account/wrangler.test.jsonc`
(the signing key is the RFC 8032 test key), and the enrollment authorization and token MAC
keys set by the test (32 bytes of `0x02` and `0x03`).

The replies are deterministic: the clock is fixed at `1805000000000` ms, each machine and
client key is the Ed25519 key whose seed is SHA-256 of `machine-replies:<name>`, and every
random draw comes from a generator reseeded for each named operation. `crypto.randomUUID`
is replaced too, so JWT `jti` values have the form `<8 hex>-0000-4000-8000-<12 digits>`.

Regenerate from `workers/account`:

```sh
UPDATE_MACHINE_KEY_VECTORS=1 bun x vitest run test/machine-approval-replies.test.ts --max-workers=1 --no-isolate
```
