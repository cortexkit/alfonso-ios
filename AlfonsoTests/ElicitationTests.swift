import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

/// Consent-card records spelled as the wire spells them.
///
/// Every key comes from `ElicitationWireKeys`, the names the producer's
/// vectors pin (see `ElicitationVectorTests`), so these hand-built cases can
/// only use spellings the production decoder accepts.
enum ConsentFixture {
    typealias K = ElicitationWireKeys

    static var grant: [String: Any] { [
        K.optionID: "transfer:chrome", K.optionLabel: "Allow", K.optionEffect: K.effectGrant,
    ] }
    static var decline: [String: Any] { [
        K.optionID: "deny", K.optionLabel: "Don't allow", K.optionEffect: K.effectDecline,
    ] }
    static var unknownEffect: [String: Any] { [
        K.optionID: "allow_always", K.optionLabel: "Always allow", K.optionEffect: "grant_forever",
    ] }

    static func record(
        id: String = "eli_1",
        head: String? = "agt_plex",
        options: [[String: Any]] = [grant, decline],
        defaultChoice: String? = "deny",
        state: String? = ElicitationWireKeys.statePending,
        answeredChoice: String? = nil,
        execution: String? = nil,
        blockUntilMs: Int64? = nil
    ) -> [String: Any] {
        var record: [String: Any] = [
            K.elicitationID: id,
            K.createdAtMs: 1_700_000_000_000,
            K.expiresAtMs: 1_700_000_300_000,
            K.kind: "consent",
            K.title: "Copy a login",
            K.prompt: "PLEX wants to copy your github.com login from a browser on this computer",
            K.subject: head.map { [K.subjectHeadAgentID: $0, K.subjectLabel: "PLEX"] }
                ?? [K.subjectLabel: "operator"],
            K.target: [K.targetKind: "site", K.targetLabel: "github.com"],
            K.options: options,
        ]
        if let defaultChoice { record[K.defaultChoice] = defaultChoice }
        if let state { record[K.state] = state }
        if let answeredChoice { record[K.answeredChoiceID] = answeredChoice }
        if let execution { record[K.execution] = execution }
        if let blockUntilMs { record[K.blockUntilMs] = blockUntilMs }
        return record
    }

    /// A successful `consent.answer` reply carrying the settled record.
    static func answered(_ choice: String, execution: String? = nil, again: Bool = false) -> Data {
        data([
            K.replyOK: true, K.replyAlreadyAnswered: again,
            K.replyRecord: record(state: K.stateAnswered, answeredChoice: choice, execution: execution),
        ])
    }

    static func data(_ value: Any) -> Data {
        // Force-tried because every fixture here is a literal JSON object.
        try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
    }

    static func list(_ records: [[String: Any]]) -> Data {
        data([K.listRows: records, "revision": UUID().uuidString])
    }

    /// Recordings name only the card's features. The phone also declares all
    /// the features it used to read the card.
    static func answerFeatures(_ recorded: [String]) -> [String] {
        let read = CingulateClientFeatures.declared
        return read + recorded.filter { !read.contains($0) }
    }

    static func answerParams(_ recorded: [String: Any]) throws -> [String: Any] {
        var params = recorded
        params[K.paramClientFeatures] = answerFeatures(try #require(recorded[K.paramClientFeatures] as? [String]))
        return params
    }
}

/// A management double that answers the three consent operations from bytes a
/// test sets, and can hold an answer on the wire until the test releases it.
actor ScriptedConsentClient: ManagementClient {
    private var listReply = ConsentFixture.list([])
    private var getReply: Data?
    private var answerReply = Data("{}".utf8)
    private(set) var answers: [(id: String, choice: String)] = []
    private var holdsAnswer = false
    private var release: CheckedContinuation<Void, Never>?

    func setList(_ data: Data) { listReply = data }
    func setGet(_ data: Data) { getReply = data }
    func setAnswer(_ data: Data) { answerReply = data }
    func holdNextAnswer() { holdsAnswer = true }
    func answerCount() -> Int { answers.count }
    func lastChoice() -> String? { answers.last?.choice }

    func releaseAnswer() {
        release?.resume()
        release = nil
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentListPending.rawValue:
            return listReply
        case FedOperation.consentGet.rawValue:
            guard let getReply else {
                throw ManagementCallError(message: "No such card", code: "elicitation_not_found")
            }
            return getReply
        case FedOperation.consentAnswer.rawValue:
            answers.append((
                params[ElicitationWireKeys.paramElicitationID] as? String ?? "",
                params[ElicitationWireKeys.paramChoiceID] as? String ?? ""))
            if holdsAnswer {
                holdsAnswer = false
                await withCheckedContinuation { release = $0 }
            }
            return answerReply
        default:
            throw ManagementCallError(message: "\(method): not scripted")
        }
    }
}

@MainActor
struct ElicitationDecodingTests {
    @Test func aRecordWithoutStateIsUnreadable() throws {
        let record = ConsentFixture.record(state: nil)
        #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: record) }
        let page = try ElicitationReplyParser.page(from: [ElicitationWireKeys.listRows: [record]])
        #expect(page.records.isEmpty)
        #expect(page.unreadable.map(\.elicitationID) == ["eli_1"])
    }

