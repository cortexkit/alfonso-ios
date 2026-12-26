# phone-reader-no-runner-v1

The phone naming OpenCode sessions Thalamus doesn't host: one no session has, and one
of a head that Entorhinal records with no runner. The phone team recorded it
on 2026-10-28 from an iOS simulator against the production harness module
(`thalamus-harness` `95d75e70f`). Every request names `harness: "opencode"`.
The head's session id is replaced by `ses_00000000000000000000000002`.

Apart from that id, the files are byte-identical to the recording except the user name in
one absolute path in `07-head-upload-finish.json`, replaced by `user-redact`.

## Cases

| Files | What it shows |
|---|---|
| `00-warmup-details` | `session.details` for an unknown session: `session_unknown`, `detail: {runner: null}`. |
| `01-unknown-page` | A newest page for an unknown session: the same refusal. |
| `02-head-page` | A newest page for the head: `session_unknown` naming no runner, since no runner hosts it. |
| `03-head-display-watch` | A display watch on the head ends at once with that refusal. |
| `04-head-send` | `session.enqueue_user_message` to the head: `not_found`, `detail: {runner: null}`. |
| `05`–`07` `head-upload-*` | Begin, one chunk and finish into the head: the file lands under its project's `.cortexkit/uploads/<date>/`. |
| `08-unknown-upload-begin` | `upload.begin` for an unknown session: `session_unknown`, `detail: {runner: null}`. |

## What the refusals mean

`session_unknown` with `detail.runner` tells the phone which runner Entorhinal records
for the session, so it can read through that runner's owner instead: `null` means no
runner hosts it (or Entorhinal doesn't know it). A send to such a session is refused
`not_found` with the same `detail.runner`.

Uploads don't need a runner: Thalamus finds the head's project folder through
Entorhinal's `agent.session_for_harness`, writes the file there, and the phone then
names the path in its message.
