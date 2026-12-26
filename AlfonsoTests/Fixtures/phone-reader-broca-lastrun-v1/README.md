# phone-reader-broca-lastrun-v1

Recorded on 2026-10-26 from the iOS simulator against the production harness module,
through Callosum, reading real Broca workers. Each `NN-name.request.json` is the request
the phone sent and `NN-name.json` the reply it received. The home path of the recording
machine's user is replaced by `/Users/user-redact`, keeping every byte length. The ids of the workers, folders, shells and simulators are invented, with the same length.

This copy holds only the files that a test reads, 01 to 03. The arguments of the tool calls in
`03` are replaced by an invented command.

| Files | Session | What it shows |
|---|---|---|
| 01-02 | A worker whose run was cancelled mid-turn | `lastRun` on session details and on the newest page: `state` and `reason` are `cancelled`, with no `error`. |
| 03 | A finished worker of 151 messages | The newest page (ordinals 145-150) carries `lastRun`. |

`SHA256SUMS` lists every file.