    /// The rule: one record this build cannot read costs only that record, and
    /// still names which request and which agent it belongs to.
    @Test func oneUnreadableConsentRecordCostsOnlyItself() async throws {
        // Options without ids can't be answered, so the record is unreadable.
        // An empty list would not do: that is an informational card.
        var broken = ConsentFixture.record(id: "eli_broken")
        broken[ElicitationWireKeys.options] = [[ElicitationWireKeys.optionLabel: "no id"]]
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([
            ConsentFixture.record(id: "eli_first"), broken, ConsentFixture.record(id: "eli_last"),
        ]))

        let page = try #require(try await client.pendingConsents().page)

        #expect(page.records.map(\.elicitationID) == ["eli_first", "eli_last"])
        let unreadable = try #require(page.unreadable.first)
        #expect(page.unreadable.count == 1)
        #expect(unreadable.elicitationID == "eli_broken")
        #expect(unreadable.headAgentID == "agt_plex", "the agent is what places the notice")
        #expect(!unreadable.reason.isEmpty)
    }

    /// A reply without its `records` list is a broken read, not an empty queue:
    /// a list under any other key, a bare array, or a non-list all throw.
    @Test func aListReplyThatIsNotAListThrows() async throws {
        let client = ScriptedConsentClient()
        let row = ConsentFixture.record()
        for reply in [
            ConsentFixture.data([ElicitationWireKeys.listRows: "nope", "revision": "bad"]),
            ConsentFixture.data(["elicitations": [row], "revision": "bad"]),
            ConsentFixture.data([row]),
        ] {
            await client.setList(reply)
            await #expect(throws: (any Error).self) { try await client.pendingConsents() }
        }
    }

    /// Every field of the agreed record reaches the model under its contract name.
    @Test func everyContractFieldIsRead() async throws {
        typealias K = ElicitationWireKeys
        var wire = ConsentFixture.record(blockUntilMs: 1_700_000_040_000)
        wire[K.subject] = [K.subjectAgentID: "agt_worker", K.subjectHeadAgentID: "agt_plex",
                           K.subjectLabel: "a worker of PLEX"]
        wire[K.facts] = [[K.factLabel: "Browser", K.factValue: "Chrome"], [K.factLabel: "broken"]]
        wire[K.preview] = [K.previewLabel: "Comment", K.previewText: "LGTM"]
        wire[K.urgency] = "high"
        wire[K.materialDamage] = true
        wire[K.onExpiry] = "decline"
        wire[K.lateExecution] = "refuse"
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))

        let record = try #require(try await client.elicitation(id: "eli_1"))

        #expect(record.elicitationID == "eli_1")
        #expect(record.createdAtMs == 1_700_000_000_000)
        #expect(record.expiresAtMs == 1_700_000_300_000)
        #expect(record.blockUntilMs == 1_700_000_040_000)
        #expect(record.kind == "consent")
        #expect(record.subject == .init(agentID: "agt_worker", headAgentID: "agt_plex", label: "a worker of PLEX"))
        #expect(record.target == .init(kind: "site", label: "github.com"))
        #expect(record.facts == [.init(label: "Browser", value: "Chrome")], "a malformed fact costs only itself")
        #expect(record.preview == .init(label: "Comment", text: "LGTM"))
        #expect(record.options.map(\.id) == ["transfer:chrome", "deny"])
        #expect(record.defaultChoiceID == "deny")
        #expect(record.urgency == "high")
        #expect(record.materialDamage == true)
        #expect(record.onExpiry == "decline")
        #expect(record.lateExecution == "refuse")
        #expect(record.isPending)
    }

    /// A target covering several origins keeps every one of them, and option
    /// labels that carry their own duration are kept exactly as sent.
    @Test func multiOriginTargetsAndOptionLabelsAreKeptVerbatim() async throws {
        typealias K = ElicitationWireKeys
        var wire = ConsentFixture.record(options: [
            [K.optionID: "allow_conversation", K.optionLabel: "Allow for this conversation",
             K.optionEffect: K.effectGrant],
            [K.optionID: "allow_always", K.optionLabel: "Always allow", K.optionEffect: K.effectGrant],
            ConsentFixture.decline,
        ])
        wire[K.target] = [K.targetKind: "site", K.targetLabel: "github.com, api.github.com"]
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))

        let record = try #require(try await client.elicitation(id: "eli_1"))

        #expect(record.target?.label == "github.com, api.github.com")
        #expect(record.options.map(\.label) == ["Allow for this conversation", "Always allow", "Don't allow"])
    }

    /// `consent.get` refuses with `elicitation_not_found` for a missing card.
    @Test func aNotFoundGetReadsAsGone() async throws {
        let client = ScriptedConsentClient()
        #expect(try await client.elicitation(id: "eli_gone") == nil)
    }

    @Test func fixtureServesConsentRevisionsAndSettledRecords() async throws {
        let client = ElicitationFixtureClient()
        let first = try await client.pendingConsents()
        let card = try #require(first.page?.records.first)
        let unchanged = try await client.pendingConsents(ifRevision: first.revision)
        #expect(unchanged.page == nil)
        #expect(unchanged.revision == first.revision)
        let choice = try #require(card.options.first { $0.effect.isDecline })
        let answer = try await client.answerElicitation(id: card.elicitationID, choiceID: choice.id)
        #expect(answer.record?.answeredChoiceID == choice.id)
        let next = try await client.pendingConsents(ifRevision: first.revision)
        #expect(next.revision != first.revision)
        #expect(next.page?.records.contains { $0.elicitationID == card.elicitationID } == false)
        let settled = try #require(try await client.elicitation(id: card.elicitationID))
        #expect(settled.execution == "executed")
        #expect(try await client.elicitation(id: "missing") == nil)
    }
}

