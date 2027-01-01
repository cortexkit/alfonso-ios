# Architecture

## What the app is

Alfonso for iOS connects people to their Fonsos, long-lived AI partners that run on paired computers. Those computers run macOS, Linux or Windows. The app displays boards, chats and rooms, accepts answers to questions and approval requests, and receives encrypted push notifications. The computers hold the authoritative state. The phone caches what it reads.

The app talks to each paired computer over its own end-to-end encrypted session of SubcFed, the CortexKit device-to-device transport built on the Noise IK handshake, and merges what the computers serve into one view. The session goes directly over the LAN or the internet when it can, and through the CortexKit rendezvous relay when it cannot. The transport itself lives in the Swift SDK in the `subconscious` repository, which the app consumes as a local Swift package and never reimplements.

The app is Swift 6 with a deployment target of iOS 26.0. The app and share extension draw their screens with UIKit. The notification service extension prepares system notifications and has no screen of its own. None of the three targets hosts SwiftUI. `PushAppDelegate` boots the process and builds `AppEnvironment`; `AlfonsoSceneDelegate` installs a `RootViewController` in the scene's window. The root gates on pairing. Once paired, `RootRouter` installs the home shell in a `UINavigationController` and builds the destinations for typed `RootRoute` values. A sheet that needs its own navigation, such as the bell list, has a separate UIKit stack.

## Parts

