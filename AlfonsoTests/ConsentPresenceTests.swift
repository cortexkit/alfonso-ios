import CryptoKit
import Foundation
import LocalAuthentication
import SubcFed
import Testing
import UIKit
@testable import Alfonso

private enum CardPicksSamples {
    static func result(_ keys: String..., version: Int = 2) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/consent-card-picks-v\(version)/cases.json")
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        var value = root
        for key in keys + ["reply", "body", "result"] {
            value = try #require((value as? [String: Any])?[key])
        }
        return try #require(value as? [String: Any])
    }

    static func pendingWire() throws -> [String: Any] {
        try #require((result("phone_pending")["records"] as? [[String: Any]])?.first)
    }

    static func abilityWire() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ability-access-v1/ability-turn-on.json")
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let request = try #require(envelope["params"] as? [String: Any])
        // Start with the record Cingulate sends to the phone, then copy in
        // the values Cerebellum sends when it requests the calendar approval.
        var wire = try pendingWire()
        for key in ["default", "kind", "options", "prompt", "scope", "target", "title", "urgency"] {
            wire[key] = try #require(request[key])
        }
        wire["requirePresence"] = try #require(request["require_presence"])
        wire["picksDigest"] = try #require(request["picks_digest"])
        let picks = try #require(request["card_picks"] as? [String: Any])
        let sections = try #require(picks["sections"] as? [[String: Any]])
        wire["cardPicks"] = ["sections": sections.map { section in
            var served = section
            served["itemNoun"] = served.removeValue(forKey: "item_noun")
            return served
        }]
        wire["requesterName"] = ModuleNames.name(for: "cerebellum")
        wire["subject"] = ["agentId": "agent-alf", "headAgentId": "agent-alf", "label": "ALF"]
        return wire
    }

    // Keep the example's approval and decline, but make an ordinary card
    // whose only extra requirement is the person's check.
    static func presenceOnlyWire() throws -> [String: Any] {
        var wire = try pendingWire()
        wire.removeValue(forKey: "cardPicks")
        wire.removeValue(forKey: "picksDigest")
        wire["title"] = "Create a workspace"
        wire["prompt"] = "Create the Garden Planner workspace?"
        wire["target"] = ["kind": "workspace", "label": "Garden Planner"]
        return wire
    }

    static func folderRegistrationWire() throws -> [String: Any] {
        var wire = try presenceOnlyWire()
        wire["title"] = "Register a project folder"
        wire["prompt"] = "Register the Garden Planner project folder?"
        wire["target"] = ["kind": "folder", "label": "Garden Planner"]
        wire["options"] = [
            ["id": "approve_once", "effect": "grant", "label": "Approve once"],
            ["id": "approve_always_workspace", "effect": "grant", "label": "Approve always for this workspace"],
            ["id": "deny", "effect": "decline", "label": "Deny"],
        ]
        wire["default"] = "deny"
        return wire
    }
}

private actor ConsentPresenceClient: ManagementClient {
    private let answerReply: Data
    private let readBack: Data?
    private(set) var answers: [[String: any Sendable]] = []
    private(set) var reads = 0
    private(set) var lookups = 0

    init(reply: Data = Data("{\"result\":{}}".utf8), readBack: Data? = nil) {
        answerReply = reply
        self.readBack = readBack
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "consent.get", let readBack {
            reads += 1
            return readBack
        }
        throw ManagementCallError(message: "Unexpected untracked \(method)")
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        try #require(method == "consent.answer")
        try #require(dispatchAllowed?() != false)
        answers.append(params)
        if readBack != nil {
            throw ManagementTrackedCallError(effect: "effect-consent-picks", underlying: ManagementCallError(message: "Reply lost"))
        }
        let body = try FedManagementClient.decodeReply(body: answerReply, method: method)
        return ManagementTrackedReply(body: body, effect: nil)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try #require(effect == "effect-consent-picks" && method == "consent.answer")
        lookups += 1
        throw FedFailure.indeterminateMutation
    }
}

/// Loses every answer's reply without an effect id, so only reading the card
/// can settle it, and serves each card read in turn from a script.
private actor NoEffectAnswerClient: ManagementClient {
    enum Read: Sendable { case card(Data), timedOut }
    private var reads: [Read]
    private(set) var answers: [[String: any Sendable]] = []
    private(set) var readCount = 0

    init(reads: [Read]) { self.reads = reads }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "consent.get", !reads.isEmpty else { throw ManagementCallError(message: "Unexpected untracked \(method)") }
        readCount += 1
        switch reads.removeFirst() {
        case let .card(data): return data
        case .timedOut: throw URLError(.timedOut)
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        try #require(method == "consent.answer")
        try #require(dispatchAllowed?() != false)
        answers.append(params)
        throw ManagementTrackedCallError(effect: nil, underlying: URLError(.networkConnectionLost))
    }
}

actor ConsentAuthenticatorStub: OperatorAuthenticating {
    private(set) var attempts = 0
    private let approve: Bool
    private let beforeResult: @Sendable () async -> Void

    init(approve: Bool, beforeResult: @escaping @Sendable () async -> Void = {}) {
        self.approve = approve
        self.beforeResult = beforeResult
    }

    func authenticate(action: OperatorAction) async throws {
        attempts += 1
        await beforeResult()
        if !approve { throw CancellationError() }
    }
}

private final class ConsentBiometryContext: LAContext {
    private let kind: LABiometryType

