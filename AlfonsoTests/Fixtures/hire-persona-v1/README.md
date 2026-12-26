# Hire persona samples

These samples come from the hire tool and the app hire and Ask handlers. The desktop and
phone see the same composed persona proposal, with its requested configuration
changes and a Markdown attachment. `read-persona-markdown` reads the attachment
through the app operation; its digest covers the exact prompt saved on approval.
The catalog hire samples show a head's proposal, the Entorhinal install review
v2 and its picks on the hire card, and the approval that submits those picks.
Other samples show a missing or invalid pick, an untrusted publisher, an
already-installed persona in a direct app hire, and an invalid composed persona.

`catalog-workspace-head-installed` shows a workspace head starting with an
installed persona. `catalog-workspace-head-proposal` shows the install review
for a proposed workspace head whose persona is not installed. Its title appears
with the scoped package name. Direct workspace installs are recorded in
`../hire-app-v1/`.

Removing the old workspace role section changes the digest of a composed persona
that extends a built-in template. The hire and approval reply shapes are unchanged.

Request, artifact and session IDs are synthetic. Verify the samples with:

```sh
cargo nextest run --locked -p prefrontal-core-module --lib --bins \
  -E 'test(/hire_persona_samples_match_real_handlers/)'
```

Set `UPDATE_HIRE_PERSONA_VECTORS=1` to regenerate the JSON and its checksum.
For a read-only checkout, also set `HIRE_PERSONA_VECTORS_OUTPUT_DIR` to a writable directory.
