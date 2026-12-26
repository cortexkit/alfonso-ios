# Account login replies

`replies.json` is generated from the real account Worker routes in the Workers test pool.
The generator (`workers/account/test/account-login-replies.test.ts`) compares the file byte
for byte during the account suite. Regenerate from `workers/account`:

```sh
UPDATE_ACCOUNT_LOGIN_REPLIES=1 bun run vitest run test/account-login-replies.test.ts --max-workers=1 --no-isolate -t 'pins ordinary account login replies'
```

`catalog-claim-and-first-key-replies.json` separately pins the start and completed poll for
personal and organization-scoped catalog claims with a first-key follow-up. Regenerate just
this file from `workers/account`:

```sh
UPDATE_ACCOUNT_LOGIN_REPLIES=1 bun run vitest run test/account-login-replies.test.ts --max-workers=1 --no-isolate -t 'pins claim and first-key login replies'
```

`catalog-claim-and-recover-key-replies.json` pins the same start and completed poll for
personal and organization-scoped catalog claims with a recovery-key follow-up. Regenerate
just this file from `workers/account`:

```sh
UPDATE_ACCOUNT_LOGIN_REPLIES=1 bun run vitest run test/account-login-replies.test.ts --max-workers=1 --no-isolate -t 'pins claim and recover-key login replies'
```

`address-has-account.json` records what the call that finishes a sign-in answers when an unknown
way of signing in comes with an address that already has an account: `409 address_has_account` with
the known `methods` for an emailed code, a poll (and the same poll again), native Apple and native
Google, also when the sign-in is for deleting the account. It ends with the same address accepted
with `second_account: true`, and `second_account: "yes"` refused with `400`. Regenerate just this
file from `workers/account`:

```sh
UPDATE_ACCOUNT_LOGIN_REPLIES=1 bun run vitest run test/account-login-replies.test.ts --max-workers=1 --no-isolate -t 'pins the refusal of a second account'
```

`phone-replies.json` records the native Apple and Google routes, the GitHub and Apple app
return and code redemption, and signing in with an existing passkey. It covers
normal sign-in, deletion sign-in, disabled routes, and refusals, and the two files
on `account.cortexkit.io` that name our apps for Apple and for Android. The passkey cases include an
Android app's origin, and its refusal while switched off and on an account link. The
Google cases include the token of an Android app and the audience and `azp` pairs that
are refused. The GitHub and Apple callbacks record the `Location` header on success and
on the `cancelled`, `expired`, and `refused` returns. Apple's callback body is a
URL-encoded form, unlike the JSON bodies of the other requests. Regenerate it from `workers/account`:

```sh
UPDATE_PHONE_LOGIN_REPLIES=1 bun run vitest run test/phone-login.test.ts --max-workers=1 --no-isolate
```

Phone vectors use the same record format, plus `location` and `referrer-policy`
when present. Placeholders in redirect URLs stand for URL-encoded parameter
values. Phone `<code>` is an opaque 43-character base64url value in a GitHub or Apple
return, or eight decimal digits in a passkey callback. Provider tokens,
credential bytes and signatures, deletion attestations, and the verifier the
phone uses to prove it started the GitHub or Apple sign-in are replaced by placeholders.
The inputs and provider identities are test-only.

Review any diff; regenerating does not approve a changed reply. Each case records its
name, HTTP request (`method`, `path`, `body`), reply status, relevant reply headers
(`content-type`, `cache-control`, `retry-after` when present), and reply `body`. Bodies
are strings of wire bytes, not parsed JSON objects. A request body of `null` means no
body was sent. The generator substitutes only the values listed below, leaving member
order, whitespace, and all other reply bytes intact.

## Cases

| Route | Recorded cases |
|---|---|
| `/v1/login/start` | GitHub and Google device-flow starts; unknown provider, malformed JSON, an unsupported intent, and an upstream start failure (`502`). |
| `/v1/login/poll` | Pending, an early poll (`slow_down`), upstream `slow_down`, ordinary completion, unknown handle (`expired`), provider error, denied, and missing handle. |
| `/v1/login/email/start` | Code sent, address rate-limited, invalid address, and an unsupported intent. |
| `/v1/login/apple/start` | Authorize URL with no request body, and an unsupported intent. This route needs no valid JSON body for an ordinary start; the Apple callback is not part of these vectors. |
| `/v1/login/passkey/prepare` | Browser address for signing in with an existing passkey, and an unsupported intent. The browser shows an eight-digit code, which goes to `/v1/login/verify` with the same handle. |
| `/v1/login/verify` | Ordinary email-code completion, wrong code (`invalid`), fifth wrong attempt (`too_many_attempts`), correct code after the handle expires, and missing code. |

Every route also records a `GET` refusal (`404 not_found`) and a per-IP rate-limit
refusal (`429 rate_limited`, `Retry-After: 900`). The generator seeds each real rate
bucket at its limit before sending the recorded request and freezes the clock. This
avoids hundreds of unrecorded requests while keeping the real refusal code path.

Poll and verify outcomes are JSON `status` values under HTTP 200, even for several
failures. Poll backoff uses the JSON `retry_after` field, not `Retry-After`. The email
address limit also returns HTTP 200: `status: "rate_limited"` with a handle, the same
`expires_in` as a successful start, and no `Retry-After`.

## Placeholders

| Placeholder | Where it appears and what the real value looks like |
|---|---|
| `<login_handle>` | `login_handle` in requests and replies: 32 random bytes encoded as 43 unpadded base64url characters, opaque to the client. In Apple's `authorize_url`, `state` carries the same handle and the marker is percent-encoded. In the passkey `browser_url`, the part after `#` is the same handle. Its `http://localhost` is the test configuration; the live service sends `https://account.cortexkit.io`. Repeated markers across cases need not refer to the same handle. |
| `<unknown_login_handle>` | A request handle of the same format that has not been issued. |
| `<user_code>` | `user_code` in GitHub and Google start replies: provider-issued display text, typically uppercase letters or digits with a separator. |
| `<apple_nonce>` | `nonce` in Apple's `authorize_url`: a separate 32-byte random value encoded as 43 unpadded base64url characters. The marker is percent-encoded. |
| `<email_code>`, `<wrong_code>` | `code` in verify requests: eight decimal digits, including leading zeroes. The latter is deliberately different from the issued code. |
| `<identity_token>`, `<authorization_code>`, `<id_token>` | In the native `complete` requests: Apple's signed identity token and authorization code, and Google's signed ID token, unchanged from the system sign-in. |
| `<account_jwt>` | `account_jwt` in complete replies: an Ed25519-signed compact JWT (three base64url segments separated by dots). |
| `<claim_attestation>`, `<first_key_attestation>` | `attestation` and `followup_attestation` in catalog complete replies: distinct Ed25519-signed compact JWTs, bound to the `claim` and `first_key` actions respectively. |
| `<recover_key_attestation>` | `followup_attestation` in a catalog complete reply for recovery: an Ed25519-signed compact JWT bound to the `recover_key` action. |
| `<signin_context>` | `signin_context` in complete replies: a base64url-encoded JSON payload and HMAC-SHA-256 tag separated by a dot. The tag binds the context to its accompanying JWT through the JWT's hash in the payload. |

Only dummy identities and test-pool keys are used. GitHub and Google replies are
scripted, email delivery is captured in the pool, and Apple start builds its URL from
the test configuration without contacting Apple. The test pins `Date`, random draws,
and UUIDs; it advances the clock to exercise polls and real code expiry. No usable
credential is written to disk.
