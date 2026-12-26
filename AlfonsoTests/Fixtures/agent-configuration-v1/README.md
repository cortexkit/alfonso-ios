# Agent configuration v1

These samples come from Prefrontal's real management handlers with a trusted
desktop or a paired phone route. Each case lists the method and parameters,
followed by the wire reply. `watch_hint` records the initial and changed
StreamData bodies: apps read `agent.configuration` again after a hint.

The fixture uses a persona with mandatory, recommended and optional items.
It captures an untouched configuration, a batch of per-item changes and its
replay, a subsequent read, and a read while Basal's codemode tool provider is down.
`after_catalog_install` shows a flow enabled (`checked: true`) by a saved
per-agent generation. The skill from that generation is omitted because it
isn't served by the computer's current install set.
`installed_unlisted_catalog_flow` shows an installed, settings-free catalog
flow in `other.flows`, unchecked because the persona does not declare it and
no checked choice has been saved for the agent.
`flow_change_must_be_alone` refuses turning on an unlisted catalog flow in
the same request as another change. `flow_change_unconfirmed` shows a
retryable response when the turn-on request is replayed while still pending.
`flow_change_pending` refuses a second turn-on of the same flow under a
different `request_key` while the first is still pending. `flow_change_applied`
replays the original `request_key` after Automations confirms and returns the
applied outcome with the new revision. `flow_not_installed` shows the reply
when the flow is not installed on this computer. `flow_change_refused` shows
the engine refusal with the Basal code in `detail.code` (`version_revoked`).
The fresh read includes a direct-only capability. The remaining cases cover
the configure refusals and a hire with an initial configuration, including a
refusal before identity creation and replay of a successful hire.

`plugins` records the installed plugin rows and their on/off states from Plexus.
`plugins_unavailable` shows an empty `plugins` list with `pluginsUnavailable`
when Plexus cannot be reached. A plugin change is refused; switch plugins off through Plexus or Cingulate.

`option_save` records an option and a capability saved together in one revision.
`after_option_save` shows the saved `reply_style` as `value` and the runner's
last accepted style as `applied`. The option's `values` include ids and titles,
not the tools that each value selects. `option_unknown_id` and
`option_unknown_value` show a mixed request refused without saving either change.

`agent.configuration` takes exactly one of `agentId` and `personaId`. Use
`personaId` before hiring an Alfonso. `persona_defaults` shows the built-in
`swe-head` manifest with a captured catalog from AFT, the repository tool provider,
and a fixture flow inventory, without any agent or project-specific configuration.
`default_head_configuration`
shows the same built-in groups on an agent read before any configuration is saved.
Flow rows no longer include `settings`. The plain `board-tidy` flow, the
persona-instantiated `docs-proposals` template, and the catalog flow in
`after_catalog_install` have `runs: "automatic"`. The persona declares no instance
for `phone-template` in `fresh`: it has `runs: "on_demand"` and is served without
template parameters.
Catalog flow rows, including `other.flows`, carry the mapped `template_id`;
plain-package rows omit it because their package is already the template id.
Persona-declared automatic flows carry `flow_ids`: the confirmed persona-owned
copies for the Alfonso, or `[]` if none exists. Catalog ids require an `ensured`
copy receipt. Template-only rows, user-added catalog flows and `other.flows`
omit the member; persona previews have no Alfonso and return only empty arrays
where the member is present.
`watch-file` in `persona_defaults` has no `runs` because its declared version is
not in the fixture inventory.
`direct_head_configuration` shows `browser_use` and `computer_use` served by
`cerebellum`, and `web_search` and `code_search` served by `plexus` in the applied
runner plan. `direct_head_configuration_with_omissions` shows the same agent
after a plan that omits `computer_use` and `web_search` is applied. These tools
do not appear in the read even if the corresponding capability row is present.
The preview contains the same persona and
item lists as an agent read, but omits agent ID, revision, update metadata,
persona update offer, pending plan state, and the per-option `applied` value.
`catalog_persona_checked_served` shows a preview with a manifest `title` and a
served capability that is checked by default. Its media group includes all
tools from the older image group, so the image group is not repeated in Other
tools. The declared inbox has a title; undeclared sidekick is not an optional
row. When a catalog package omits its
title, the preview uses the package name. `catalog_persona_catalog_unavailable` keeps the
row checked but reports `catalog_unavailable`: the provider is running, but its
catalog read did not produce tools. `catalog_persona_optional_served` records
an optional, initially unchecked served row with its readable tools.
`catalog_unavailable` is distinct from `provider_down`, which is reserved for a
provider the daemon catalog reports as absent or not ready.
`existing_alfonso_catalog_unavailable` reads an already-hired Alfonso whose
saved capability uses a non-default delivery and unticks its cached tool while
the provider catalog is unavailable. `existing_alfonso_catalog_unavailable_uncheck`
sends only `checked: false` for that row, and
`existing_alfonso_catalog_unavailable_after_uncheck` shows the saved provider,
delivery and unticked tool preserved by the write.
Hire starts on the persona's option defaults and does not accept option changes.
It does not compose any configurable memory items, so the reply has no memory
rows. A persona preview does not have plugin rows, because those belong to an
individual agent.
`persona_not_found` and `catalog_persona_not_found` show that unknown built-in
and unserved catalog ids both return `persona_not_found` without `detail`.
`unready_hire_persona` shows the configured catalog id with `version: null`,
and `hire_in_progress` refuses to configure that Alfonso while fenced.
`agent.configuration_watch` still takes only `agentId`.

`mandatory_flow_previously_off` records an older disabled mandatory copy;
`mandatory_flow_turn_off_refused` records the refusal to disable it again.
`mandatory_flow_turn_on` and `mandatory_flow_restored` record the recovery.
`flow_unavailable` records the refusal to turn on a flow whose package, automation or needed module is unavailable on this computer.
These are named entries in `samples.json`.

New moves use `prefrontal-agent/3`, which carries the saved configuration.
`SHA256SUMS` pins the generated `samples.json`.

From the repository root, regenerate with:

```sh
UPDATE_AGENT_CONFIGURATION_VECTORS="$PWD/test-vectors/agent-configuration-v1" cargo nextest run --locked -p prefrontal-core-module --bins -E 'test(=dispatch::agent_hire::samples::configuration::agent_configuration_app_samples_match_real_handlers)'
```

Run the same filtered test without the environment variable to check for drift.
