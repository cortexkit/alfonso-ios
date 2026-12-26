# Repository approval plumbing

The reader and signer follow claustrum's `docs/wire-contract-v1.md` §17 at
`manifest-binding-vectors-v1` (tag object
`a8740ca0d8dabf39ebc170f2997cff9fd93541be`, commit
`c2a9ce2eaf99da646160eeb0c73d6b11d9341cbf`). The held sample and its producer
checksum inventory are in `AlfonsoTests/Fixtures/manifest-binding-vectors-v1`.

Statements must have exactly the v1 members and types, readable installation
permissions, an unexpired deadline, and RFC 8785 canonical bytes. The phone hashes
those exact bytes with SHA-256. The allow-only v1 envelope commits that hash and
request id, this phone's fingerprint, and the issue time. The registered P-256
approval key signs the envelope with SHA-256; the signature is DER encoded and
both envelope and signature use unpadded base64url on the wire.

## Card integration

Cingulate's `manifest-binding-v1` annotated tag
`3715bbc15ef8fbb2cf3d02916bb3ad1827539b86` names commit
`5f32467eff9f079798d30d161cb45e474d64a63a`. The whole tagged folder is held under
`AlfonsoTests/Fixtures/manifest-binding-v1` and pinned in `project.yml`.
The phone projection uses kind `manifest_binding`, body `manifestBinding` and
recorded answer `manifestBindingAnswer`. Nested keys retain snake_case. The
requester alone uses `manifest_binding` and `manifest_binding_answer`.
Phone answers send `choiceId`, `elicitationId`, `clientFeatures`, and the exact
`envelope_b64url` for allow only; no answer object or signature goes to Cingulate.

- Strictly decode the unpadded base64url, then construct
  `ManifestBindingStatement(bytes:nowMillis:)` from those raw bytes. Draw the
  repository, bot slug, Fonso ID, permissions, and expiry from
  that value only. Resolve a Fonso's display name separately from its id.
- Cingulate also serves `repo`, `app_slug`, `installation_permissions`,
  `agent_id`, top-level `expiresAtMs`, and `statement_sha256`. Require all six with their
  proper types, construct `ManifestBindingStatement.ServedFields`, and call
  `requireMatching` before enabling approval. Never use those redundant fields
  as display or signing authority. A mismatch makes the card unreadable.
- Use the shared `SecretPhoneKeys` and this phone's `deviceFingerprint` with
  `ManifestBindingApproval`. The signer has no key maker, but the session's
  `prepare()` may create and register this phone's shared keys before Face ID.
  Cancellation therefore means nothing was approved, not that nothing was sent.
  Declining neither signs nor calls the vault.
- Resolve the home vault with the existing home discovery and use that
  computer's client for `approveManifestBinding`. The statement itself carries
  no home member id; do not infer the home from the computer that filed the card.
- Persist an ambiguous call's effect id with the pending card. Use
  `settledManifestBindingApproval(effect:timeout:)` to read this phone's transport
  store, not a vault query. Unknown stays unknown, without blind resend or retry
  controls. The sample's exact-resend reply tests decoding, not a phone retry
  policy.
- Give `ManifestBindingRefusal.sentence(computerName:)` the paired computer's
  display name. Never render server messages or raw refusal codes.

`ManifestBindingCardView` uses the secret-card layout. Allow first resolves the
home, then reuses its cached `SecretVaultSession` to sign, approves at the vault,
and answers the card only after acceptance. Decline only answers Cingulate.
Expired cards cannot sign or submit either choice. A late answer is a refusal,
not a new recorded decision.

Final vault refusals (`superseded`, `expired`, `already_bound`,
`bound_to_other_agent`, `unknown_version`, and `stale_base`) leave the refusal
sentence above a primary Decline action, with no Allow or Face ID button. Decline
still answers Cingulate so the repository is not proposed again. The store keeps
the refusal in memory per card, including when the card is reopened; it is never
written to disk. A fresh answered, expired, or withdrawn card read takes precedence.
Other refusals, including unrecognized codes, and Face ID cancellation keep Allow
available. Signing, journal entries, and uncertain-outcome recovery are unchanged.

`ManifestBindingJournal` keeps the routing keys, exact envelope and transport
effects, never the statement, repository or permissions. It is saved before the
vault call so a crash cannot enable a blind retry. The vault-approved fact is
independent of card settlement and remains journaled, including after a conflict,
expiry or withdrawal. A non-allow card ending never means the vault changed
nothing. Corrupt or unreadable journal data blocks further approvals; another
card for the same proposal cannot bypass an existing journal entry.

The phone binds a tap to the displayed statement hash. After both home discovery
and Face ID it rechecks the store's current pending record, redundant served
facts and settled-elsewhere markers before dispatch. A stale signature is
discarded. Every home claim must identify the claiming computer's own paired
member. Fonso names are used only when directory entries for the signed Fonso ID
agree on a nonempty name; otherwise the signed id is displayed.

### Tracked effects and retry limits

SubcFed's public `callManagementTracked` forms accept a `preSendCheck` closure,
but it is `@Sendable () -> Bool`, with no effect argument. No public form takes a
caller-chosen id or assignment callback. In `SubcFedClient.swift:537–557`, the
private implementation records `onEffectAssigned` locally and returns it only
with the reply or error. The app cannot persist the vault effect before dispatch.
A kill during that window leaves the prewritten unknown marker; the vault call
is never resent. No SDK change is made here.

Card answers queue for the shared answer slot. The started marker is saved at
dispatch, and the returned or failed call's answer effect is saved separately.
Relaunch settles that effect first. Proved-not-sent calls allow one direct retry.
A refusal code, known or unknown, always requires reading the card before another
answer attempt. A matching closed card settles as a conflict without another send.
When an outcome is unknown, a fresh, matching pending card read may
permit only the exact same choice and envelope, never another vault call. Each
recovery pass sends at most one such retry; further failures stay unconfirmed
until a later card read or reopening the card.

This retry rule is explicit in the pinned Cingulate contract:
`docs/contracts/consent-phone-v2.md:287–292` requires the same decision binding
and forbids replacing the recorded envelope. The inherited v1 contract at
`:245–252` permits the same choice after a pending read under first-settlement-wins.
`ElicitationRecord.swift`'s `ElicitationAnswerOutcome` documents same-choice
idempotence; `ElicitationReplyParser.answerOutcome` treats `alreadyAnswered` as
settled and a different settled choice as conflict. Repository replies additionally
must match the attempted card id, kind and statement hash. A reported allow must
bind its decision and statement hash, and its envelope hash when this phone sent
one. Inconsistent records remain unconfirmed, never allowed.

### Permission names

The pinned vault §17 (`wire-contract-v1.md:3577–3588`) requires a GitHub permission
map with read/write/admin values but gives no name grammar or map size bounds.
The phone applies this fail-closed fallback:
`^[a-z][a-z0-9_]{0,63}$`, a nonempty map, and at most 64 entries. This needs to be
added to the producer contract. Labels replace underscores with spaces and
capitalize the first letter; the ASCII grammar prevents distinct valid names
from collapsing to the same label. Foundation's control-character set contains
Cf format controls on iOS, but not U+2028/U+2029; the explicit grammar rejects all
of them without relying on that set.

The device build advertises `manifest-binding-approval` on list/get/watch.
Repository answers declare that feature alone, matching the tagged samples.
Simulator builds do not advertise signature-backed cards. Sealed pushes show
only the vouched Fonso's name, never the card subject, repository or permissions.
