# Phone reader samples with the send id echo, Broca, version 1

Recorded by the iOS app's simulator on 2026-10-25 between 22:48 and 22:50 UTC against the production harness module, through Callosum, with two Broca workers. Each reply file `NN-*.json` is the exact body the phone received. Its `NN-*.request.json` is the request the phone sent, ambient members included.

The machine's user name inside home paths is replaced by `user-redact`. In this copy the ids of the workers, folders, branches, commits, shells and simulators are invented, too. Every replacement has the length of the original, so every byte count is unchanged. The files were renamed to number both sessions in one sequence. `verify_published_set` in `tests/phone_reader_samples.rs` checks each file against `SHA256SUMS` and that no other home path remains. `SHA256SUMS` hashes the exact JSON bytes; this README is not part of it.

This copy leaves out files 03 and 05, which hold a worker's instructions and which no test reads.

| Files | What they show |
|---|---|
| `01` | `session.details` for `alfonso:bg_0000000000000001`, a worker that ran on 2026-10-23. |
| `02` | That worker's newest page (messages 4 to 9). Some tool rows there have no `createdAtMs`, because Broca recorded no time for tool results before 2026-10-24. |
| `04` | The newest page (messages 1 to 6) of `alfonso:bg_0000000000000002`, a worker started on 2026-10-25, before the send. |
| `06` | `session.enqueue_user_message` into that worker's running turn: accepted, `clientMessageId: 3363cebb-3fd4-41de-88de-ed9f9ab1a258`, `duplicate: false`. |
| `07` | The newest page after the steer landed, as user row `m8` (message 8), carrying the same `clientMessageId` as the receipt in `06`. |
| `08` | That worker's `session.details` afterwards. |

The reader takes `clientMessageId` from Broca's display history over exactly the page's range, and only when every message on the page has a write time. No other row in this set carries one: user row `m1` in `04` was the worker's launch prompt, which came with no phone id.

**Order rows by `ordinal`, not by time.** In `07`, user row `m8` has an earlier `createdAtMs` than tool row `m7`. The steer was recorded when the phone sent it, while the tool was still running, and it reached the conversation after that tool's result. `ordinal` is the order the model saw. `createdAtMs` is when each message was written, and steers can be written before the message they follow.