| Part | Where | Role |
|---|---|---|
| App shell | `Alfonso/Push/PushAppDelegate.swift`, `Alfonso/Navigation/`, `Alfonso/AppEnvironment.swift` | Chooses the transport at launch, gates on pairing, and owns the home navigation stack and root presentations. |
| Shared UI | `Alfonso/Shared/UIKit/` | UIKit paper cards, controls, page chrome, Markdown prose and mention fields shared across screens. |
| Transport seam | `Alfonso/Wire/`, `Alfonso/Fed/` | The `ManagementClient` protocol every surface calls, its live SubcFed conformer and its fixture conformers. See [Transport](transport.md). |
| Asks, approvals and boards | `Alfonso/Asks/`, `Alfonso/Elicitations/`, `Alfonso/Approvals/`, `Alfonso/Boards/`, `Alfonso/Projects/ProjectsViewModel.swift` | The fleet model lists pending asks and consent cards. SignedKit reads and answers approvals through `ApprovalPageView`, except for recovery passkeys. `VaultAnswerStore` keeps signed answers whose delivery is not yet resolved. See [Asks, approvals and boards](asks-and-boards.md). |
| Chat | `Alfonso/ChatList/`, `Alfonso/Chat/`, `Alfonso/ChatLevels/`, `Alfonso/Projects/AlfonChatView.swift` | `AlfonChatViewController` draws one Fonso's chat, one list of entries in which a reply grows in place, and the composer. Every chat uses Occipital, independently of its Broca, Thalamus or Thalamus Pi runner. Prefrontal serves only non-chat surfaces; an absent or unsupported runner leaves the chat unreadable and its outbox waiting. See [Chat](chat.md). |
| Home shell | `Alfonso/Home/`, `Alfonso/Avatar/` | The compact shell pairs a Fonso pager with a dock of creatures; the iPad shell uses a rail and a desk. Both share the fleet coordinator and the menu sections. See [Home shell](home-shell.md). |
| Computers | `Alfonso/Computers/` | Paired computers, their status, and version pages drawn from `SignedKit.AllComputers`. Version and release-note reads run only for visible pages. See [Computer versions and updates](home-shell.md#computer-versions-and-updates). |
| Rooms | `Alfonso/Rooms/` | UIKit room list, room transcript and creation sheet. Room actions are offered only when the daemon's catalog grants them. See [Rooms](rooms.md). |
| Permissions | `Alfonso/Permissions/` | One Settings page draws `SignedKit.PermissionRules` (`phone-permissions` and `permission-words` in [alfonso-rules](https://github.com/cortexkit/alfonso-rules)), shared with Android. The rules read `permissions.list_all` of every paired computer, join the rows of one Fonso, and word every row, note, question and sheet. They also decide what a removal, "Confirm…" or "Allow again…" sends, and what became of it. A row leaves only when its computer's list no longer has it, and an uncertain removal is read again and never resent. `PermissionDriver` lives as long as the pairings and does what the rules say, each thing once: it calls the computers (`PermissionHands`, `RuleManagement`), signs with the key that asks for the person, stores each computer's last list, and hands every end back. It reads no answer itself. A page in front reads every computer each 30 seconds. One that has just started answers before all its parts are there; the page then says so, and the driver reads it again sooner, at the moment that the rules name (`Turn.wakeAt`), but never behind another page. Why a computer refused or couldn't read something stands below the sentence about it (`TroubleNote.of`). A plugin that is turned on on a Fonso's page (`Alfonso/Configuration/PluginSigning.swift`) uses the same sheet and check (`RecordSigning`), but the sheet only reads and signs: Save first asks Service Connections for every plugin what has to be signed (`plugin_access.prepare`), and nothing of the draft goes out before the person has answered. Then the configuration is saved, and only after that the signed permissions go to Approvals (`PluginSending.swift`) and along with `plugin_access.grant`, each time only while the row, the time and the key are still those of the signature. If the Save stops before that, they stay in memory for the next one, and no computer has heard of them. A plugin that can't be prepared isn't turned on, one that the person has read as counting on all computers is never turned on for a single one instead, and here a lost reply is never followed by the same containers. Tests: `AlfonsoTests/Permissions/`. |
| Answer history | `Alfonso/Permissions/History/` | The Permissions page’s second tab draws `SignedKit.HistoryRules`, shared with Android. `HistoryDriver` lives as long as the pairings, hands each read, identity check and delete back to the rules, and never saves the history. The rules merge `consent.history` replies, name a slow computer and insert its eventual answers by time. `AnswerHistoryTimeline` keeps the first visible row in place by its key. A delete can leave only once and only before the check expires; if its reply is lost, the app looks up the tracked outcome and the rules may read the history for proof. An in-flight deletion ends even if the page closes. |
| Fonso directory | `Alfonso/Fleet/` | Joins two halves into one row per Fonso: Entorhinal holds who the Fonso is (name, role, avatar, project), and the executive module holds where it runs now (its residence: harness and session). |
| Live updates | `Alfonso/Live/` | One pipeline where push payloads and poll diffs, both normalised to `LiveEvent`, are applied, plus in-app toasts. |
| Enrollment, pairing and push | `Alfonso/Enrollment/`, `Alfonso/Pairing/`, `Alfonso/Push/`, `AlfonsoNotificationService/` | Account enrollment, device token renewal, the pairing gate, push sealing keys, route registration, the notification extension and deep links. See [Enrollment, pairing and push](push-and-enrollment.md) and the [push payload contract](push-payload-contract.md). |
| Demo | `Alfonso/Demo/`, `demo-world/` | The app's own pages with an invented computer, for somebody who has none. It reaches nothing outside the app and leaves nothing behind. See [The demo](demo.md). |
| Consent and reports | `Alfonso/Consent/`, `Alfonso/Reports/` | Asks before the first computer and before the first call whether words and voice may go to an AI provider, and sends CortexKit the words of a Fonso that the person reports. See [Where your words go](push-and-enrollment.md#where-your-words-go) and [Reporting words](chat.md#reporting-words). |
| Share extension | `AlfonsoShare/` | `ShareViewController` hosts the UIKit share flow; `SharePickerController` draws the destination picker. |

### How the parts are compiled

The app is built from two frameworks, so that a change compiles only what stands above it:

- **`AlfonsoBase`** (`Alfonso/Base/`) is what everything else stands on: the calls to a computer, the stores, the colors, the words that several areas share. It names nothing of the areas. What an area uses from it is marked `package`, which shows it to the other parts of the app and to nobody else. The areas see it without an import. A file belongs here only if it needs no area; one that does won't compile.
- **`AlfonsoCode`** (the rest of `Alfonso/`) holds the areas. Its module is still called `Alfonso`.
- **The app itself** (`AlfonsoApp/`) only starts the code and carries the resources.

Each part has string catalogs of its own, because Xcode writes the Swift names of the sentences into the part that holds them. Code reaches only the catalogs of its own part.

## How data flows

**Reads use watches when offered and poll when needed.** Each surface owns its projections; the shared `PollCadence` slows polling when the reader is idle. Independent reads in one refresh are issued together, because over a relay the round trips cost more than the calls. A view model folds the replies into display state, and a refresh superseded by a newer one applies nothing. See [Watches](transport.md#watches) for which projections follow notices.

**Writes are management calls** whose replies say what happened: an answer recorded, a dismissal, a message queued. The app treats a success-shaped reply as a claim to check where the outcome matters. A dismissal is confirmed against the next pending list, and this phone's copy of a sent message goes only when the chat's list shows the message.

**Pushes accelerate; polls guarantee.** A push names a record and an event and nothing more. The app turns it into a `LiveEvent`, merges it on the producer's per-record stamp, and refetches. Because pushes can be dropped, every surface that matters keeps polling, and delivered notifications are reconciled against each successful read.

**Caches paint first, the network decides.** `BoardSnapshotStore` saves each Fonso's last board and `ChatListCopies` each chat's newest entries, bounded by bytes; the next successful read replaces either. `SentMessageStore` keeps how the newest sent messages of a chat looked.

## Rules that bite

These hold across the code. Breaking one usually fails a named test.

- **Every wire operation is a `FedOperation` case.** No call passes a string literal, and every case is used (`FedOperationVocabularyTests`). Adding an operation starts with adding the case, and with a routing entry if another module serves it (`ModuleRoutingTests`).
- **The app consumes the transport; it never declares one.** No type such as `SubcFedClient`, `FedFrameCodec` or `FedRendezvousClient` may be declared in the app or the extension (`TransportOwnershipTests`).
- **Absent and unknown are their own states.** A count that could not be computed is nil, not zero (`AgentFleetRow.pendingAskCount`). A Fonso that prefrontal has no row for is `unknown`, not stopped (`residenceIsKnown`). A failed pending read is `.unavailable`, never an empty list, so it clears no notification. A consent list never read is "not known yet", not "nothing pending".
- **A failed read keeps the last good value.** Only the read that anchors a screen can fail it (the board on a Fonso's page, the transcript on a room); every other projection keeps what it last showed.
- **One unreadable row costs only itself.** Asks, consent cards and board lane entries decode row by row; a row this build cannot read is shown as unreadable and its siblings still render (`AskListDegradationTests`).
- **"Never sent" must be proved.** A failure before the request is handed to the transport (the connection library that carries it to the computer) throws `UndispatchedCallError`: the request never left the phone. Only an `UndispatchedCallError`, a coded daemon refusal, or a local refusal counts as not sent. Anything else might have run, so such a message goes again only under its same `clientMessageId`, by which its computer recognises it. `CallEnd` says which of these it was (`CallEndTests`), and the shared rules for [sending](chat.md#sending) decide what follows.
- **Decide by type and code, never by message text.** Error sentences are presentation the daemon or transport may reword.
- **A catalog lookup failure is not an absence.** `isOperationAvailable` answers false only for a definite catalog absence, so a transport blip never hides a working feature.
- **A push payload carries only ids.** Anything it names must be looked up by the device before it means anything ([push payload contract](push-payload-contract.md), rule 3.5).
- **No app target imports a refused module.** `scripts/prepush.sh`, including `--fast`, rejects imports of `SwiftUI`, `SwiftUICore`, `Charts`, and any module whose name starts with `_` and ends with `_SwiftUI` in `Alfonso/`, `AlfonsoShare/` and `AlfonsoNotificationService/`. There are no exceptions. `AVKit` and `PhotosUI` are allowed for their UIKit controllers.
- **Navigation uses typed routes.** Controllers get navigation callbacks for their owning stack. When a screen uses `ScreenNavigator` to close, it pops on that stack or dismisses its presentation rather than reaching back to the root. Notification taps go through the root router's cover-aware handoff (see [Deep links](push-and-enrollment.md#deep-links)).
- **A form asks before it loses what somebody typed.** A form in a sheet closes through `UnsavedForm`, which asks "Discard your changes?" for its Close button, a swipe down and the Escape key alike (`UnsavedFormTests`). A new form with fields does the same.
- **Chat rows know their height before insertion.** Anything drawn in a transcript row answers its height with nothing on screen, and the drawn row uses the same measurement ([Chat](chat.md#layout-heights-before-insertion)).
- **Name the paired computer when its name is known; otherwise say "the computer".** A person can pair several computers, including cloud computers, and a Fonso can move between them. A computer may run macOS, Linux or Windows, so no string literal in the app or the extension, and no permission prompt, says Mac or macOS (`UserFacingCopyTests`). Comments follow the same rule: no line of Swift source in the app or the extension says Mac, Macs or Mac's (`NoMacWordingTests`). A fact that really is about macOS, such as Xcode or the iOS simulator, says "macOS".

## Further reading

- [Transport](transport.md)
- [Asks, approvals and boards](asks-and-boards.md)
- [Chat](chat.md)
- [Home shell](home-shell.md)
- [The demo](demo.md)
- [Enrollment, pairing and push](push-and-enrollment.md)
- [Push payload contract](push-payload-contract.md)
- [Testing](testing.md) and [Releasing to TestFlight](releasing.md)
- [Contributing](../CONTRIBUTING.md) and [Security](../SECURITY.md)
