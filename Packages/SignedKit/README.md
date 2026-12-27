# SignedKit

Reads approval cards that are answered with a signature: permissions, settings, automations, saved secrets and access to the vault. It also reads the permissions behind the options and the ticks of an ordinary card (`ChoiceGrants`). It says what a card asks for, makes the bytes to sign, and makes the answer from the signature. For the Permissions page it reads what a computer has prepared for "Confirm…" and "Allow again…" and makes the containers to publish (`PreparedRecords`). For the review of an installation it says which ticks need a signature and reads the permissions behind them (`ReviewPromises`, `ReviewGrants`), and for a plugin that is turned on for a Fonso what the computer has prepared (`PluginAccess`). The app hands over the computer's replies for both as they came, never a value that was read and written out again. It never signs, and has no state, clock or connection.

The reader is the Rust crate `phone-signed` from [cortexkit/alfonso-rules](https://github.com/cortexkit/alfonso-rules), the rules that the Alfonso apps share, so both phones say and sign the same thing. It's the app's only reader of permission cards. `AlfonsoTests/SignedKitParityTests` compares its reading of every recorded one with the table in `AlfonsoTests/Fixtures/signed-permission-readings-v1`, and sends the other kinds of cards also through the app's own Swift readers.

## The approval machine

`ApprovalMachine` wraps the stateful `phone-approval` crate. The app does not use it yet. One actor owns the handle and gives it every event in order. The machine returns the next actions, any changed page, and the steady time at which it needs a tick. The bridge never runs an action or sends a call itself. The caller must pass `ApprovalMachine.clientFeatures` on every approval call, including the list and its watch. A queued sealed answer must pass `mayLeave(answer:)` in addition to its deadline check before dispatch.

The C requests spell fields and variants as `snake_case`. Each event has one variant key; even an empty variant has an object. Nullable fields are present as `null`. Byte fields use padded standard base64, including a card's exact UTF-8 bytes. `Call.params` is already serialized JSON text and must be sent unchanged. Keep numbers with the handle that issued them. An invalid request is refused without advancing the machine, and a panic ends the handle. Requests and replies must not be logged.

`bridge/fixtures/approval/replies.json` is produced by `approval::tests::stories::shared_replies_match_fixture` and read by `AlfonsoTests/ApprovalMachineTests`. Review changed replies before refreshing the fixture with `WRITE_APPROVAL_FIXTURES=1 cargo test --locked -p signed-kit shared_replies_match_fixture` on Linux.

| Folder | What |
|---|---|
| `Cargo.toml` | Names the commit of the shared rules. |
| `bridge` | The C interface and the JSON on both sides of it. |
| `SignedCore.xcframework` | The built library with its header, for the iPhone and its simulator. |
| `Sources/SignedKit` | The Swift side with typed values. |

## Links

`LinkWords.misled` is the crate `link-words`: whether the words of a link in a Fonso's text name another site than the one it leads to. `ChatLinks` asks it before it opens a web page. Its list of the endings under which sites are registered is part of the library.

`CauseWords` is the crate `cause-words`: what went wrong in a part of CortexKit, in the person's language, from the causes that the part has sent. It's never used beside a button that allows something. The words of every language are part of the library.

`TickList` is the crate `tick-list`: what a tap does in a list of things to tick, also where a mailbox lies in its account. The list of an ability in Configuration uses it.

## Pausing, resuming and stopping a worker

`WorkerRules` is the crate `phone-worker`: what can be pressed on the card of a Fonso's worker, what a stop would lose, and which answers still count. There's one for each open card. It takes one event at a time and gives back the orders to carry out, what to draw, and the time at which it wants to be asked again. The computer's answers go in as their own bytes. A request that can't be read changes nothing, and a panic ends the rules of that card; in both cases nothing can be pressed.

`bridge/fixtures/worker-control-v1` is a copy, byte for byte, of the recorded answers in that crate, which come from the service itself. Don't edit them: copy newer ones.

## Names

Only ids are signed, and a name comes from the computer. `SignedCard.Place.Fonsos` says who decides whether the person knows a Fonso:

- `known`, for the Permissions sheet: the phone hands over its own names, and the library puts the id behind every other one. An empty list means that the phone knows nobody.
- `judgedByApp`, for cards: the library reads the card a second time with the names on it taken as known, so its sentences have no id where only the phone can tell. What is signed is the same in both readings. The app then shows the id beside the sentence (`nameWithID` in `Alfonso/Elicitations/Grant/PermissionWords.swift`).

The review of an installation has the names of a card, so it's read like one. A plugin that is turned on has to be read with `known`: its names come from a computer that somebody may have taken over.

## How many at once

`ChoiceGrants.mostPicked` is the limit for permissions that the person has put together, by ticks or for "Confirm…". It is the library's own, 64. Every module checks the signature itself with its own copy of `cortexkit-fleet-records`, and one older than 0.2.5 refuses more than 32. So before a version of the crate with a higher limit comes here, every module on every computer has to take it. The Permissions page also asks a computer about at most `PermissionsPrepare.maximumRows` rows at once.

## Taking a new version of the crate

1. Put the same new commit of `cortexkit/alfonso-rules` into every matching dependency in `Cargo.toml` and run `cargo metadata`. Read what changed in the crates between the two commits: they decide what a person can allow and what is signed.
2. Compare the versions in `Cargo.lock` with those of the shared repository, so that both phones build on the same crates. A new field or variant in a public approval type needs its place on both sides of the bridge. Signed facts are shared by the reader and the machine.
3. On Linux: `cargo test --locked -p signed-kit`, then `scripts/build-xcframework.sh build`. The crate's own tests run in its repository.
4. On macOS, with the build's `.build/archives`: `scripts/build-xcframework.sh pack`. `check` says whether the committed library is exactly that build.
