import CryptoKit
import Foundation
import LocalAuthentication
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum CardPicksSamples {
    static func result(_ keys: String..., version: Int = 2) throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("consent-card-picks-v\(version)/cases.json")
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
        let url = TestFolders.fixtures
            .appendingPathComponent("ability-access-v1/ability-turn-on.json")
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
        wire["subject"] = ["agentId": "agent-alf", "headAgentId": "agent-alf", "label": "ALE"]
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
        let filed = Int64(Date().timeIntervalSince1970 * 1_000)
        wire["createdAtMs"] = filed
        wire["expiresAtMs"] = filed + 600_000
        wire["expiresInMs"] = 600_000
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
    nonisolated let computerID: String?
    private let initialRead: Data?
    private let answerReply: Data
    private let readBack: Data?
    private(set) var answers: [[String: any Sendable]] = []
    private(set) var reads = 0
    private(set) var lookups = 0

    init(reply: Data = Data("{\"result\":{}}".utf8), readBack: Data? = nil, initialRead: Data? = nil, computerID: String? = nil) {
        answerReply = reply
        self.readBack = readBack
        self.initialRead = initialRead
        self.computerID = computerID
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "consent.get", let body = answers.isEmpty ? initialRead ?? readBack : readBack ?? initialRead {
            reads += 1
            return body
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

private actor ConsentAuthenticatorStub {
    private(set) var attempts = 0
    private let approve: Bool
    private let beforeResult: @Sendable () async -> Void

    init(approve: Bool, beforeResult: @escaping @Sendable () async -> Void = {}) {
        self.approve = approve
        self.beforeResult = beforeResult
    }

    func check() async -> ApprovalMachine.Checked {
        attempts += 1
        await beforeResult()
        return approve ? .verified : .cancelled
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
        let folder = TestFolders.fixtures
            .appendingPathComponent("answer-any-device-v1")
        func sample(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }

        // Each route has a separate store. They deliberately all start at el_1.
        var cards: [ElicitationRecord] = []
        for (index, route) in ["desktop", "paired", "phone"].enumerated() {
            let body = try FedManagementClient.decodeReply(body: sample(route + "-get-reply"), method: "consent.get")
            var card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
            card.computer = index
            #expect(card.isPending && card.requirePresence)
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
        let selected = try #require(cards.last)
        let phone = ConsentPresenceClient(reply: try sample("phone-answer-reply"), initialRead: try #require(selected.served?.json))
        let owner = ConsentAuthenticatorStub(approve: true) { #expect(await phone.answers.isEmpty) }
        let store = withOwnerCheck(owner) {
            ElicitationStore(clients: [desktop, paired, phone], now: { Date(timeIntervalSince1970: 10) })
        }
        store.apply(page: .init(records: cards, unreadable: []))
        #expect(store.pending.count == 3 && store.canAnswer(selected))
        let approval = OpenApprovalForTest(selected, in: store)
        defer { approval.close() }
        let allow = try #require(selected.soleOrdinaryOption(effect: .grant)).id
        approval.tap(allow, on: try await approval.ready(allow))
        try #require(await WatchTestSupport.eventually { store.pending.count == 2 })
        #expect(await owner.attempts == 1)
        #expect(await desktop.answers.isEmpty)
        #expect(await paired.answers.isEmpty)
        let answers = await phone.answers
        try #require(answers.count == 1)
        var params = answers[0]
        // Generic samples omit the app's standard list of supported card kinds.
        let features = params.removeValue(forKey: "clientFeatures") as? [String]
        #expect(features?.contains(ElicitationWireKeys.featureServedTime) == true)
        let request = try #require(JSONSerialization.jsonObject(with: sample("phone-answer-request")) as? [String: Any])
        let expected = try #require(request["params"] as? NSDictionary)
        #expect(NSDictionary(dictionary: params) == expected)
        guard case .settled? = store.desk.showing.page?.state else { Issue.record("No settled page"); return }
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
        #expect(card.requesterName == "Fonsos and Projects")
        #expect(card.prompt == "Let Garden Planner use these calendars and chats?")
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        let sections = try #require(phone.page?.sections).map(\.section)
        #expect(sections.map(\.key) == ["calendars", "chats"])
        #expect(sections.map(\.itemNoun) == [version == 2 ? "calendar" : nil, nil])
        #expect(sections.map(\.label.text) == ["Calendars for River Example", "Chats for Sky Example"])
        #expect(sections.map(\.min) == [1, 0])
        #expect(sections.map(\.max) == [2, 1])
        #expect(sections.first?.options.map(\.id) == ["orchard", "volunteers"])
        #expect(sections.first?.options.first?.label.text == "Orchard shifts")
        let limits = try #require(phone.words?.sections).map { ApprovalText(now: phone.now).plain($0.limit) }
        #expect(limits == ["Choose 1 or 2", "Choose up to 1"])
        let stale = try CardPicksSamples.result("answer_refusals", "stale-digest", version: version)
        let refreshed = try ElicitationRecord(wire: #require(stale["elicitation"]))
        #expect(refreshed.picksDigest == "garden-planner example v2")
        #expect(refreshed.requesterName == "Fonsos and Projects")
        for (sample, label) in [("phone_approved", "Approve"), ("decline", "Decline")] {
            let reply = try CardPicksSamples.result(sample, version: version)
            let settled = try ElicitationRecord(wire: #require(reply["elicitation"]))
            #expect(settled.answeredOption?.label == label)
        }
        let legacy = try ElicitationRecord(wire: ConsentFixture.record())
        #expect(!legacy.requirePresence)
        #expect(legacy.cardPicks == nil)
        #expect(legacy.picksDigest == nil)
    }

    @Test func backupAndRestoreShowsItsAskerQuestionAndBothAnswers() throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("consent-requester-engram-v1")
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
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        let options = try #require(phone.page?.options)
        #expect(options.map(\.label.text) == ["Let it use my backups", "Don't allow"])
        #expect(!options.contains { $0.isDangerous })
        for (name, label) in [("phone-approval", "Let it use my backups"), ("decline", "Don't allow"),
                              ("withdraw-answered", "Let it use my backups")] {
            let data = try result("\(name)-phone-answer-reply", method: "consent.answer")
            let settled = try #require(ElicitationReplyParser.answerOutcome(data: data).record)
            #expect(settled.answeredOption?.label == label)
        }
    }

    @Test func deviceOwnerCheckIsAVisibleTrailingBadgeNotPartOfTheChoice() async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.folderRegistrationWire())
        let client = ConsentPresenceClient(initialRead: try #require(card.served?.json))
        let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try await DeviceOwnerCheck.$testCache.withValue(cache) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previous = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = .light
            let page = ElicitationScreen(elicitationID: card.id, store: store, computerNames: ["Studio"], sceneState: .foregroundInactive)
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page, in: window)
            try #require(await WatchTestSupport.eventually { button("Deny", in: page.view) != nil })
            try saveRender("rule-5-owner-check", in: window)
            func descendants(_ view: UIView) -> [UIView] {
                [view] + view.subviews.flatMap(descendants)
            }
            for title in ["Approve once", "Approve always for this workspace"] {
                let choice = try #require(button("\(title), then verify it’s you", in: page.view))
                let views = descendants(choice)
                let words = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == title })
                let glyph = try #require(views.compactMap { $0 as? UIImageView }.first { $0.accessibilityIdentifier == "faceid" })
                #expect(glyph.image != nil && glyph.tintColor == words.textColor)
                #expect(glyph.convert(glyph.bounds, to: choice).minX >= words.convert(words.bounds, to: choice).maxX)
                #expect(!UIKitComparison.visibleTexts(in: choice).contains("Verify it’s you"))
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
            #expect(primary.accessibilityLabel == "Allow, then verify it’s you")
            #expect(labels == ["Allow"])
            #expect(views.filter { $0 is AskPageCard }.count == 1)
            let words = try #require(views.compactMap { $0 as? UILabel }.first)
            let glyph = try #require(views.compactMap { $0 as? UIImageView }.first)
            let expected = AskPageUI.symbol("faceid", font: words.font, color: words.textColor).image
            #expect(glyph.image == expected)
            #expect(glyph.convert(glyph.bounds, to: primary).maxX < words.convert(words.bounds, to: primary).minX)
        }

        let secondary = capsule(.secondary)
        let views = descendants(secondary)
        let labels = views.compactMap { $0 as? UILabel }
        let words = try #require(labels.first { $0.text == "Allow" })
        let glyph = try #require(views.compactMap { $0 as? UIImageView }.first { $0.accessibilityIdentifier == "faceid" })
        #expect(secondary.accessibilityLabel == "Allow, then verify it’s you")
        #expect(labels.compactMap(\.text) == ["Allow"])
        #expect(views.filter { $0 is AskPageCard }.count == 1)
        #expect(glyph.convert(glyph.bounds, to: secondary).minX > words.convert(words.bounds, to: secondary).maxX)
    }

    @Test func incompletePicksHoldApprovalButDeclineSendsNoPicksOrMark() async throws {
        let wire = try CardPicksSamples.pendingWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(reply: answered(wire, choice: "decline"))
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        let view = try laidOut(phone)
        let approve = try #require(button("Approve, then verify it’s you", in: view))
        #expect(!approve.isEnabled)
        #expect(!approve.accessibilityActivate())
        let decline = try #require(button("Decline", in: view))
        #expect(decline.isEnabled)
        let texts = UIKitComparison.visibleTexts(in: view)
        #expect(texts.contains("Choose at least one calendar first."))
        #expect(!texts.contains("This version of Alfonso can’t show all the choices."))
        #expect(!texts.contains("This card asks for choices. Answer it on the computer."))
        try phone.tap("approve")
        try phone.tap("approve")
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
        #expect(decline.accessibilityActivate())
        _ = try await completeAnswer(on: phone, client: client, checked: false)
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
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        let section = try #require(phone.page?.sections.first?.section)
        #expect(section.itemNoun == "calendar")
        #expect(section.options.map(\.id) == ["s898b9c42b6ecab7008ef9553"])
        do {
            let view = try laidOut(phone)
            let work = try #require(button("Work", in: view))
            #expect(!work.accessibilityTraits.contains(.selected))
            #expect(hasMark("circle", in: work))
            let allow = try #require(card.option(id: "allow"))
            let choice = try #require(button(VerificationWords.after(allow.label), in: view))
            #expect(choice.isEnabled && hasMark(DeviceOwnerCheck.faceID.symbol, in: choice))
            #expect(!UIKitComparison.visibleTexts(in: choice).contains(VerificationWords.title))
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
        let futurePhone = try ApprovalPageTestsHelpers.Phone(future)
        let futureSection = try #require(futurePhone.page?.sections.first?.section)
        #expect(futureSection.itemNoun == nil)
        let view = try laidOut(futurePhone)
        #expect(UIKitComparison.visibleTexts(in: view).contains("<b>Work</b>"))
        #expect(button("<b>Work</b>", in: view)?.isEnabled == true)
    }

    /// The Fonsos an update would otherwise shut out come ticked. The person's own ticks then stay through a
    /// newer read of the card, and a list with a wrong tick can't be approved.
    @Test func preselectedOptionsStartTickedAndStayThePersonsToChange() throws {
        var wire = try CardPicksSamples.abilityWire()
        let plain = try ElicitationRecord(wire: wire)
        let plainPhone = try ApprovalPageTestsHelpers.Phone(plain)
        #expect(plainPhone.page?.sections.first?.chosen == [])
        var items = try #require((wire["cardPicks"] as? [String: Any])?["sections"] as? [[String: Any]])
        items[0]["options"] = [["id": "one", "label": "Ada"], ["id": "two", "label": "Cedar"], ["id": "three", "label": "Juniper"]]
        items[0]["min"] = 0
        items[0]["max"] = 2
        func card(_ preselected: Any) throws -> ElicitationRecord {
            items[0]["preselected"] = preselected
            wire["cardPicks"] = ["sections": items]
            return try ElicitationRecord(wire: wire)
        }
        let record = try card(["one", "three"])
        let phone = try ApprovalPageTestsHelpers.Phone(record)
        phone.advance(1_000)
        let view = try laidOut(phone)
        #expect(["Ada", "Cedar", "Juniper"].map { button($0, in: view)?.accessibilityTraits.contains(.selected) } == [true, false, true])
        #expect(phone.page?.sections.first?.chosen == ["one", "three"])
        #expect(try #require(button("Ada", in: view)).accessibilityActivate())
        let bytes = try #require(record.served?.json)
        phone.receive(bytes)
        #expect(phone.page?.sections.first?.chosen == ["three"], "a newer read ticks nothing again")
        var unlisted = wire
        unlisted.removeValue(forKey: "cardPicks")
        unlisted.removeValue(forKey: "picksDigest")
        let late = try ApprovalPageTestsHelpers.Phone(ConsentFixture.data(unlisted))
        late.receive(bytes)
        #expect(late.page?.sections.first?.chosen == ["one", "three"], "the list came with a later read")
        for invalid: Any in [["one", "one"], ["unknown"], ["one", "two", "three"], "one", NSNull()] {
            let refused = try card(invalid)
            let fallback = try ApprovalPageTestsHelpers.Phone(refused)
            #expect(fallback.page?.options.contains(where: \.allows) == false, "\(invalid)")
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
        let client = ConsentPresenceClient(reply: ConsentFixture.data(["result": ["ok": true, "alreadyAnswered": false, "elicitation": settled]]),
            readBack: lostReply ? ConsentFixture.data(settled) : nil)
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        let page = try #require(phone.page)
        #expect(page.sections.first?.chosen == [])
        try chooseCalendar(on: phone)
        phone.tellObsolete(.tap(.init(version: page.version, choices: page.choices, option: "allow")))
        #expect(!phone.asked.contains { if case .check = $0 { true } else { false } })
        try phone.tap("allow")
        #expect(await client.answers.isEmpty)
        _ = try await completeAnswer(on: phone, client: client)
        let calls = await client.answers
        #expect(calls.count == 1)
        let params = try #require(calls.first)
        #expect(params["choiceId"] as? String == "allow")
        #expect(params["selections"] as? [String: [String]] == selections)
        #expect(params["picksDigest"] as? String == digest)
        #expect(params["userPresence"] as? String == "verified")
        #expect(await client.reads == (lostReply ? 1 : 0))
        #expect(await client.lookups == (lostReply ? 1 : 0))
        guard case let .settled(receipt)? = phone.page?.state else { Issue.record("No settled page"); return }
        if !lostReply { #expect(receipt.by == .thisPhone) }
    }

    @Test(arguments: ["selections", "digest"], [false, true])
    func aReceiptWithDifferentPicksRequiresReadback(_ mismatch: String, retained: Bool) async throws {
        let wire = try CardPicksSamples.abilityWire()
        let card = try ElicitationRecord(wire: wire)
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        try chooseCalendar(on: phone)
        let section = try #require(phone.page?.sections.first)
        var other = wire
        other["state"] = "answered"
        other["answeredChoiceId"] = "allow"
        other["selections"] = [section.section.key: mismatch == "selections" ? [String]() : section.chosen]
        if mismatch == "digest" { other["picksDigest"] = "different" }
        let reply = ConsentFixture.data(["ok": true, "elicitation": other])
        let client = GatedCardComputer()
        await client.queueAnswer(retained ? .retained(reply) : .afterDispatch(reply))
        let body = ConsentFixture.data(other)
        phone.readCard = { [age = phone.age] _ in .answered(body: body, age: age) }
        try phone.tap("allow")
        _ = try await completeAnswer(on: phone, client: client)
        #expect(await client.answers == ["allow"])
        guard case let .settled(receipt)? = phone.page?.state else { Issue.record("No settled receipt"); return }
        #expect(receipt.by != .thisPhone)
    }

    /// An answer whose reply is lost without an effect id is settled by
    /// reading the card, at once or, after a read that timed out, when the
    /// card is checked again. A reading can show the committed choice, but it
    /// cannot show that this phone made other selections. The answer goes out once.
    @Test(arguments: [false, true], [false, true])
    func aLostAnswerWithoutAnEffectCreditsOnlyTheExactPicks(firstReadTimesOut: Bool, samePicks: Bool) async throws {
        let wire = try CardPicksSamples.abilityWire()
        let card = try ElicitationRecord(wire: wire)
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        try chooseCalendar(on: phone)
        let chosen = try #require(phone.page?.sections.first?.chosen)
        var settled = wire
        settled["state"] = "answered"
        settled["answeredChoiceId"] = "allow"
        settled["selections"] = ["calendar": samePicks ? chosen : [String]()]
        let readBack = ConsentFixture.data(settled)
        let client = NoEffectAnswerClient(reads: firstReadTimesOut ? [.timedOut, .card(readBack)] : [.card(readBack)])
        phone.respondsToReadActions = false
        try phone.tap("allow")
        let adapter = try await completeAnswer(on: phone, client: client)
        if firstReadTimesOut {
            guard case .unsure? = phone.page?.state else { Issue.record("A timed-out read settled the request"); return }
            #expect(phone.page?.options.isEmpty == true)
            try phone.tap("allow")
            phone.tell(.lookAgain)
            guard case let .read(number, call)? = phone.asked.last else { Issue.record("No new read"); return }
            phone.tell(.read(number: number, end: await adapter.read(call)))
        }
        #expect(await client.answers.count == 1)
        #expect(await client.readCount == (firstReadTimesOut ? 2 : 1))
        guard case let .settled(receipt)? = phone.page?.state else { Issue.record("No settled receipt"); return }
        #expect(receipt.by != .thisPhone)
    }

    @Test(arguments: ["stale-digest", "duplicate-id"])
    func picksRefusalsUseTheirCodeAndRefreshTheList(_ name: String) async throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.pendingWire())
        let reply = try CardPicksSamples.result("answer_refusals", name)
        let client = ConsentPresenceClient(reply: ConsentFixture.data(["result": reply]))
        let phone = try ApprovalPageTestsHelpers.Phone(card)
        phone.advance(1_000)
        let view = try laidOut(phone)
        let orchard = try #require(button("Orchard shifts", in: view))
        #expect(hasMark("square", in: orchard))
        #expect(orchard.accessibilityActivate())
        #expect(button("Volunteer calendar", in: view)?.accessibilityActivate() == true)
        try phone.tap("approve")
        _ = try await completeAnswer(on: phone, client: client)
        view.layoutIfNeeded()
        guard case .open? = phone.page?.state else { Issue.record("The refusal closed the request"); return }
        #expect(button("Orchard shifts", in: view) == nil)
        #expect(button("Volunteer calendar", in: view)?.accessibilityTraits.contains(.selected) == true)
        if name == "stale-digest" {
            guard case let .choicesGone(names, _)? = phone.page?.line else { Issue.record("No warning that a choice vanished"); return }
            #expect(names.map(\.text) == ["Orchard shifts"])
        } else {
            guard case .wrongChoices(section: "calendars")? = phone.page?.line else { Issue.record("No correction for calendars"); return }
        }
    }

    @Test func approvalUsesTheSameWordingAndKeepsTheDeviceGlyph() throws {
        let card = try ElicitationRecord(wire: CardPicksSamples.presenceOnlyWire())
        func containsImage(_ image: UIImage, in view: UIView) -> Bool {
            (view as? UIImageView)?.image == image || view.subviews.contains { containsImage(image, in: $0) }
        }
        for (kind, symbol) in [(LABiometryType.faceID, "faceid"), (.touchID, "touchid"), (.none, "lock")] {
            let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(kind) })
            try DeviceOwnerCheck.$testCache.withValue(cache) {
                let phone = try ApprovalPageTestsHelpers.Phone(card, ownerCheck: .current())
                let view = try laidOut(phone)
                let choice = try #require(button("Approve, then verify it’s you", in: view))
                #expect(choice.isEnabled)
                let font = ApprovalUI.scaledFont(.caption1, view.traitCollection, rounded: true, weight: .semibold)
                let image = try #require(AskPageUI.symbol(symbol, font: font, color: .black).image)
                #expect(containsImage(image, in: choice))
            }
        }
    }

    @Test func presenceCardRendersFromBellApprovalsAndOnItsOwnPage() async throws {
        let wire = try CardPicksSamples.folderRegistrationWire()
        let card = try ElicitationRecord(wire: wire)
        let client = ConsentPresenceClient(initialRead: try #require(card.served?.json), computerID: "test-studio")
        let cache = DeviceOwnerCheck.Cache(makeContext: { ConsentBiometryContext(.faceID) })
        try await DeviceOwnerCheck.$testCache.withValue(cache) {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let store = installed(card, client: client, check: ConsentAuthenticatorStub(approve: false))
            let page = ElicitationScreen(elicitationID: card.id, store: store, computerNames: ["Studio"], sceneState: .foregroundInactive)
            try await AppearanceProbe.withWindow(in: scene, style: .light, make: { page }) { window, _ in
                try #require(await WatchTestSupport.eventually { button("Deny", in: page.view) != nil })
                assertRegistrationOptions(in: page.view)
                try saveRender("card-page", in: window)
            }

            let presenter = UIViewController()
            presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            let bellStore = environment.projects.elicitations
            bellStore.pairedDisplayNames = { .init(names: ["test-studio": "Studio"], machineIDs: [:]) }
            bellStore.apply(page: ElicitationListPage(records: [card], unreadable: []))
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
                             && button("Deny", in: bellPage.view) != nil
                    })
                    #expect(bellPage.view.subviews.contains { $0 is ApprovalPageView })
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
        let store = withOwnerCheck(check) { ElicitationStore(clients: [client]) }
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        return store
    }

    private func withOwnerCheck(_ check: ConsentAuthenticatorStub, _ work: () -> ElicitationStore) -> ElicitationStore {
        AppApprovalHands.$checkForTest.withValue({ _ in await check.check() }) {
            let store = work()
            _ = store.desk
            return store
        }
    }

    private func laidOut(_ phone: ApprovalPageTestsHelpers.Phone) throws -> ApprovalPageView {
        let view = try #require(phone.view)
        view.frame = .init(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        return view
    }

    private func chooseCalendar(on phone: ApprovalPageTestsHelpers.Phone) throws {
        let page = try #require(phone.page), section = try #require(page.sections.first?.section)
        phone.tell(.pick(version: page.version, section: section.key, thing: try #require(section.options.first?.id), on: true))
    }

    private func completeAnswer(on phone: ApprovalPageTestsHelpers.Phone, client: some ManagementClient,
                                checked: Bool = true) async throws -> ApprovalCalls {
        if checked {
            guard case let .check(number, _)? = phone.asked.last else {
                Issue.record("No owner check before answering"); throw CocoaError(.coderInvalidValue)
            }
            #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
            phone.tell(.checked(number: number, end: .verified, at: phone.now.steady))
        } else {
            #expect(!phone.asked.contains { if case .check = $0 { true } else { false } })
        }
        guard case let .answer(number, call, _, _, _, _)? = phone.asked.last else {
            Issue.record("No answer action was produced"); throw CocoaError(.coderInvalidValue)
        }
        let now = phone.now
        let adapter = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        phone.tell(.answered(number: number, end: await adapter.answer(call, mayLeave: { true })))
        return adapter
    }
}

extension ConsentPresenceTests {
    @Test func renderAbilityTurnOnCardStates() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixtures = TestFolders.fixtures
        let creature = try #require(UIImage(contentsOfFile: fixtures.appendingPathComponent(
            "avatarkit-wild-v3/wild__wild-port-0869__v3__neutral__256px__keep__premultiplied.png").path))
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agent-alf", name: "ALE", harness: "fixture", session: "alf",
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
                let page = ElicitationScreen(elicitationID: card.id, store: store, computerNames: ["Studio"], directory: directory,
                                             sceneState: .foregroundInactive)
                try await withAbilityRenderWindow(page) { window in
                    try #require(await WatchTestSupport.eventually { store.desk.showing.words != nil })
                    window.layoutIfNeeded()
                    let allow = try #require(card.option(id: "allow"))
                    try #require(await WatchTestSupport.eventually {
                        button(VerificationWords.after(allow.label), in: page.view)?.isEnabled == (card != required)
                    })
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
                    try #require(UIKitComparison.visibleTexts(in: sheet.view).contains("Approve"))
                    try saveAbilityRender("03-check-sheet", in: window, to: folder)
                }
            }
        }
    }

    private func renderPresencePrompt(fixtures: URL, client: ConsentPresenceClient) throws -> OperatorPresencePrompt {
        let source = try Data(contentsOf: fixtures.appendingPathComponent("callosum-presence-v1/cases.json"))
        let samples = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var wire = try #require(samples["notice"] as? [String: Any])
        let summary = "Turn on Calendar for ALE"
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