@MainActor
struct ElicitationAnsweringTests {
    /// Two taps on the original control are not the same as a tap on the
    /// original and a tap on the newly drawn confirmation.
    @Test func aSecondTapMustComeFromTheButtonShowingConfirmation() async throws {
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.answered("transfer:chrome"))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())
        let card = ElicitationCardView(store: store, record: record)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(card), in: window)
        func button(_ label: String, in view: UIView) -> AskPageButton? {
            if let button = view as? AskPageButton, button.accessibilityLabel == label { return button }
            return view.subviews.lazy.compactMap { button(label, in: $0) }.first
        }
        let original = try #require(button("Allow", in: card))
        original.sendActions(for: .touchUpInside)
        original.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            if button("Allow, Tap again to allow", in: card) != nil { return true }
            return await client.answerCount() != 0
        })
        await WatchTestSupport.settle()
        try #require(await client.answerCount() == 0)
        let confirmation = try #require(button("Allow, Tap again to allow", in: card))
        #expect(confirmation !== original)
        #expect(confirmation.accessibilityActivate())
        try #require(await WatchTestSupport.eventually { store.localState(id: record.id) == .answeredHere })
        #expect(await client.answerCount() == 1)
        #expect(await client.lastChoice() == "transfer:chrome")
    }

    /// A card an older computer filed under `manifest_binding` is now a kind
    /// this build doesn't implement: it reads and declines, never allows.
    @Test func anOldRepositoryBindingCardIsReadAndDeclinedButNeverAllowed() async throws {
        // The result of consent.get from an older computer: a repository-binding card with its vault statement.
        let wire: [String: Any] = [
            "createdAtMs": 1_794_355_300_123,
            "default": "decline",
            "elicitationId": "el_1",
            "expiresAtMs": 1_794_441_700_123,
            "facts": [Any](),
            "kind": "manifest_binding",
            "lateExecution": "notify_only",
            "manifestBinding": [
                "agent_id": "agent_4444444444444444",
                "app_slug": "plex-alfonso",
                "installation_permissions": [
                    "contents": "read", "issues": "write", "metadata": "read", "pull_requests": "write",
                ],
                "repo": "Octo-Owner/New-Repo",
                "statement_b64url": "eyJhZ2VudF9pZCI6ImFnZW50XzQ0NDQ0NDQ0NDQ0NDQ0NDQiLCJhcHBfc2x1ZyI6InBsZXgtYWxmb25zbyIsImV4cGlyZXNfYXRfbXMiOjE3OTQ0NDE3MDAxMjMsImluc3RhbGxhdGlvbl9wZXJtaXNzaW9ucyI6eyJjb250ZW50cyI6InJlYWQiLCJpc3N1ZXMiOiJ3cml0ZSIsIm1ldGFkYXRhIjoicmVhZCIsInB1bGxfcmVxdWVzdHMiOiJ3cml0ZSJ9LCJtYW5pZmVzdF9zaGEyNTYiOiI5NGNmODk0ZTE3NDYyY2VjMDljNzM3YjA0MmUzZjJjNDJkYmRkOTVmZmRjYWUxMDdiN2IwMGJjN2Q5ZTZjOGYzIiwibWFuaWZlc3RfdmVyc2lvbiI6MjksInByaW9yX3NoYTI1NiI6IjkxMjQ0ODkxYzQ5OGIzZTUxOTk3NjA0ZTllZGYzMGY3NWI2YmYxMGVkZmQyMDIxYzVmZWZlZWY1MTgzODRiYjUiLCJwcmlvcl92ZXJzaW9uIjoyOCwicHJvcG9zYWxfaWQiOiIwMUhGN1lBVDAwMDAwMDAwMDAwMDAwMDAwMDEiLCJyZXBvIjoiT2N0by1Pd25lci9OZXdSZXBvIiwidiI6ImNrLW1hbmlmZXN0LWJpbmRpbmctc3RhdGVtZW50L3YxIn0",
                "statement_sha256": "eaf608fe6ac940d93f289b86ae0517a36838a5d9d84ee119be1495cf0f5b14e6",
            ] as [String: Any],
            "materialDamage": false,
            "onExpiry": "deny",
            "options": [
                ["effect": "grant", "id": "allow", "label": "Allow"],
                ["effect": "decline", "id": "decline", "label": "Decline"],
            ],
            "prompt": "Review the vault's repository binding.",
            "requesterLabel": "reserved:plexus",
            "requesterName": "Service Connections",
            "scope": [String: Any](),
            "state": "pending",
            "subject": ["label": "Service Connections"],
            "target": ["kind": "manifest_binding", "label": "Repository binding"],
            "title": "Repository binding approval",
            "urgency": "normal",
        ]
        let page = try ElicitationReplyParser.page(from: [ElicitationWireKeys.listRows: [wire]])
        #expect(page.unreadable.isEmpty && page.records.count == 1)
        #expect(!CingulateClientFeatures.declared.contains("manifest-binding-approval"))
        #expect(!CingulateClientFeatures.device.contains("manifest-binding-approval"))

        var answered = wire
        answered["state"] = "answered"
        answered["answeredChoiceId"] = "decline"
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": answered] as [String: Any]))
        await client.setList(ConsentFixture.list([wire]))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_794_355_300) })
        await store.refresh()
        let card = try #require(store.pending.first)
        #expect(card.kind == "manifest_binding" && card.isPending)

        let view = ElicitationCardView(store: store, record: card, clock: { Date(timeIntervalSince1970: 1_794_355_300) })
        view.refreshContent()
        func button(_ label: String, in view: UIView) -> AskPageButton? {
            if let button = view as? AskPageButton, button.accessibilityLabel == label { return button }
            return view.subviews.lazy.compactMap { button(label, in: $0) }.first
        }
        let declineButton = try #require(button("Decline", in: view))
        #expect(declineButton.isEnabled)
        #expect(button("Allow", in: view) == nil)

        let allow = try #require(card.option(id: "allow"))
        #expect(!store.offersUnreadableDecline(allow, on: card))
        await store.tap(allow, on: card)
        await store.tap(allow, on: card)
        #expect(await client.answers.isEmpty)

        let decline = try #require(card.option(id: "decline"))
        #expect(store.offersUnreadableDecline(decline, on: card))
        await store.tap(decline, on: card)
        try #require(await WatchTestSupport.eventually { await client.answerCount() == 1 })
        #expect(await client.answers.map(\.choice) == ["decline"])
        #expect(await client.answers.map(\.id) == ["el_1"])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    private func loadedStore(_ client: ScriptedConsentClient, _ record: [String: Any]) async throws
        -> (ElicitationStore, ElicitationRecord) {
        await client.setList(ConsentFixture.list([record]))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        await store.refresh()
        let loaded = try #require(store.pending.first)
        return (store, loaded)
    }

    /// An effect this build does not know is neutral: never drawn, worded or
    /// treated as a grant, and still confirmed before it is sent.
    @Test func anUnknownEffectNeverArmsAsAGrant() async throws {
        let client = ScriptedConsentClient()
        let (store, record) = try await loadedStore(
            client, ConsentFixture.record(options: [ConsentFixture.unknownEffect, ConsentFixture.decline]))
        let option = try #require(record.option(id: "allow_always"))

        #expect(option.effect == .other("grant_forever"))
        #expect(option.effect.isGrant == false)
        #expect(ElicitationCardPresentation.optionStyle(option.effect) == .neutral)

        await store.tap(option, on: record)
        #expect(await client.answerCount() == 0, "an unfamiliar option is confirmed, not sent on one tap")
        #expect(store.isArmed(choiceID: "allow_always", cardKey: record.id))
        #expect(ElicitationCardPresentation.armedHint(option) != "Tap again to allow",
            "an armed unknown option must not be described as granting permission")
    }

    /// Saying no goes out on the first tap.
    @Test func aDeclineIsSentOnOneTap() async throws {
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.answered("deny"))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())

        await store.tap(try #require(record.option(id: "deny")), on: record)

        #expect(await client.answerCount() == 1)
        #expect(await client.lastChoice() == "deny", "the option id is what is sent, never its label")
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(store.pending.isEmpty)
    }

    /// A grant is armed by the first tap and sent by the second.
    @Test func aGrantIsSentOnlyOnTheSecondTap() async throws {
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.answered("transfer:chrome", execution: "executed"))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())
        let grant = try #require(record.option(id: "transfer:chrome"))

        await store.tap(grant, on: record)
        #expect(await client.answerCount() == 0)
        #expect(store.isArmed(choiceID: grant.id, cardKey: record.id))
        #expect(ElicitationCardPresentation.armedHint(grant) == "Tap again to allow")

        await store.tap(grant, on: record)
        #expect(await client.answerCount() == 1)
        let settled = try #require(store.record(id: record.id))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: record.id))
            == "You chose: Allow")
        #expect(ElicitationCardPresentation.executionLine(settled) == "Done")
    }

    /// A different choice already recorded comes back as a conflict carrying
    /// that outcome, and the card shows it rather than an error or this
    /// device's own choice.
    @Test func aConflictReplyShowsTheRecordedOutcome() async throws {
        typealias K = ElicitationWireKeys
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.data([
            K.replyOK: false, K.replyCode: K.codeConflict,
            K.replyRecord: ConsentFixture.record(state: "answered", answeredChoice: "deny"),
        ]))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())
        let grant = try #require(record.option(id: "transfer:chrome"))

        await store.tap(grant, on: record)
        await store.tap(grant, on: record)

        #expect(store.failure == nil, "a conflict is an outcome, not a failure")
        #expect(store.localState(id: record.id) == .alreadySettled)
        let recorded = try #require(store.record(id: record.id))
        #expect(ElicitationCardPresentation.outcomeLine(recorded, local: store.localState(id: record.id))
            == "Already answered: Don't allow")
    }

    /// Sending the same choice again after it settled is success, shown the
    /// same as a fresh answer.
    @Test func theSameChoiceAgainIsSuccess() async throws {
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.answered("deny", again: true))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())

        await store.tap(try #require(record.option(id: "deny")), on: record)

        #expect(store.localState(id: record.id) == .answeredHere)
        let settled = try #require(store.record(id: record.id))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: record.id))
            == "You chose: Don't allow")
    }

    /// An unknown id is its own outcome, not an error.
    @Test func anUnknownIDReadsAsNotFound() throws {
        typealias K = ElicitationWireKeys
        let outcome = try ElicitationReplyParser.answerOutcome(
            from: [K.replyOK: false, K.replyCode: K.codeNotFound] as [String: Any])
        #expect(outcome == .notFound)
    }

    /// The reply always has the pinned envelope: a bare record is not a reply.
    @Test func aBareRecordIsNotAnAnswerReply() {
        let raw: Any = ConsentFixture.record(state: "answered", answeredChoice: "deny")
        #expect(throws: (any Error).self) { try ElicitationReplyParser.answerOutcome(from: raw) }
    }

    /// While this device's answer is on the wire, a list read that no longer
    /// shows the card is this device's own settle, not news from elsewhere.
    @Test func aSettleSeenDuringTheAnswerIsNotNewsFromElsewhere() async throws {
        let client = ScriptedConsentClient()
        await client.setAnswer(ConsentFixture.answered("deny"))
        let (store, record) = try await loadedStore(client, ConsentFixture.record())
        await client.holdNextAnswer()

        let answering = Task { await store.tap(try #require(record.option(id: "deny")), on: record) }
        var waits = 0
        while await client.answerCount() == 0, waits < 500 {
            try await Task.sleep(for: .milliseconds(2))
            waits += 1
        }
        #expect(await client.answerCount() == 1, "the answer never reached the wire")

        // The provider has recorded it and the next list read omits the card.
        store.apply(page: ElicitationListPage(records: [], unreadable: []))
        #expect(store.isSettledElsewhere(record.id) == false)
        let settledCopy = try ElicitationRecord(wire: ConsentFixture.record(state: "answered", answeredChoice: "deny"))
        #expect(ElicitationCardPresentation.outcomeLine(settledCopy, local: store.localState(id: record.id))
            == "Sending your answer…")

        await client.releaseAnswer()
        _ = try await answering.value
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(store.isSettledElsewhere(record.id) == false)
    }

    /// The control for the test above: a card that leaves the list without this
    /// device answering it IS reported as settled elsewhere.
    @Test func aSettleFromElsewhereIsReported() async throws {
        let client = ScriptedConsentClient()
        let (store, record) = try await loadedStore(client, ConsentFixture.record())

        store.apply(page: ElicitationListPage(records: [], unreadable: []))

        #expect(store.isSettledElsewhere(record.id))
        let settled = try ElicitationRecord(wire: ConsentFixture.record(state: "answered", answeredChoice: "deny"))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: record.id))
            == "Answered on another device: Don't allow")
    }
}

