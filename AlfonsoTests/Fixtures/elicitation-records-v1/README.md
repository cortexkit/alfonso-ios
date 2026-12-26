# Consent push plaintext v1

`push-new.json` and `push-retraction.json` are copied byte for byte from
prefrontal-core's `test-vectors/elicitation-records-v1/` at the published tag
`elicitation-records-v1`. `ElicitationVectorTests` pins their SHA-256 digests and
the annotated producer tag object.

Core's push sender still delivers Cingulate approval-card notifications in
these shapes. A new card carries `{elicitationId, kind: "elicitation", eventAtMs}`;
its silent retraction carries `{elicitationId, kind: "retraction", eventAtMs}`.
The id key distinguishes a consent card from an ask, while `kind` identifies
the event. Lock-screen copy remains generic.

The former core list, get, answer and post-approval execution record samples
are no longer held here.
The phone reads and answers cards only through Cingulate's `consent.*` operations;
its live record and outcome samples are pinned separately, including
`consent-phone-v1`, `consent-no-expiry-v1` and `consent-session-ended-v1`.
