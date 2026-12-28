# Contributing to Alfonso for iOS

This repository does not take outside pull requests yet. Bug reports are welcome as issues; report security problems privately as described in [SECURITY.md](SECURITY.md). The rest of this guide is how changes are made and landed here.

## The gate

A change is ready when all of these hold on the commit you intend to land:

- **The suite is green.** `scripts/run-suite.sh` passes: Swift Testing ran at least one suite and no test failed or recorded an issue, even on a retry. GitHub's run splits the same tests over several machines and judges them by the same rules (`scripts/lib/check-tests.sh`).
- **The project file is current.** `Alfonso.xcodeproj` is generated from `project.yml` but committed. After adding, moving or removing a source file, run `xcodegen generate` and commit the regenerated `project.pbxproj`. A changed package dependency also changes the committed `Package.resolved`.
- **A bug fix comes with a test that fails without it.** Show once that the new test fails on the code before the fix, for example with `scripts/mutation-check.sh`, and name that test. A test that passes both with and without the fix is not a test. Feature work doesn't need that demonstration: the reviewer reads the tests against the change's rules and asks for any that are missing.
- **Both directions are tested where they exist.** "A coded refusal retracts the message" and "a codeless error does not" are two tests.

## Commits

- One coherent change per commit. The first line says what changed in the imperative; the body says why, for a reader who was not there.
- If a change makes an existing test fail and you change the test, say why in the commit message. A test is a claim that a property mattered; rewriting it to its opposite silently deletes that claim.
- Never suppress a type error or delete a test to make a build or suite pass.
- Comments explain the reason for a reader with no context. Do not reference task ids, review rounds or conversations a later reader cannot see.
- Never commit signing material. `.gitignore` refuses `*.p8`, `*.p12`, `*.cer`, `*.certSigningRequest` and `*.mobileprovision`; keep App Store Connect keys outside the repository.

## Landing on main

`main` only fast-forwards to a commit whose [tests workflow](.github/workflows/tests.yml) run on GitHub concluded success (see [Testing](docs/testing.md#what-ci-runs)). `scripts/train-push.sh` does the landing:

```sh
scripts/train-push.sh <train-name>                 # push, wait for CI, land on green
scripts/train-push.sh <train-name> -- <command...> # run a quick local smoke first
scripts/train-push.sh <train-name> --land          # CI already green; finish the landing
scripts/train-push.sh <train-name> --on <parent>   # stack on a train whose CI is still running
```

It needs a clean tree, `git`, `python3`, `jq` and the GitHub CLI (`gh`). It pushes `HEAD` to `train/<train-name>`, watches the tests run for that exact commit through `scripts/watch-ci.sh`, and fast-forwards `main` to it when the run succeeds. One train runs per worktree, and one process per train name. If `main` moves while CI runs, the train rebases onto it, pushes again and waits for a fresh run, up to three rounds; a green run for the old commit never lands the rebased one. A red run is never retried.

A train built on another train that hasn't landed yet (named with `--on`, or found as the nearest unlanded train below `HEAD`) starts its CI at once and lands only after its parent is on `main`. If the parent goes red or changes, fix and push the parent, then run the child again with `--restack`.

| Exit | Meaning |
|---|---|
| `0` | Landed on `main`. |
| `1` | CI was red, or a push reported success without moving the remote. Fix, commit and run again with the same train name. |
| `2` | Refused before CI: bad usage, a dirty tree, a failed smoke, no CI run found, or a blocked stack (its parent red, changed or gone, or the wait for it ran out). |
| `3` | `main` kept moving through three rounds, or the rebase conflicted. |
| `4` | CI is green but landing failed. Run again with `--land`; it needs no new CI run. |
| `5` | A GitHub CLI query failed; the train stopped rather than treat the missing answer as empty. |

The five files behind this (`scripts/train-push.sh`, `scripts/watch-ci.sh`, `scripts/check-path-deps.py`, `scripts/lib/operator-gh.sh`, `scripts/lib/workflow-gates.py`) are copied byte for byte from cortexkit/aft and never edited here. Update them by copying all five again.

A merge is landed the same way: the gate runs on the merge commit itself, and `main` fast-forwards to it. A TestFlight release doesn't wait for this: it ships from any pushed commit while the same commit lands here; see [Releasing](docs/releasing.md).

## Where code goes

- **A new daemon operation** starts as a case in `FedOperation` (`Alfonso/Base/Fed/FedOperations.swift`); callers pass `.rawValue`, never a literal. Its typed call is a `ManagementClient` extension beside the feature that uses it. If a module other than the executive module serves it, add it to `FedManagementClient.moduleOverrides`. See [Transport](docs/transport.md).
- **Decoding** is tolerant of absent optional fields and decodes list rows one at a time, so one unreadable row costs only itself. Absent and unknown values stay absent; never decode a missing value as zero.
- **Navigation** uses typed routes in `Alfonso/Navigation/`; never register a bare `String` destination.
- **Push payload keys** live only in `Alfonso/Base/Push/PushPayloadKeys.swift`, which both the app and the extension compile. See the [push payload contract](docs/push-payload-contract.md).
- **Producer fixtures** go in `AlfonsoTests/Fixtures/<tag>/`, copied byte-exact from the producer's tag, with a pin in `project.yml` under `samplePins`. `scripts/check-sample-pins.py` compares them with their source. Names, ids and paths of real people never go into a sample.
- **Transport code** belongs in the SDK in cortexkit/subconscious, not here; `TransportOwnershipTests` refuses transport types declared in the app.
- **A test** goes into the folder of its area under `AlfonsoTests/`; what several areas need goes into `AlfonsoTestSupport/`. See [Where a test goes](docs/testing.md#where-a-test-goes).
- **What every area needs** goes into `Alfonso/Base/`, marked `package`; it can't name an area. See [How the parts are compiled](docs/architecture.md#how-the-parts-are-compiled).
- **Documentation** goes in `docs/`, one topic per file, named for its subject, describing the code as it is now. Start from the [architecture](docs/architecture.md).