struct ElicitationPresentationTests {
    @Test func malformedGroupsAreNotPresentedAsOrdinaryOrDanger() throws {
        for group: Any in ["", true, 1] {
            var grant = ConsentFixture.grant
            grant["group"] = group
            let record = try ElicitationRecord(wire: ConsentFixture.record(options: [grant, ConsentFixture.decline]))
            try #require(record.options.count == 2)
            let groups = ElicitationCardPresentation.optionGroups(record)
            #expect(groups.regular.map(\.id) == ["deny"])
            #expect(groups.danger.isEmpty)
        }
    }

    @Test func genericCardsStillPresentTheirReadableChoices() throws {
        let record = try ElicitationRecord(wire: ConsentFixture.record(options: [
            ConsentFixture.grant, ["effect": "grant"], ConsentFixture.decline,
        ]))
        let groups = ElicitationCardPresentation.optionGroups(record)
        #expect(groups.regular.map(\.id) == ["transfer:chrome", "deny"])
        #expect(groups.danger.isEmpty)
    }

    private func record(_ wire: [String: Any]) throws -> ElicitationRecord {
        try ElicitationRecord(wire: wire)
    }

    /// Some cards are filed with one sentence as title and prompt. A sentence
    /// too long for a two-line headline used to stand there twice.
    @MainActor @Test func aTitleThatRepeatsThePromptIsShownOnce() throws {
        let sentence = "Let Birch read the station's readings of the last ten years, the notes beside them, "
            + "and the photographs that the keepers took of every gauge on the coast"
        func shown(title: String) throws -> [String] {
            var wire = ConsentFixture.record()
            wire["title"] = title
            wire["prompt"] = sentence
            let prompt = ApprovalPrompt(try record(wire), traits: UITraitCollection())
            prompt.frame.size = prompt.sizeThatFits(CGSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
            prompt.layoutIfNeeded()
            return try #require(prompt.subviews.first).subviews.compactMap { ($0 as? UILabel)?.text }
        }
        #expect(try shown(title: sentence + " ") == [sentence])
        #expect(try shown(title: "Read the readings") == ["Read the readings", sentence])
    }

    /// The silence choice is shown by its label, never its decision word.
    @Test func theDefaultIsShownByItsLabel() throws {
        #expect(ElicitationCardPresentation.defaultLine(try record(ConsentFixture.record()))
            == "If you don't answer: Don't allow")
        #expect(ElicitationCardPresentation.defaultLine(
            try record(ConsentFixture.record(defaultChoice: "not_an_option"))) == nil)
    }

    @Test func executionIsWordedForTheReader() throws {
        func line(_ execution: String?) throws -> String? {
            ElicitationCardPresentation.executionLine(try record(ConsentFixture.record(
                state: "answered", answeredChoice: "transfer:chrome", execution: execution)))
        }
        #expect(try line("executed") == "Done")
        #expect(try line("approved_not_executed") == "Approved, but it didn't run.")
        #expect(try line("outcome_unknown") == "Approved; the result is unknown")
        #expect(try line(nil) == nil)
    }

    /// An outcome this build cannot name, such as a newer build on the computer reporting that an
    /// approval was refused later and never ran. Before this was handled the
    /// card said "Waiting for the agent to act on it" indefinitely, which tells
    /// the reader the approved action is still coming when it may never run.
    @Test func anUnrecognizedOutcomeIsNeitherDoneNorWaiting() throws {
        let unrecognized = try record(ConsentFixture.record(
            state: "answered", answeredChoice: "transfer:chrome", execution: "future_outcome"))
        #expect(ElicitationCardPresentation.executionLine(unrecognized)
            == ElicitationCardPresentation.unrecognizedExecutionLine)
        #expect(ElicitationCardPresentation.executionSymbol(unrecognized) != "checkmark.seal")
        // Still re-read, since the record may move on to an outcome this build knows.
        #expect(ElicitationCardPresentation.awaitsExecution(unrecognized))

        let done = try record(ConsentFixture.record(
            state: "answered", answeredChoice: "transfer:chrome", execution: "executed"))
        #expect(ElicitationCardPresentation.executionSymbol(done) == "checkmark.seal")
        #expect(!ElicitationCardPresentation.awaitsExecution(done))

        let unreported = try record(ConsentFixture.record(
            state: "answered", answeredChoice: "transfer:chrome", execution: nil))
        #expect(ElicitationCardPresentation.executionLine(unreported) == nil)
        #expect(ElicitationCardPresentation.awaitsExecution(unreported))
    }

    /// Only an outcome known to be done carries the checkmark.
    @Test func onlyDoneCarriesTheCheckmark() throws {
        for execution in ["approved_not_executed", "outcome_unknown"] {
            let answered = try record(ConsentFixture.record(
                state: "answered", answeredChoice: "transfer:chrome", execution: execution))
            #expect(ElicitationCardPresentation.executionSymbol(answered) != "checkmark.seal",
                    "\(execution) is not a success")
        }
    }

    @Test func settledStatesAreWorded() throws {
        #expect(ElicitationCardPresentation.outcomeLine(
            try record(ConsentFixture.record(state: "expired")), local: .none) == "Expired without an answer")
        #expect(ElicitationCardPresentation.outcomeLine(
            try record(ConsentFixture.record(state: "withdrawn")), local: .none) == "Withdrawn before you answered")
        #expect(ElicitationCardPresentation.outcomeLine(try record(ConsentFixture.record()), local: .none) == nil)
    }

    @Test func countdownsRoundUpAndDisappearWhenPassed() {
        #expect(ElicitationCardPresentation.countdown(remainingMs: 39_001) == "40 s")
        #expect(ElicitationCardPresentation.countdown(remainingMs: 150_000) == "3 min")
        #expect(ElicitationCardPresentation.countdown(remainingMs: 3_900_000) == "1 h 5 min")
        #expect(ElicitationCardPresentation.blockLine(blockUntilMs: 1_040_000, nowMs: 1_000_000)
            == "Answer within 40 s to continue now")
        #expect(ElicitationCardPresentation.blockLine(blockUntilMs: nil, nowMs: 1_000_000) == nil)
        #expect(ElicitationCardPresentation.blockLine(blockUntilMs: 999_000, nowMs: 1_000_000) == nil)
        #expect(ElicitationCardPresentation.expiryLine(expiresAtMs: 999_000, nowMs: 1_000_000) == "Expired")
    }

    /// It's what a yes sends, so the whole text stands above the buttons, never a cut one with "Show all".
    @MainActor @Test func aLongPreviewStandsWholeAboveTheButtons() throws {
        let long = (1...200).map { "Line \($0) of the message." }.joined(separator: "\n")
        var wire = ConsentFixture.record()
        wire["preview"] = ["label": "Message", "text": long]
        let view = ElicitationCardView(store: ElicitationStore(clients: [ScriptedConsentClient()]), record: try ElicitationRecord(wire: wire))
        view.refreshContent()
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        #expect(all(view).contains { ($0 as? UITextView)?.text == long || ($0 as? UILabel)?.text == long })
        #expect(!all(view).contains { $0.accessibilityLabel == "Show all" })
    }
}

