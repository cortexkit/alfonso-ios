# User-send refusal samples

Sample-set tag: `user-send-refusals-v1`. These samples call the real
`session.enqueue_user_message` manager handler with the authenticated caller
fields supplied by the fixture. Requests omit the caller fields that the transport
stamps; `reply` is the complete result
or error frame body, not a client-side reconstruction. `SHA256SUMS` covers every
JSON sample in this directory.

- `send-through-app-server.json`: a runner-hosted head refuses the legacy core
  path with `send_through_app_server`. Its detail identifies the head, its runner,
  and the unique module declaring `app-server/v1` (or null when none is found).
  Retrying through core cannot send the message; the app must keep it and send
  through the app server instead.
- `without-app-server.json`: the same refusal when core cannot find an app
  server; `app_server` is explicitly null, not omitted.
- `head-moving.json`: a head whose inbox `move_hold` is active refuses with
  `head_moving`. The app keeps the message, waits `retry_after_ms` (5000), looks up
  the head's host again, and sends there.
- `head-moving-on-runner.json`: when both conditions apply, `head_moving` wins.
- `accepted-opencode1.json`: an OpenCode 1 head still accepts a user message.
- `runner-attachment-refused.json`: a runner-head send with a committed photo
  upload refuses before pinning or adopting the attachment or recording a receipt.
  The existing upload and the complete store remain unchanged.

Clients must branch on `code` and `detail`, not the human-readable message text.
The attachment id and accepted effect id are normalized because core generates
them. No message text, error code, refusal detail, or receipt field is omitted.

## Regeneration

From the repository root, regenerate locally:

```sh
USER_SEND_WRITE_VECTORS=1 cargo nextest run --locked -p prefrontal-core-module --lib -E 'test(/user_send_refusals::samples_match_real_handler/)'
```

The same test without `USER_SEND_WRITE_VECTORS` compares the real-handler bytes
and verifies the complete checksum manifest. The refusal cases also compare the
SQLite database and write-ahead log (WAL) bytes before and after dispatch.
