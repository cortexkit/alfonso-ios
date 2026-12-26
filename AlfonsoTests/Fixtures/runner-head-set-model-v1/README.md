# runner_head.set_model v1

Samples come from `runner_head_set_model_using` with the selection tests' stand-in runner and from the `agent.details` serving builder.
Each JSON file records `request`, the handler's `operator` context, and `reply`.
`operator` is test context, not a request parameter or an app-supplied attestation.
Success replies are handler results; the transport's `{result: ...}` envelope is not included.
Refusals retain the handler's `code`, `message`, and optional `detail`.
The runner accepts `anthropic / claude-opus-5-5` with `standard` or `fast` tier.
The initial binding selects `anthropic / claude-sonnet-4-6` with the default `standard` tier.

## Cases

- `changed.json`: changes the model and tier to Opus, variant medium, tier fast; the runner accepts one immediate refresh. `refresh` carries only `generation`, `outcome`, `policy` and `applies_from_next_run`.
- `unchanged.json`: repeats the accepted selection; `changed` is false and `refresh` is null.
- `refused-operator-required.json`: a non-operator receives `operator_required`.
- `refused-invalid-shape.json`: an extra model field receives `invalid_params`.
- `refused-blank-field.json`: a blank provider receives `invalid_params`.
- `refused-bad-tier.json`: tier turbo receives `invalid_params`.
- `refused-not-runner-head.json`: an OpenCode plugin head without a runner binding receives `runner_head_not_runner_head`.
- `refused-scope-mismatch.json`: the binding's stale native session receives `runner_head_scope_mismatch`.
- `refused-head-selection-unadvertised.json`: a runner without `head_selection` receives `runner_head_head_selection_unadvertised`.
- `refused-session-change-unadvertised.json`: a runner without `session_change` receives `runner_head_session_change_unadvertised`.
- `refused-unsupported-model.json`: the runner refuses with detail `plan.model / unsupported_model`.
- `refused-unsupported-tier.json`: the runner refuses with detail `plan.model.service_tier / unsupported_tier`.
- `details-runner-head.json`: read-back includes `runnerHeadModel` at tier fast, `runnerModule: thalamus-harness`, `runnerHarness` (the harness on that runner, which the model picker passes to `route.head_choices`), and one pending plan change since 3 ms.
- `details-pending-non-model.json`: a system-text change waits for a rebuild; `appliedRunnerHeadModel` equals `runnerHeadModel`, including the variant and fast tier.
- `details-pending-model.json`: a model pick has been accepted but not applied; `appliedRunnerHeadModel` still names Sonnet at the default standard tier, while `runnerHeadModel` names Opus, variant medium, tier fast.
- `details-plugin-head.json`: an OpenCode plugin head has none of `runnerHeadModel`, `runnerModule` or `runnerHarness`.

`appliedRunnerHeadModel` is omitted when nothing is pending, when the applied
plan has no model (as in the original `details-runner-head.json` sample), and
for plugin heads. It is never null.

## Capture and comparison

Fixture IDs and stored records are fixed before the handlers run. After model
selection, the pending request's stored timestamp is set to 3 ms before the
details handler runs, so its pending clock is deterministic.
No reply field is normalized; unexpected field or byte changes fail verification.
`SHA256SUMS` covers all sixteen JSON files in filename order. The original
fourteen samples are unchanged.

## Reproduce

Run from the repository root:

```sh
UPDATE_RUNNER_HEAD_SET_MODEL_VECTORS=1 cargo nextest run --locked \
  -p prefrontal-core-module --lib --bins \
  -E 'test(/runner_head_set_model_vectors_match_real_handlers/)'
```

Omit `UPDATE_RUNNER_HEAD_SET_MODEL_VECTORS` to regenerate in memory and compare the files and `SHA256SUMS` byte-for-byte.
Run regeneration and verification using the build-server `bash` tool with
`runon: "linux,8c,32gb"` (Linux, eight vCPUs, 32 GiB of memory). For regeneration,
set the tool's `return_paths` array to the following repository-relative paths
so the generated remote files replace their local copies:

- `test-vectors/runner-head-set-model-v1/details-pending-model.json`
- `test-vectors/runner-head-set-model-v1/details-pending-non-model.json`
- `test-vectors/runner-head-set-model-v1/SHA256SUMS`

The generator does not rewrite unchanged files.