/// A sealed consent push is routed to its card, never to an ask.
struct ElicitationPushTests {
    private let harness = AuthenticatedPushHarness()

    private func sealed(_ payload: [String: Any]) throws -> String {
        try harness.seal(harness.plaintext(payload)).base64EncodedString()
    }

    @MainActor
    private final class Box { var content: UNNotificationContent? }

    @Test @MainActor func theConsentKindRoutesToTheCardNotAnAsk() async throws {
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "An agent needs your consent"
        content.userInfo = [PushPayloadKeys.sealedBlob: try sealed([
            PushPayloadKeys.kind: PushPayloadKeys.kindElicitation,
            PushPayloadKeys.elicitationID: "eli_push",
            PushPayloadKeys.eventAtMs: 1_700_000_000_000,
        ])]
        let box = Box()
        harness.service().didReceive(
            UNNotificationRequest(identifier: "eli_push", content: content, trigger: nil)
        ) { box.content = $0 }
        let delivered = try #require(box.content)

        #expect(delivered.userInfo[PushPayloadKeys.askID] == nil, "a consent id must never be claimed as an ask")
        #expect(delivered.userInfo[PushPayloadKeys.elicitationID] as? String == "eli_push")
        #expect(delivered.title == "Alfonso", "the lock-screen text is left as sent")
        #expect(delivered.body == "An agent needs your consent")
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .elicitation("eli_push"))
    }

    @Test func anAskTapIsStillAnAsk() {
        #expect(NotificationTapClaim(userInfo: [PushPayloadKeys.askID: "ask_1"]) == .ask("ask_1"))
        #expect(NotificationTapClaim(userInfo: [:]) == .nothing)
    }

    /// The consent kind is not an ask event: the live-update pipeline, which
    /// refetches asks, must not receive it.
    @Test func theConsentKindIsNotAnAskEvent() throws {
        let plaintext = try JSONSerialization.data(withJSONObject: [
            PushPayloadKeys.kind: PushPayloadKeys.kindElicitation,
            PushPayloadKeys.elicitationID: "eli_push",
            PushPayloadKeys.eventAtMs: 1_700_000_000_000,
        ])
        #expect(LiveEvent.fromSealedPlaintext(plaintext) == nil)
        #expect(PushPayloadReader.askID(inPlaintext: plaintext) == nil)
    }

    private func plaintext(_ fields: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields)
    }

    /// Both record types withdraw with the one retraction kind; the id key is
    /// what says which record is cleared.
    @Test func retractionsRouteOnTheIdKeyThenTheKind() throws {
        typealias P = PushPayloadKeys
        #expect(PushPayloadReader.retraction(inPlaintext: try plaintext([
            P.elicitationID: "eli_gone", P.kind: P.kindRetraction, P.eventAtMs: 1,
        ])) == .elicitation("eli_gone"))
        #expect(PushPayloadReader.retraction(inPlaintext: try plaintext([
            P.askID: "ask_gone", P.kind: P.kindRetraction, P.eventAtMs: 1,
        ])) == .ask("ask_gone"))
        // A delivery is not a withdrawal, and a payload naming both records
        // names neither.
        #expect(PushPayloadReader.retraction(inPlaintext: try plaintext([
            P.elicitationID: "eli_new", P.kind: P.kindElicitation, P.eventAtMs: 1,
        ])) == nil)
        #expect(PushPayloadReader.retraction(inPlaintext: try plaintext([
            P.askID: "x", P.elicitationID: "x", P.kind: P.kindRetraction,
        ])) == nil)
    }

    /// An ask retraction never clears a consent notification, and a consent
    /// retraction never clears an ask's, even when the two ids are equal.
    @Test func aRetractionClearsOnlyItsOwnRecordType() {
        let delivered = [
            DeliveredNotification(id: "n_ask", askID: "same_id", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_card", askID: nil, elicitationID: "same_id", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_other_card", askID: nil, elicitationID: "eli_other", verifiedComputerID: "sender"),
        ]
        #expect(NotificationReconcile.notificationIDs(
            clearedBy: .ask("same_id"), delivered: delivered, computerID: "sender") == ["n_ask"])
        #expect(NotificationReconcile.notificationIDs(
            clearedBy: .elicitation("same_id"), delivered: delivered, computerID: "sender") == ["n_card"])
    }

    /// The durable path: a consent notification whose request is no longer
    /// pending is cleared, judged only against the consent read.
    @Test func reconcileClearsASettledConsentNotificationOnly() {
        let delivered = [
            DeliveredNotification(id: "n_ask", askID: "ask_1"),
            DeliveredNotification(id: "n_card", askID: nil, elicitationID: "eli_1"),
            DeliveredNotification(id: "n_live_card", askID: nil, elicitationID: "eli_2"),
        ]
        #expect(NotificationReconcile.staleNotificationIDs(
            delivered: delivered, pending: .unavailable, pendingElicitations: .known(["eli_2"]))
            == ["n_card"])
        #expect(NotificationReconcile.staleNotificationIDs(
            delivered: delivered, pending: .known(["ask_1"]), pendingElicitations: .unavailable)
            .isEmpty, "a failed consent read is not evidence a card settled")
    }
}

