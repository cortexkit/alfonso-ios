# A failure says why: `causes` beside `failure`

`before/` is what Voice and Media sends today, `after/` what its next version sends (`next` d9fcd4e). The only difference in each pair is the new member
`causes` beside `failure` (media contract 0.3.8, `media.failure.causes`); `failure` itself has the same bytes. A test makes these files from real answers.

| What | Files |
|---|---|
| `media.status` of a failed voice message | `desktop-voice-message/status_failed`, `phone-voice-message/status_failed`, `catalog-trust-v1/voice-message-failed`, `spend-limit-v1.1/voice-message-key-limit`, `local-speech-v1/status_*` |
| The end of a call in `realtime.watch` | `catalog-trust-v1/gemini-call-ended`, `catalog-trust-v1/gpt-live-call-ended`, `phone-gemini-live-v1/watch_ended_spend_limit_reached`, `spend-limit-v1.1/call-ended` |
| The end of a dictation on the computer | `catalog-trust-v1/computer-dictation-ended`, `spend-limit-v1.1/dictation-ended`, `spend-limit-v1.1/dictation-ended-unsynced` |
