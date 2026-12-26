# Room reads with verified user words

Real-handler samples of the operator room reads the apps use, for one synthetic room. The original three files contain three posts:

1. A post citing an ask the user answered on the phone.
2. A post citing part of a chat message the user sent.
3. An ordinary post.

| File | Read |
|---|---|
| `rooms-read.json` | `rooms.read` |
| `rooms-read-for-user.json` | `rooms.read_for_user` |
| `rooms-posts-watch.json` | `rooms.posts_watch` |
| `rooms-read-clarification.json` | `rooms.read`, a later post citing an unanswered ask's two user clarifications |

The original three reads return the same raw event rows and remain byte-identical. The clarification sample captures one later post separately.

## `body.verifiedWords`

When an agent posts with `attest`, core resolves each citation at send time and freezes the user's exact words into the post's event body as `verifiedWords`. An ordinary post has no `verifiedWords` key. Each entry has a `kind`:

- `ask`: `ask_id`, `question`, `options` (as the ask offered them), `answer`, `answered_at` (epoch milliseconds), and `channel`, which is `phone`, `desktop_app` or `apps`. An absent `channel` means core didn't record where the answer came from.
- `ask_clarification`: `ask_id`, `question` (the ask's current question), `text` (the user's exact clarification), and `clarified_at` (epoch milliseconds). An optional `channel` is `phone`, `desktop_app` or `apps`, only when core recorded it. Clarifications are not answers or approvals. An unanswered ask yields one entry per user clarification, oldest first; agent-appended context is excluded. An answered ask yields only its `ask` entry. The sample's clarification entries omit `channel` because ask threads do not record it.
- `user_message`: `message_id` (the app's client message id), `part_index` (the cited part of that message) and `text` (that part's exact text).

Core checked these entries against its own records, so draw them as the user's own words, apart from the agent's post text. Show `text` and `answer` as plain text; they may contain markup characters and newlines.

`SHA256SUMS` covers the four JSON files. Regenerate through `phone_watch::tests::room_verified_words::app_reads_capture_room_verified_words_unchanged` with `RECORD_ROOM_VERIFIED_WORDS_SAMPLES=1`.