/// A requester that asks the same question again, with other terms, opens a new
/// card and names the older ones it took the place of. The person must never
/// see both.
@MainActor
struct ReplacedCardTests {
    private typealias K = ElicitationWireKeys

    private static func card(_ id: String, replaces: Any? = nil, state: String = K.statePending) -> [String: Any] {
        var card = ConsentFixture.record(id: id, state: state)
        card["replaces"] = replaces
        return card
    }

    @Test func theReplacedCardsAreReadNewestFirst() throws {
        #expect(try ElicitationRecord(wire: Self.card("el_3", replaces: ["el_2", "el_1"])).replaces == ["el_2", "el_1"])
        #expect(try ElicitationRecord(wire: Self.card("el_3")).replaces.isEmpty)
        // A damaged list, or a card that names itself, costs only that entry.
        for (served, read) in [("el_1", []), (NSNull(), []), (["el_2", 7, "", "el_3"] as [Any], ["el_2"])] as [(Any, [String])] {
            #expect(try ElicitationRecord(wire: Self.card("el_3", replaces: served)).replaces == read, "\(served)")
        }
        // What came before isn't on the page, so it can't stop an answer.
        let first = try ElicitationRecord(wire: Self.card("el_3", replaces: ["el_2", "el_1"]))
        #expect(first.hasSameTerms(as: try ElicitationRecord(wire: Self.card("el_3", replaces: ["el_2"]))))
    }