    init(_ kind: LABiometryType) {
        self.kind = kind
        super.init()
    }

    override var biometryType: LABiometryType { kind }
    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool { kind != .none }
}

@MainActor @Suite(.serialized)
struct ConsentPresenceTests {
    @Test func onlyTheOriginatingComputerReceivesTheVerifiedPhoneChoice() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/answer-any-device-v1")
        func sample(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }

        // Each route has a separate store. They deliberately all start at el_1.
        var cards: [ElicitationRecord] = []
        for (index, route) in ["desktop", "paired", "phone"].enumerated() {
            let body = try FedManagementClient.decodeReply(body: sample(route + "-get-reply"), method: "consent.get")
            var card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
            card.computer = index
            #expect(card.isPending && card.requirePresence && card.atConsole == nil)
            #expect(card.elicitationID == "el_1")
            let reply = try FedManagementClient.decodeReply(body: sample(route + "-answer-reply"), method: "consent.answer")
            guard case .settled(let settled) = try ElicitationReplyParser.answerOutcome(data: reply) else {
                Issue.record("Missing settlement on \(route)")
                return
            }
            #expect(settled.elicitationID == card.elicitationID && settled.state == "answered")
            #expect(settled.answeredOption?.id == "allow_once" && settled.answeredAtMs == 10_000)
            cards.append(card)
        }
        let desktop = ConsentPresenceClient()
        let paired = ConsentPresenceClient()
        let phone = ConsentPresenceClient(reply: try sample("phone-answer-reply"))
        let owner = ConsentAuthenticatorStub(approve: true) { #expect(await phone.answers.isEmpty) }
        let store = ElicitationStore(clients: [desktop, paired, phone], now: { Date(timeIntervalSince1970: 10) },
                                      consentAuthenticator: owner)
        store.apply(page: .init(records: cards, unreadable: []))
        let selected = try #require(cards.last)
        #expect(store.pending.count == 3 && store.canAnswer(selected))
        await store.tap(try #require(selected.soleOrdinaryOption(effect: .grant)), on: selected)
        #expect(await owner.attempts == 1)
        #expect(await desktop.answers.isEmpty)
        #expect(await paired.answers.isEmpty)
        let answers = await phone.answers
        try #require(answers.count == 1)
        var params = answers[0]
        // Generic samples omit the app's standard list of supported card kinds.
        let features = params.removeValue(forKey: "clientFeatures") as? [String]
        #expect(features == CingulateClientFeatures.declared)
        let request = try #require(JSONSerialization.jsonObject(with: sample("phone-answer-request")) as? [String: Any])
        let expected = try #require(request["params"] as? NSDictionary)
        #expect(NSDictionary(dictionary: params) == expected)
        #expect(store.localState(id: selected.id) == .answeredHere)
        #expect(Set(store.pending.map(\.id)) == Set(cards.dropLast().map(\.id)))
    }

    @Test(arguments: [1, 2])
    func productionDecoderReadsTaggedCardPicksAndPresence(_ version: Int) throws {
        let pending = try CardPicksSamples.result("phone_pending", version: version)
        let page = try ElicitationReplyParser.page(from: pending)
        let card = try #require(page.records.first)
        #expect(page.unreadable.isEmpty)
        #expect(card.requirePresence)
        #expect(card.picksDigest == "garden-planner example v1")
        #expect(ElicitationCardPresentation.moduleLine(card) == "From Fonsos and Projects")
        #expect(card.prompt == "Let Garden Planner use these calendars and chats?")
        let sections = try #require(card.supportedPicks?.sections)
        #expect(sections.map(\.key) == ["calendars", "chats"])
        #expect(sections.map(\.kind) == ["calendar", "chat"])
        #expect(sections.map(\.itemNoun) == [version == 2 ? "calendar" : nil, nil])
        #expect(sections.map(\.label) == ["Calendars for River Example", "Chats for Sky Example"])
        #expect(sections.map(\.min) == [1, 0])
        #expect(sections.map(\.max) == [2, 1])
        #expect(sections.first?.providerModule == "calendar-kit")
        #expect(sections.first?.reads == "events.read")
        #expect(sections.first?.options.map(\.id) == ["orchard", "volunteers"])
        #expect(sections.first?.options.first?.label == "Orchard shifts")
        #expect(sections.map(\.limitLine) == ["Choose 1 or 2", "Choose up to 1"])
        let stale = try CardPicksSamples.result("answer_refusals", "stale-digest", version: version)
        let refreshed = try ElicitationRecord(wire: #require(stale["elicitation"]))
        #expect(refreshed.picksDigest == "garden-planner example v2")
        #expect(ElicitationCardPresentation.moduleLine(refreshed) == "From Fonsos and Projects")
        for (sample, label) in [("phone_approved", "Approve"), ("decline", "Decline")] {
            let reply = try CardPicksSamples.result(sample, version: version)
            let settled = try ElicitationRecord(wire: #require(reply["elicitation"]))
            #expect(ElicitationCardPresentation.outcomeLine(settled, local: .none) == "Answered on another device: \(label)")
        }
        let legacy = try ElicitationRecord(wire: ConsentFixture.record())
        #expect(!legacy.requirePresence)
        #expect(legacy.cardPicks == nil)
        #expect(legacy.picksDigest == nil)
    }

    @Test func backupAndRestoreShowsItsAskerQuestionAndBothAnswers() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/consent-requester-engram-v1")
        func sample(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }
        func result(_ name: String, method: String) throws -> Data {
            try FedManagementClient.decodeReply(body: sample(name), method: method)
        }
        let get = try result("phone-approval-phone-get-reply", method: "consent.get")
        let card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: get))
        let list = try result("phone-approval-phone-list-reply", method: "consent.list_pending")
        let page = try ElicitationReplyParser.page(from: #require(JSONSerialization.jsonObject(with: list) as? [String: Any]))
        #expect(page.unreadable.isEmpty && page.records == [card])
        let watch = try #require(JSONSerialization.jsonObject(with: sample("phone-approval-phone-watch")) as? [String: Any])
        #expect(try ElicitationRecord(wire: #require(watch["card"])) == card)
        #expect(card.requesterName == "Backup and Restore")
        #expect(card.subject.headAgentID == nil)
        #expect(AskAsker.resolve(card, in: AgentCreatureDirectory()).title == "Backup and Restore asks")
        #expect(card.prompt == "Let Laptop use your backups?")
        #expect(card.requirePresence)
        let options = ElicitationCardPresentation.optionGroups(card)
        #expect(options.regular.map(card.shownLabel) == ["Let it use my backups", "Don't allow"])
        #expect(options.danger.isEmpty)
        #expect(ElicitationCardPresentation.defaultLine(card) == "Laptop can't use your backups. You can ask again.")
        for (name, label) in [("phone-approval", "Let it use my backups"), ("decline", "Don't allow"),
                              ("withdraw-answered", "Let it use my backups")] {
            let data = try result("\(name)-phone-answer-reply", method: "consent.answer")
            let settled = try #require(ElicitationReplyParser.answerOutcome(data: data).record)
            #expect(ElicitationCardPresentation.outcomeLine(settled, local: .none) == "Answered on another device: \(label)")
        }
    }

    @Test func deviceOwnerCheckIsAVisibleTrailingBadgeNotPartOfTheChoice() async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.folderRegistrationWire())
        let client = ConsentPresenceClient()
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try await DeviceOwnerCheck.$testCache.withValue(cache) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = .light
            let page = ElicitationScreen(elicitationID: card.id, store: store, sceneState: .foregroundInactive)
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page, in: window)
            try saveRender("rule-5-owner-check", in: window)
            func labels(_ view: UIView) -> [UILabel] {
                ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap(labels)
            }
            for title in ["Approve once", "Approve always for this workspace"] {
                let choice = try #require(button("\(title), then verify it’s you", in: page.view))
                let words = try #require(labels(choice).first { $0.text == title })
                let badge = labels(choice).first { $0.text == "Verify it’s you" }
                #expect(badge.map { $0.convert($0.bounds, to: choice).minX >= words.convert(words.bounds, to: choice).maxX } == true)
            }
            let decline = try #require(button("Deny", in: page.view))
            #expect(!UIKitComparison.visibleTexts(in: decline).contains("Verify it’s you"))
        }
    }

    @Test func primaryOwnerCheckCapsuleLeadsWithTheGlyphInsteadOfABadge() throws {
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        func descendants(_ view: UIView) -> [UIView] {
            [view] + view.subviews.flatMap(descendants)
        }
        func capsule(_ kind: ApprovalUI.CapsuleKind, enabled: Bool = true) -> AskPageButton {
            let button = ApprovalUI.capsule("Allow", ownerCheck: .faceID, traits: traits, kind: kind, enabled: enabled) {}
            button.frame.size = button.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
            button.layoutIfNeeded()
            return button
        }

        for enabled in [true, false] {
            let primary = capsule(.primary, enabled: enabled)
            let views = descendants(primary)
            let labels = views.compactMap { ($0 as? UILabel)?.text }
            #expect(primary.accessibilityLabel == "Verify it’s you to approve")
            #expect(labels == ["Verify it’s you to approve"])
            #expect(views.filter { $0 is AskPageCard }.count == 1)
            let words = try #require(views.compactMap { $0 as? UILabel }.first)
            let glyph = try #require(views.compactMap { $0 as? UIImageView }.first)
            let expected = UIImage(systemName: "faceid", withConfiguration: UIImage.SymbolConfiguration(font: words.font))
            #expect(glyph.image == expected)
            #expect(glyph.convert(glyph.bounds, to: primary).maxX < words.convert(words.bounds, to: primary).minX)
        }

        let secondary = capsule(.secondary)
        let views = descendants(secondary)
        let labels = views.compactMap { $0 as? UILabel }
        let words = try #require(labels.first { $0.text == "Allow" })
        let badgeText = try #require(labels.first { $0.text == "Verify it’s you" })
        #expect(views.filter { $0 is AskPageCard }.count == 2)
        #expect(badgeText.convert(badgeText.bounds, to: secondary).minX > words.convert(words.bounds, to: secondary).maxX)
    }

    @Test func approvingSendsTheMarkOnlyAfterThisPressSucceeds() async throws {
        let wire = try CardPicksSamples.presenceOnlyWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(reply: answered(wire, choice: "approve"))
        let check = ConsentAuthenticatorStub(approve: true) {
            #expect(await client.answers.isEmpty)
        }
        let store = installed(card, client: client, check: check)
        await store.tap(try #require(card.option(id: "approve")), on: card)
        #expect(await check.attempts == 1)
        let calls = await client.answers
        #expect(calls.count == 1)
        let params = try #require(calls.first)
        #expect(params["choiceId"] as? String == "approve")
        #expect(params["userPresence"] as? String == "verified")
        #expect(params["selections"] == nil)
        #expect(params["picksDigest"] == nil)
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    @Test(arguments: [false, true])
    func renewingACallersWaitDoesNotChangeTheOwnerCheck(changeExpiry: Bool) async throws {
        var wire = try CardPicksSamples.presenceOnlyWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(reply: answered(wire, choice: "approve"))
        let gate = SecretTestGate()
        let check = ConsentAuthenticatorStub(approve: true) { await gate.wait() }
        let store = installed(card, client: client, check: check)
        wire["blockUntilMs"] = 4_102_443_300_000 as Int64
        if changeExpiry { wire["expiresAtMs"] = 4_102_443_400_000 as Int64 }
        let updated = try ElicitationRecord(wire: wire)
        let option = try #require(card.option(id: "approve"))
        let task = Task { await store.tap(option, on: card) }
        #expect(await WatchTestSupport.eventually { await check.attempts == 1 })
        store.apply(page: .init(records: [updated], unreadable: []))
        await gate.release()
        await task.value
        #expect(await check.attempts == 1)
        let answers = await client.answers
        #expect(answers.count == (changeExpiry ? 0 : 1))
        if !changeExpiry { #expect(answers.first?["userPresence"] as? String == "verified") }
    }

    @Test func cancellingTheCheckDoesNotSendOrChangeTheCard() async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.presenceOnlyWire())
        let client = ConsentPresenceClient()
        let check = ConsentAuthenticatorStub(approve: false)
        let store = installed(card, client: client, check: check)
        await store.tap(try #require(card.option(id: "approve")), on: card)
        #expect(await check.attempts == 1)
        #expect(await client.answers.isEmpty)
        #expect(store.pending == [card])
        #expect(store.failure == nil)
        #expect(store.canAnswer(card))
    }

    @Test(arguments: ["decline", "approve"])
    func declineAndLegacyApprovalDoNotCheckOrSendTheMark(_ choice: String) async throws {
        var wire = try CardPicksSamples.presenceOnlyWire()
        if choice == "approve" { wire.removeValue(forKey: "requirePresence") }
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(reply: answered(wire, choice: choice))
        let check = ConsentAuthenticatorStub(approve: false)
        let store = installed(card, client: client, check: check)
        let option = try #require(card.option(id: choice))
        await store.tap(option, on: card)
        if choice == "approve" {
            #expect(await client.answers.isEmpty)
            await store.tap(option, on: card)
        }
        #expect(await check.attempts == 0)
        let calls = await client.answers
        #expect(calls.count == 1)
        let params = try #require(calls.first)
        #expect(params["choiceId"] as? String == choice)
        #expect(params["userPresence"] == nil)
    }

    @Test(arguments: ["stale-digest", "duplicate-id", "missing-phone-mark"])
    func codedRefusalsKeepTheReturnedCardPending(_ name: String) async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.presenceOnlyWire())
        let reply = try CardPicksSamples.result("answer_refusals", name)
        let client = ConsentPresenceClient(reply: ConsentFixture.data(["result": reply]))
        let check = ConsentAuthenticatorStub(approve: true)
        let store = installed(card, client: client, check: check)
        await store.tap(try #require(card.option(id: "approve")), on: card)
        #expect(await client.answers.count == 1)
        let current = try #require(store.pending.first)
        #expect(current.id == card.id)
        #expect(current.isPending)
        #expect(current.picksDigest == "garden-planner example v2")
        #expect(current.title == "Install Garden Planner")
        #expect(store.localState(id: card.id) == .none)
        if name == "missing-phone-mark" {
            #expect(store.failure?.text == "Nothing was approved. Verifying it’s you didn’t complete.")
        } else {
            #expect(store.failure == nil)
        }
    }

    @Test func incompletePicksHoldApprovalButDeclineSendsNoPicksOrMark() async throws {
        let wire = try CardPicksSamples.pendingWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(reply: answered(wire, choice: "decline"))
        let check = ConsentAuthenticatorStub(approve: true)
        let store = installed(card, client: client, check: check)
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try DeviceOwnerCheck.$testCache.withValue(cache) {
            let view = ElicitationCardView(store: store, record: card)
            view.refreshContent()
            let approve = try #require(button("Approve, then verify it’s you", in: view))
            #expect(!approve.isEnabled)
            #expect(!approve.accessibilityActivate())
            #expect(button("Decline", in: view)?.isEnabled == true)
            let texts = UIKitComparison.visibleTexts(in: view)
            #expect(texts.contains("Choose at least one calendar first."))
            #expect(!texts.contains("This version of Alfonso can’t show all the choices."))
            #expect(!texts.contains("This card asks for choices. Answer it on the computer."))
        }
        let approve = try #require(card.option(id: "approve"))
        await store.tap(approve, on: card)
        await store.tap(approve, on: card)
        #expect(await client.answers.isEmpty)
        await store.tap(try #require(card.option(id: "decline")), on: card)
        #expect(await check.attempts == 0)
        let calls = await client.answers
        #expect(calls.count == 1)
        let params = try #require(calls.first)
        #expect(params["choiceId"] as? String == "decline")
        #expect(params["userPresence"] == nil)
        #expect(params["selections"] == nil)
        #expect(params["picksDigest"] == nil)
    }

    @Test func filedCalendarUsesTheProductionPhoneDecoderAndStartsWithAnEmptyRoundMark() throws {
        var wire = try CardPicksSamples.abilityWire()
        let page = try ElicitationReplyParser.page(from: ["records": [wire]])
        let card = try #require(page.records.first)
        #expect(page.unreadable.isEmpty && card.requirePresence)
        #expect(card.title == "Allow Calendar?")
        #expect(card.picksDigest == "sha256:6063b4b8472e9b7363793c8895aa0ff08122facaf712523acddb2b74e30a182b")
        let section = try #require(card.supportedPicks?.sections.first)
        #expect(section.kind == "ability.store.calendar" && section.itemNoun == "calendar")
        #expect(section.options.map(\.id) == ["s898b9c42b6ecab7008ef9553"])
        let store = installed(card, client: ConsentPresenceClient(), check: ConsentAuthenticatorStub(approve: false))
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try DeviceOwnerCheck.$testCache.withValue(cache) {
            let view = ElicitationCardView(store: store, record: card)
            view.refreshContent()
            let work = try #require(button("Work", in: view))
            #expect(!work.accessibilityTraits.contains(.selected))
            #expect(hasMark("circle", in: work))
            #expect(button("Verify it’s you to approve", in: view)?.isEnabled == true)
            #expect(UIKitComparison.visibleTexts(in: view).contains("Choose up to 1"))

            #expect(work.accessibilityActivate())
            let chosen = try #require(button("Work", in: view))
            #expect(chosen.accessibilityTraits.contains(.selected))
            #expect(hasMark("largecircle.fill.circle", in: chosen))
            #expect(chosen.accessibilityActivate())
            #expect(button("Work", in: view)?.accessibilityTraits.contains(.selected) == false)
        }

        var items = try #require((wire["cardPicks"] as? [String: Any])?["sections"] as? [[String: Any]])
        items[0]["kind"] = "future.opaque-kind"
        items[0]["itemNoun"] = ["future": "shape"]
        items[0]["options"] = [["id": "opaque-value", "label": "<b>Work</b>"]]
        wire["cardPicks"] = ["sections": items]
        let future = try ElicitationRecord(wire: wire)
        let futureSection = try #require(future.supportedPicks?.sections.first)
        #expect(futureSection.kind == "future.opaque-kind" && futureSection.itemNoun == nil)
        let futureStore = installed(future, client: ConsentPresenceClient(), check: ConsentAuthenticatorStub(approve: false))
        let view = ElicitationCardView(store: futureStore, record: future)
        view.refreshContent()
        #expect(UIKitComparison.visibleTexts(in: view).contains("<b>Work</b>"))
        #expect(button("<b>Work</b>", in: view)?.isEnabled == true)
    }

    /// The Fonsos an update would otherwise shut out come ticked. The person's own ticks then stay through a
    /// newer read of the card, and a list with a wrong tick can't be approved.
    @Test func preselectedOptionsStartTickedAndStayThePersonsToChange() throws {
        var wire = try CardPicksSamples.abilityWire()
        let plain = try ElicitationRecord(wire: wire)
        #expect(plain.supportedPicks?.sections.first?.preselected == [])
        var items = try #require((wire["cardPicks"] as? [String: Any])?["sections"] as? [[String: Any]])
        let key = try #require(items[0]["key"] as? String)
        items[0]["options"] = [["id": "one", "label": "Ada"], ["id": "two", "label": "Cedar"], ["id": "three", "label": "Juniper"]]
        items[0]["min"] = 0
        items[0]["max"] = 2
        func card(_ preselected: Any) throws -> ElicitationRecord {
            items[0]["preselected"] = preselected
            wire["cardPicks"] = ["sections": items]
            return try ElicitationRecord(wire: wire)
        }
        let record = try card(["one", "three"])
        let view = ElicitationCardView(store: installed(record, client: ConsentPresenceClient(),
                                                        check: ConsentAuthenticatorStub(approve: false)), record: record)
        view.refreshContent()
        #expect(["Ada", "Cedar", "Juniper"].map { button($0, in: view)?.accessibilityTraits.contains(.selected) } == [true, false, true])
        let section = try #require(record.supportedPicks?.sections.first)
        var picks = ElicitationPicksSelection(opening: record)
        #expect(picks.answer(for: record)?.selections == [key: ["one", "three"]])
        picks.toggle("one", in: section)
        picks.retainOptions(from: record, previous: record)
        #expect(picks.answer(for: record)?.selections == [key: ["three"]], "a newer read ticks nothing again")
        var late = ElicitationPicksSelection()
        var unlisted = record
        unlisted.cardPicks = nil
        late.retainOptions(from: record, previous: unlisted)
        #expect(late.answer(for: record)?.selections == [key: ["one", "three"]], "the list came with a later read")
        for invalid: Any in [["one", "one"], ["unknown"], ["one", "two", "three"], "one", NSNull()] {
            let refused = try card(invalid)
            #expect(refused.supportedPicks == nil && refused.asksForPicks, "\(invalid)")
        }
    }

    @Test(arguments: [false, true])
    func allowSendsTheChosenIDsAndEchoesTheDigestOnlyAfterTheCheck(_ lostReply: Bool) async throws {
        let wire = try CardPicksSamples.abilityWire()
        let card = try ElicitationRecord(wire: wire)
        let selections = ["calendar": ["s898b9c42b6ecab7008ef9553"]]
        let digest = "sha256:6063b4b8472e9b7363793c8895aa0ff08122facaf712523acddb2b74e30a182b"
        var settled = wire
        settled["state"] = "answered"
        settled["answeredChoiceId"] = "allow"
        settled["selections"] = selections
        let client = ConsentPresenceClient(reply: ConsentFixture.data(["result": ["ok": true, "elicitation": settled]]),
            readBack: lostReply ? ConsentFixture.data(settled) : nil)
        let check = ConsentAuthenticatorStub(approve: true) { #expect(await client.answers.isEmpty) }
        let store = installed(card, client: client, check: check)
        let option = try #require(card.option(id: "allow"))
        await store.tap(option, on: card, picks: .init(selections: selections, digest: "stale"))
        #expect(await check.attempts == 0)
        let section = try #require(card.supportedPicks?.sections.first)
        var picked = ElicitationPicksSelection()
        #expect(picked.answer(for: card)?.selections == ["calendar": []])
        picked.toggle(try #require(section.options.first?.id), in: section)
        await store.tap(option, on: card, picks: picked.answer(for: card))
        #expect(await check.attempts == 1)
        let calls = await client.answers
        #expect(calls.count == 1)
        let params = try #require(calls.first)
        #expect(params["choiceId"] as? String == "allow")
        #expect(params["selections"] as? [String: [String]] == selections)
        #expect(params["picksDigest"] as? String == digest)
        #expect(params["userPresence"] as? String == "verified")
        #expect(await client.reads == (lostReply ? 1 : 0))
        #expect(await client.lookups == (lostReply ? 1 : 0))
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    @Test(arguments: ["selections", "digest"], [false, true])
    func aReceiptWithDifferentPicksRequiresReadback(_ mismatch: String, retained: Bool) async throws {
        let wire = try CardPicksSamples.abilityWire()
        let card = try ElicitationRecord(wire: wire)
        let section = try #require(card.supportedPicks?.sections.first)
        var picked = ElicitationPicksSelection()
        picked.toggle(try #require(section.options.first?.id), in: section)
        let sent = try #require(picked.answer(for: card))
        var other = wire
        other["state"] = "answered"
        other["answeredChoiceId"] = "allow"
        other["selections"] = mismatch == "selections" ? [section.key: [String]()] : sent.selections
        if mismatch == "digest" { other["picksDigest"] = "different" }
        let reply = ConsentFixture.data(["ok": true, "elicitation": other])
        let client = GatedCardComputer()
        await client.queueAnswer(retained ? .retained(reply) : .afterDispatch(reply))
        await client.queueGet(.bytes(ConsentFixture.data(other)))
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: true))
        await store.tap(try #require(card.option(id: "allow")), on: card, picks: sent)
        #expect(await client.answers == ["allow"])
        #expect(await client.details == 1)
        #expect(store.localState(id: card.id) == .alreadySettled)
    }

    /// An answer whose reply is lost without an effect id is settled by
    /// reading the card, at once or, after a read that timed out, when the
    /// card is checked again. Only a card that recorded this choice with these
    /// exact picks counts as answered here; the same choice with other picks
    /// was answered elsewhere. The answer is sent once either way.
    @Test(arguments: [false, true], [false, true])
    func aLostAnswerWithoutAnEffectCreditsOnlyTheExactPicks(firstReadTimesOut: Bool, samePicks: Bool) async throws {
        let wire = try CardPicksSamples.abilityWire()
        let card = try ElicitationRecord(wire: wire)
        let section = try #require(card.supportedPicks?.sections.first)
        var picked = ElicitationPicksSelection()
        picked.toggle(try #require(section.options.first?.id), in: section)
        let sent = try #require(picked.answer(for: card))
        var settled = wire
        settled["state"] = "answered"
        settled["answeredChoiceId"] = "allow"
        settled["selections"] = samePicks ? sent.selections : ["calendar": [String]()]
        let readBack = ConsentFixture.data(settled)
        let client = NoEffectAnswerClient(reads: firstReadTimesOut ? [.timedOut, .card(readBack)] : [.card(readBack)])
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: true))
        let allow = try #require(card.option(id: "allow"))
        await store.tap(allow, on: card, picks: sent)
        if firstReadTimesOut {
            #expect(store.localState(id: card.id) == .settling)
            #expect(!store.canAnswer(card))
            #expect(store.failure?.text == "This request is unavailable. Its answer could not be confirmed. Open it again to check.")
            await store.tap(allow, on: card, picks: sent)
            await store.resolveAwaitedAnswer(id: card.id)
        }
        #expect(await client.answers.count == 1)
        #expect(await client.readCount == (firstReadTimesOut ? 2 : 1))
        #expect(store.localState(id: card.id) == (samePicks ? .answeredHere : .alreadySettled))
    }

    @Test(arguments: ["stale-digest", "duplicate-id"])
    func picksRefusalsUseTheirCodeAndRefreshTheList(_ name: String) async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.pendingWire())
        let reply = try CardPicksSamples.result("answer_refusals", name)
        let client = ConsentPresenceClient(reply: ConsentFixture.data(["result": reply]))
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: true))
        let view = ElicitationCardView(store: store, record: card)
        view.refreshContent()
        let orchard = try #require(button("Orchard shifts", in: view))
        #expect(hasMark("square", in: orchard))
        #expect(orchard.accessibilityActivate())
        #expect(button("Volunteer calendar", in: view)?.accessibilityActivate() == true)
        let pick = ElicitationPicksAnswer(selections: ["calendars": ["orchard", "volunteers"], "chats": []],
                                         digest: try #require(card.picksDigest))
        await store.tap(try #require(card.option(id: "approve")), on: card, picks: pick)
        let updated = try #require(store.pending.first)
        view.update(updated)
        #expect(store.localState(id: card.id) == .none)
        #expect(button("Orchard shifts", in: view) == nil)
        #expect(button("Volunteer calendar", in: view)?.accessibilityTraits.contains(.selected) == true)
        if name == "stale-digest" {
            #expect(store.failure?.text == "This request changed while you were choosing. “Orchard shifts” is gone; your other choices are kept.")
        } else {
            #expect(store.failure?.pickSection == "calendars")
            #expect(store.failure?.text == "Choose 1 or 2.")
        }
    }

    @Test func approvalUsesTheSameWordingAndKeepsTheDeviceGlyph() throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.presenceOnlyWire())
        let client = ConsentPresenceClient()
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
        func containsImage(_ image: UIImage, in view: UIView) -> Bool {
            (view as? UIImageView)?.image == image || view.subviews.contains { containsImage(image, in: $0) }
        }
        for (kind, symbol) in [(LABiometryType.faceID, "faceid"), (.touchID, "touchid"), (.none, "lock")] {
            let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(kind) })
            try DeviceOwnerCheck.$testCache.withValue(cache) {
                let view = ElicitationCardView(store: store, record: card)
                view.refreshContent()
                let choice = try #require(button("Approve, then verify it’s you", in: view))
                #expect(choice.isEnabled)
                let font = ApprovalUI.scaledFont(.caption1, view.traitCollection, rounded: true, weight: .semibold)
                let image = try #require(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font)))
                #expect(containsImage(image, in: choice))
            }
        }
    }

    @Test func presenceCardRendersFromBellApprovalsAndOnItsOwnPage() async throws {
        let wire = try CardPicksSamples.folderRegistrationWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient()
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try await DeviceOwnerCheck.$testCache.withValue(cache) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
            let page = ElicitationScreen(elicitationID: card.id, store: store, sceneState: .foregroundInactive)
            try await AppearanceProbe.withWindow(in: scene, style: .light, make: { page }) { window, _ in
                assertRegistrationOptions(in: page.view)
                try saveRender("card-page", in: window)
            }

            let presenter = UIViewController()
            presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            environment.projects.elicitations.apply(page: ElicitationListPage(records: [card], unreadable: []))
            let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "bell-consent-presence.\(UUID())")))
            model.tab = .approvals
            let item = AgentPagePresentation.NeedsYouItem(source: .consent(cardKey: card.id), question: card.prompt,
                options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: nil, byline: "Entorhinal")
            model.approvals = [item]
            let bell = AttentionSheetController(model: model, environment: environment,
                activity: UserActivityMonitor(), sceneState: .foregroundInactive)
            try await AppearanceProbe.withWindow(in: scene, style: .light, make: { presenter }) { window, _ in
                try await withPresentedSheet(bell, from: presenter) {
                    window.layoutIfNeeded()
                    #expect(UIKitComparison.accessibility(in: window).contains { $0.label?.contains(card.prompt) == true })
                    try saveRender("bell-approvals-tab", in: window)

                    let route = try #require(AttentionRoute(item))
                    UIView.performWithoutAnimation { bell.open(route) }
                    let bellPage = try #require(bell.topViewController as? ElicitationScreen)
                    try #require(await WatchTestSupport.eventually {
                        bellPage.viewIfLoaded?.window === window && bell.transitionCoordinator == nil
                    })
                    let body = try #require(bellPage.view.subviews.compactMap { $0 as? ElicitationCardView }.first)
                    // UIKit can lay out the pushed page later, without the fixture's
                    // simulated Face ID. Redraw it with Face ID before capturing it.
                    body.refreshContent()
                    assertRegistrationOptions(in: bellPage.view)
                    try saveRender("bell-approval-card", in: window)
                }
            }
        }
        #expect(await client.answers.isEmpty)
    }

    private func withPresentedSheet(_ sheet: UIViewController, from presenter: UIViewController,
                                    draw: () async throws -> Void) async throws {
        await withCheckedContinuation { continuation in
            presenter.present(sheet, animated: false) { continuation.resume() }
        }
        let result: Result<Void, Error>
        do { result = .success(try await draw()) }
        catch { result = .failure(error) }
        await withCheckedContinuation { continuation in
            presenter.dismiss(animated: false) { continuation.resume() }
        }
        try result.get()
    }

    private func button(_ title: String, in view: UIView) -> AskPageButton? {
        if let button = view as? AskPageButton, button.accessibilityLabel == title { return button }
        return view.subviews.lazy.compactMap { button(title, in: $0) }.first
    }

    private func hasMark(_ symbol: String, in view: UIView) -> Bool {
        if let mark = view as? UIImageView, mark.accessibilityIdentifier == symbol, mark.image != nil { return true }
        return view.subviews.contains { hasMark(symbol, in: $0) }
    }

    private func assertRegistrationOptions(in view: UIView) {
        let labels = UIKitComparison.visibleTexts(in: view)
        for title in ["Approve once", "Approve always for this workspace"] {
            #expect(labels.contains(title))
            #expect(button("\(title), then verify it’s you", in: view)?.isEnabled == true)
        }
        #expect(button("Deny", in: view)?.isEnabled == true)
    }

    private func saveRender(_ name: String, in window: UIWindow) throws {
        guard let folder = try TestRenders.folder("consent-phone-presence") else { return }
        let capture = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
    }

    private func answered(_ wire: [String: Any], choice: String) -> Data {
        var settled = wire
        settled["state"] = "answered"
        settled["answeredChoiceId"] = choice
        return ConsentFixture.data(["result": ["ok": true, "elicitation": settled]])
    }

    private func installed(_ card: ElicitationRecord, client: some ManagementClient,
                            check: ConsentAuthenticatorStub) -> ElicitationStore {
        let store = ElicitationStore(clients: [client], consentAuthenticator: check)
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        return store
    }
}

