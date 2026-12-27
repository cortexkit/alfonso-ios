# SignedKit

Reads approval cards that are answered with a signature: permissions, settings, automations, saved secrets and access to the vault. It also reads the permissions behind the options and the ticks of an ordinary card (`ChoiceGrants`). It says what a card asks for, makes the bytes to sign, and makes the answer from the signature. For the Permissions page it reads what a computer has prepared for "Confirm…" and "Allow again…" and makes the containers to publish (`PreparedRecords`). For the review of an installation it says which ticks need a signature and reads the permissions behind them (`ReviewPromises`, `ReviewGrants`), and for a plugin that is turned on for a Fonso what the computer has prepared (`PluginAccess`). The app hands over the computer's replies for both as they came, never a value that was read and written out again. It never signs, and has no state, clock or connection.

The reader is the Rust crate `phone-signed` from [cortexkit/alfonso-rules](https://github.com/cortexkit/alfonso-rules), the rules that the Alfonso apps share, so both phones say and sign the same thing. It's the app's only reader of permission cards. `AlfonsoTests/SignedKitParityTests` compares its reading of every recorded one with the table in `AlfonsoTests/Fixtures/signed-permission-readings-v1`, and sends the other kinds of cards also through the app's own Swift readers.

## The approval machine

`ApprovalMachine` wraps the stateful `phone-approval` crate. The app does not use it yet. One actor owns the handle and gives it every event in order. The machine returns the next actions, any changed page, and the steady time at which it needs a tick. The bridge never runs an action or sends a call itself. The caller must pass `ApprovalMachine.clientFeatures` on every approval call, including the list and its watch. A queued sealed answer must pass `sealedMayLeave(answer:)` in addition to its deadline check before dispatch.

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

## Names

Only ids are signed, and a name comes from the computer. `SignedCard.Place.Fonsos` says who decides whether the person knows a Fonso:

- `known`, for the Permissions sheet: the phone hands over its own names, and the library puts the id behind every other one. An empty list means that the phone knows nobody.
- `judgedByApp`, for cards: the library reads the card a second time with the names on it taken as known, so its sentences have no id where only the phone can tell. What is signed is the same in both readings. The app then shows the id beside the sentence (`nameWithID` in `Alfonso/Elicitations/Grant/PermissionWords.swift`).

The review of an installation has the names of a card, so it's read like one. A plugin that is turned on has to be read with `known`: its names come from a computer that somebody may have taken over.

## How many at once

`ChoiceGrants.mostPicked` is the limit for permissions that the person has put together, by ticks or for "Confirm…". The library takes 64, but it stays at 32 as long as a computer can run a module that refuses longer lists (`cortexkit-fleet-records` older than 0.2.5). The Permissions page also asks a computer about at most `PermissionsPrepare.maximumRows` rows at once.

## Taking a new version of the crate

1. Put the same new commit of `cortexkit/alfonso-rules` into every matching dependency in `Cargo.toml` and run `cargo metadata`. Read what changed in the crates between the two commits: they decide what a person can allow and what is signed.
2. Compare the versions in `Cargo.lock` with those of the shared repository, so that both phones build on the same crates. A new field or variant in a public approval type needs its place on both sides of the bridge. Signed facts are shared by the reader and the machine.
3. On Linux: `cargo test --locked -p signed-kit`, then `scripts/build-xcframework.sh build`. The crate's own tests run in its repository.
4. On macOS, with the build's `.build/archives`: `scripts/build-xcframework.sh pack`. `check` says whether the committed library is exactly that build.