    /// Opening the new card from its notification reads that card alone. The
    /// older one leaves the list then, not only at the next list read.
    @Test func openingTheNewCardClosesTheOlderOneAtOnce() async throws {
        let client = ScriptedConsentClient(), other = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([Self.card("el_1")]))
        await other.setList(ConsentFixture.list([Self.card("el_1")]))
        let store = ElicitationStore(clients: [client, other], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        await store.refresh()
        let older = try #require(store.pending.first { $0.computer == 0 })
        let elsewhere = ElicitationRecord.key("el_1", computer: 1), newer = ElicitationRecord.key("el_2", computer: 0)
        #expect(Set(store.pending.map(\.id)) == [older.id, elsewhere] && store.canAnswer(older))

        await client.setGet(ConsentFixture.data(Self.card("el_2", replaces: ["el_1"])))
        await store.loadRecord(id: newer)
        #expect(Set(store.pending.map(\.id)) == [newer, elsewhere], "another computer's card has the same id")
        #expect(store.isSettledElsewhere(older.id) && !store.canAnswer(older))

        // A copy from before the change arrives late, on its own or in a list.
        await client.setGet(ConsentFixture.data(Self.card("el_1")))
        await store.loadRecord(id: older.id)
        #expect(Set(store.pending.map(\.id)) == [newer, elsewhere])
        await client.setList(ConsentFixture.list([Self.card("el_1"), Self.card("el_2", replaces: ["el_1"])]))
        await store.refresh()
        #expect(Set(store.pending.map(\.id)) == [newer, elsewhere])

        // The older card's open page reads how it ended, as for any other.
        await client.setGet(ConsentFixture.data(Self.card("el_1", state: K.stateWithdrawn)))
        let ended = try #require(await store.loadRecord(id: older.id))
        #expect(ElicitationCardPresentation.outcomeLine(ended, local: store.localState(id: older.id)) == "Withdrawn before you answered")
        #expect(Set(store.pending.map(\.id)) == [newer, elsewhere])
    }

