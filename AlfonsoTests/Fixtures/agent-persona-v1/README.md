# Alfonso details persona picker

These samples come from the core management handler using a local desktop
operator route. `SHA256SUMS` pins every JSON capture in this directory.

- `details-builtin.json` and `details-catalog.json` show the additive `persona`
  field on `agent.details`. Treat it as optional when reading older core replies
  or replies for agents that are not Alfonso heads (workers have no persona). The catalog source uses the active revision's
  recorded package and version, not the agent's saved built-in selection.
- `choices-builtin.json` and `choices-catalog.json` show `agent.persona_choices`
  before and after the computer serves an installed root persona. Built-ins
  are first, and served root personas for Alfonsos are selectable. Dependency
  and quick-session personas are omitted. Only the built-in head fallback has
  `default: true`, which an app
  can use to preselect a persona for a new hire before sending its id.
  `choices-without-agent.json` omits `current`; `choices-local.json` and
  `choices-unready.json` show non-selectable current personas.
- `choices-catalog-titles.json` shows a titled package, a package that falls
  back to its name, and a titled package outside the `@cortexkit` namespace.
  Every choice includes a string `title`.
- `set-now.json` and `set-next-refresh.json` show the two accepted `apply` values
  on `agent.set_persona`. `set-default.json` omits `apply` and uses
  `next_refresh`, leaving delivery to the next plan rebuild. `now` requests an
  immediate flush on an adopted head. The fixture has no
  runner session attached to the agent, so no reply reports a plan sent.
- `set-catalog.json` selects an installed root persona; `set-from-catalog.json`
  selects the fallback without advancing the applied catalog revision.
- `refused-apply.json` records an unknown `apply` value. `refused-catalog.json`
  refuses a non-root catalog persona. `refused-hire-in-progress.json` refuses
  a switch while the first-plan fence is held.

The published `agent-details-v1`, `agent-details-v2`, and
`agent-details-runner-harness-v1` samples remain unchanged. Their tests compare
the corresponding live replies with the additive persona field removed.

Regenerate from the repository root:

```sh
UPDATE_AGENT_PERSONA_VECTORS=1 cargo nextest run --locked -p prefrontal-core-module \
  --bin ck-prefrontal -E 'test(=agent_details_vectors::agent_persona_vectors_match_real_handler)'
```

For remote captures, also set `AGENT_PERSONA_VECTORS_OUTPUT` to an untracked
output directory and copy its `agent-persona-v1` captures and checksum file back.
Run the same filtered test without the update environment to verify the pins.