extension ConsentPresenceTests {
    @Test func renderAbilityTurnOnCardStates() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let creature = try #require(UIImage(contentsOfFile: fixtures.appendingPathComponent(
            "avatarkit-wild-v3/wild__wild-port-0869__v3__neutral__256px__keep__premultiplied.png").path))
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-alf", name: "ALF", harness: "fixture", session: "alf",
                                creature: creature, tint: CreatureTint(picture: creature))])
        let client = ConsentPresenceClient()
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try await DeviceOwnerCheck.$testCache.withValue(cache) {
            var wire = try CardPicksSamples.abilityWire()
            let fallback = try ElicitationRecord(wire: wire)
            wire["title"] = "Let this Alfonso use Calendar?"
            let named = try ElicitationRecord(wire: wire)
            wire["prompt"] = "@acme · version 1.0.0\nNot audited by CortexKit.\nIt can read."
            let thirdParty = try ElicitationRecord(wire: wire)
            var sections = try #require((wire["cardPicks"] as? [String: Any])?["sections"] as? [[String: Any]])
            sections[0]["min"] = 1
            wire["cardPicks"] = ["sections": sections]
            let required = try ElicitationRecord(wire: wire)

            for (name, card) in [("00-served-title", fallback), ("01-turn-on-cortexkit", named),
                                 ("02-turn-on-third-party", thirdParty), ("05-required", required)] {
                let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
                let page = ElicitationScreen(elicitationID: card.id, store: store, directory: directory,
                                             sceneState: .foregroundInactive)
                try await withAbilityRenderWindow(page) { window in
                    let body = try #require(page.view.subviews.compactMap { $0 as? ElicitationCardView }.first)
                    body.refreshContent()
                    window.layoutIfNeeded()
                    try #require(button("Verify it’s you to approve", in: page.view)?.isEnabled == (card != required))
                    try saveAbilityRender(name, in: window, to: folder)
                    if card == named {
                        try #require(button("Work", in: page.view)?.accessibilityActivate() == true)
                        window.layoutIfNeeded()
                        try saveAbilityRender("04-work-picked", in: window, to: folder)
                    }
                }
            }

            // Show the existing settings check separately; it does not come from tapping Allow on a card.
            let presenter = UIViewController()
            presenter.view.backgroundColor = PaperPalette.paper
            try await withAbilityRenderWindow(presenter) { window in
                let prompt = try renderPresencePrompt(fixtures: fixtures, client: client)
                let sheet = OperatorPresenceSheet(prompt: prompt, category: .large) { _ in }
                try await withPresentedSheet(sheet, from: presenter) {
                    sheet.refresh()
                    window.layoutIfNeeded()
                    try #require(UIKitComparison.visibleTexts(in: sheet.view).contains("Verify it’s you to approve"))
                    try saveAbilityRender("03-check-sheet", in: window, to: folder)
                }
            }
        }
    }

    private func renderPresencePrompt(fixtures: URL, client: ConsentPresenceClient) throws -> OperatorPresencePrompt {
        let source = try Data(contentsOf: fixtures.appendingPathComponent("callosum-presence-v1/cases.json"))
        let samples = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var wire = try #require(samples["notice"] as? [String: Any])
        let summary = "Turn on Calendar for ALF"
        wire["summary"] = summary
        wire["summary_sha256"] = "sha256:" + Hex.lowercase(Data(SHA256.hash(data: Data(summary.utf8))))
        wire["asked_by"] = ModuleNames.name(for: "cerebellum")
        wire["expires_at_ms"] = UInt64(Date().addingTimeInterval(290).timeIntervalSince1970 * 1000)
        let notice = try JSONDecoder().decode(OperatorPresenceNotice.self, from: ConsentFixture.data(wire))
        guard case let .request(request) = notice else { throw ManagementCallError(message: "Expected a check request") }
        try #require(request.summaryMatchesHash)
        let computer = OperatorPresenceService.Computer(id: request.facts.computer, name: "home-mac",
            identity: ObjectIdentifier(client), client: client, availability: { .notOffered }, changes: { AsyncStream { $0.finish() } },
            openWatch: { throw ManagementCallError(message: "The render never opens a presence watch") }, liveSession: { 1 })
        let prompt = OperatorPresencePrompt(request, computer: computer, session: 1)
        prompt.setup = .ready
        return prompt
    }

    private func withAbilityRenderWindow(_ page: UIViewController, draw: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        let navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(navigation, in: window)
        try await draw(window)
    }

    private func saveAbilityRender(_ name: String, in window: UIWindow, to folder: URL) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        format.preferredRange = .standard
        var drawn = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drawn && image.size == CGSize(width: 402, height: 874))
        let png = try #require(image.pngData())
        try png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