    /// An answer on its way when the card is replaced isn't called an answer
    /// from another device, and its buttons stay off.
    @Test func aReplacedCardKeepsAnAnswerThatIsOnItsWay() async throws {
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([Self.card("el_1")]))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        await store.refresh()
        let older = try #require(store.pending.first)
        await client.setAnswer(ConsentFixture.data([K.replyOK: false, K.replyCode: K.codeConflict,
                                                    K.replyRecord: Self.card("el_1", state: K.stateWithdrawn)]))
        await client.holdNextAnswer()
        let decline = try #require(older.soleOrdinaryOption(effect: .decline))
        let sending = Task { await store.tap(decline, on: older) }
        try #require(await WatchTestSupport.eventually { await client.answerCount() == 1 })

        await client.setGet(ConsentFixture.data(Self.card("el_2", replaces: ["el_1"])))
        await store.loadRecord(id: ElicitationRecord.key("el_2", computer: 0))
        #expect(store.pending.map(\.elicitationID) == ["el_2"])
        #expect(store.localState(id: older.id) == .settling && !store.isSettledElsewhere(older.id) && !store.canAnswer(older))

        await client.releaseAnswer()
        await sending.value
        #expect(store.localState(id: older.id) == .alreadySettled)
        #expect(store.pending.map(\.elicitationID) == ["el_2"])
    }
}
