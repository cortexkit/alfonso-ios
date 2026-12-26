# Entorhinal single-session read samples

`session-for-harness.json` is pinned byte for byte from Entorhinal commit
`0722cdb021b5` (annotated tag `agent-sessions-v1.5`), path
`test-vectors/agent-sessions-v1/session-for-harness.json`.

SHA-256: `32ec4b73a8571b8d534b76c4858d4d0190063c8343fe5aea5f2630e50a2c9544`.

The samples cover session `worker`, session `head` (with no runner), an ended
session held on another computer, a missing session, and an unknown request field.
The route tests read these files from the source tree, not the test bundle.
