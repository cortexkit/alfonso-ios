# Pre-Occipital outbox

`entry.json` is the byte-for-byte file written by `OutboxPersistence.save` at
app commit `22e704bffde7d0b9a6d516655f1371f45568db39`, before changing any
production code for the reader switch. A temporary simulator test saved a pending
entry with both `route` and `lastAttemptRoute` set to `.thalamus`, then captured
the file's bytes. It contains no attachments.

The compatibility test loads this file through `OutboxPersistence.loadAll`,
restores the outbox, and sends the original message id through Occipital.
