import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum BasalFlowCardSamples {
    enum Card: String, CaseIterable {
        case agentNew = "agent-new"
        case agentUpdate = "agent-update-v2"
        case flowSecrets = "flow-secrets"
        case maxExplanation = "max-explanation"
        case operatorInstall = "operator-install"
        case packageRegister = "package-register"
        case switchRefile = "switch-refile-agent"

        var id: String {
            switch self {
            case .agentNew: "el_1"
            case .agentUpdate: "el_2"
            case .flowSecrets: "el_3"
            case .maxExplanation: "el_4"
            case .operatorInstall: "el_5"
            case .packageRegister: "el_6"
            case .switchRefile: "el_7"
            }
        }

        var kind: String { self == .packageRegister ? "package" : "flow_install" }

        func envelope() throws -> Data { try bytes(rawValue + "-phone-get.json") }

        func record(envelope: Data? = nil) async throws -> ElicitationRecord {
            let client = FlowCardStructureReplayClient(try envelope ?? self.envelope())
            return try #require(try await client.elicitation(id: id))
        }
    }

    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/basal-flow-install-cards-served-v1.2")
    static let deadline: Int64 = 1_777_593_660_000
    static let explanation = String(repeating: "🧪", count: 1_499) + "🔚"

    static func bytes(_ file: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(file))
    }

    static func list() async throws -> ElicitationListPage {
        let client = FlowCardStructureReplayClient(try bytes("phone-list-pending.json"))
        return try #require(try await client.pendingConsents().page)
    }
}

@MainActor
struct BasalFlowCardTests {
    typealias Card = BasalFlowCardSamples.Card

    @Test func manifestMatchesTheProducer() throws {
        let bytes = try BasalFlowCardSamples.bytes("SHA256SUMS")
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "32acd8145416b03d84867c1ca00cb8417c1f782cd2ff9d783b50c8a61261c3f4")
    }

    @Test(arguments: Card.allCases)
    func getKeepsTheModuleAsRequester(_ card: Card) async throws {
        let record = try await card.record()
        checkModuleCard(record, card: card)
    }

    @Test func pendingListKeepsEveryCardOutsideTheAuthorsAgentPage() async throws {
        let page = try await BasalFlowCardSamples.list()
        #expect(page.unreadable.isEmpty)
        #expect(page.records.count == Card.allCases.count)
        for card in Card.allCases {
            let record = try #require(page.records.first { $0.elicitationID == card.id }, "\(card.rawValue)")
            checkModuleCard(record, card: card)
        }
        // Basal owns the card even when the flow's author is an agent in the dock.
        let author = AgentFleetIdentityRow(agentId: "ag_vector_sample", displayName: "Sample Agent", tag: "sample",
            labels: [], role: "head", avatar: nil, project: nil, workspace: nil)
        let dock = [AgentFleetRow(identity: author, core: nil)]
        let unplaced = AgentPagePresentation.unplaced(rows: dock, asks: [], consents: page.records)
        #expect(unplaced.consents == page.records)
        let notes = AgentPagePresentation.attentionApprovals(consents: unplaced.consents, unreadable: [])
        #expect(notes.count == Card.allCases.count)
        #expect(notes.allSatisfy { $0.byline == "Automations asks" })
    }

    @Test func flowSecretsBindsBothStatementsAndStopsAllowAtTheServedDeadline() async throws {
        let get = try await Card.flowSecrets.record()
        let page = try await BasalFlowCardSamples.list()
        let listed = try #require(page.records.first { $0.elicitationID == Card.flowSecrets.id })
        let deadline = BasalFlowCardSamples.deadline
        let before = Date(timeIntervalSince1970: Double(deadline - 1_000) / 1_000)
        let after = Date(timeIntervalSince1970: Double(deadline + 1_000) / 1_000)
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], now: { after }, makeSecretSession: { _ in fixture.session() })
        let identity = try SecretFlowIdentity(object: [
            "flow_id": "sample-vault", "version": 1, "install_id": "00000000000000000000000000000003",
            "code_hash": "fca19eeb4995791a2520e2e818982c0e9e696871a67dba1e698293ec781f75bf",
        ] as [String: Any])
        for record in [get, listed] {
            #expect(record.isFlowInstallSecrets)
            #expect(record.flowSecrets?.identity == identity)
            let body = try #require(FlowSecretsCard.body(record, members: .oneFakeVault))
            #expect(body.flow == identity)
            #expect(body.items.map(\.requestID) == ["01HF7YAT000000000000000001", "01HF7YAT000000000000000002"])
            #expect(body.items.map(\.statement.entry.name) == ["inventory-token", "status-token"])
            #expect(body.items.map(\.statement.flow) == [identity, identity])
            #expect(body.memberID == SecretFakeVault.memberID)
            #expect(body.askingMemberID == nil)
            #expect(body.items.map(\.statement.use) == [
                .apiKey(host: "service.test", pathPrefix: "/inventory", location: "header:X-Api-Key", methods: ["GET"]),
                .apiKey(host: "service.test", pathPrefix: "/status", location: "header:X-Api-Key", methods: ["GET"]),
            ])
            #expect(record.expiresAtMs == deadline)
            #expect(FlowSecretsCard.earliestExpiry(body) == deadline)
            let model = FlowSecretsCardModel()
            #expect(model.allowBlocker(record, members: .oneFakeVault,
                nowMillis: Int64(before.timeIntervalSince1970 * 1_000)) == nil)
            #expect(model.allowBlocker(record, members: .oneFakeVault, nowMillis: deadline) == FlowSecretsCard.expiredLine)
        }
        store.apply(page: ElicitationListPage(records: [get], unreadable: []))
        await store.flowSecretsModel(for: get).allow(get, store: store, computer: "Studio", now: after)
        #expect(fixture.maker.signatures == 0)
        #expect(await fixture.vault.calls.isEmpty)
    }

    @Test func noOptionsShouldOfferNoAllow() async throws {
        try await expectNoSignedAllow(.noOptions)
    }

    @Test func unknownGrantGroupShouldOfferNoAllow() async throws {
        try await expectNoSignedAllow(.unknownGroup)
    }

    @Test(arguments: [SignedAllowOptionVariant.danger, .multipleOrdinaryGrants])
    func otherOptionsShouldOfferNoAllow(_ variant: SignedAllowOptionVariant) async throws {
        try await expectNoSignedAllow(variant)
    }

    private func expectNoSignedAllow(_ variant: SignedAllowOptionVariant) async throws {
        let card = Card.flowSecrets
        let original = try await card.record()
        let nowMillis = BasalFlowCardSamples.deadline - 1_000
        let now = Date(timeIntervalSince1970: Double(nowMillis) / 1_000)
        try #require(FlowSecretsCardModel().allowBlocker(original, members: .oneFakeVault, nowMillis: nowMillis) == nil)
        var envelope = try #require(JSONSerialization.jsonObject(with: card.envelope()) as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        try variant.apply(to: &result)
        envelope["result"] = result
        let record = try await card.record(envelope: JSONSerialization.data(withJSONObject: envelope))

        let fixture = SecretSessionFixture()
        await fixture.vault.script(.secretApprove, .body("""
            {"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},
                        {"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}
            """))
        let store = ElicitationStore(clients: [fixture.vault], now: { now }, makeSecretSession: { _ in fixture.session() })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        try #require(store.canAnswer(record))
        #expect(model.allowBlocker(record, members: .oneFakeVault, nowMillis: nowMillis) == FlowSecretsCard.unreadableLine)
        await model.allow(record, store: store, computer: "Studio", now: now)
        #expect(model.stage == .choosing)
        await fixture.expectSignedAllowRefused(record, in: store)
    }

    @Test func signedAnswerUsesBasalsOrdinaryGrantInsteadOfAnEarlierGroupedGrant() async throws {
        let card = Card.flowSecrets
        var envelope = try #require(JSONSerialization.jsonObject(with: card.envelope()) as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var options = try #require(result["options"] as? [[String: Any]])
        options.insert(["id": "broader", "effect": "grant", "label": "Broader", "group": "danger"], at: 0)
        result["options"] = options
        envelope["result"] = result
        let record = try await card.record(envelope: JSONSerialization.data(withJSONObject: envelope))
        let fixture = SecretSessionFixture()
        await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "approve", object: result)))
        let before = Date(timeIntervalSince1970: Double(BasalFlowCardSamples.deadline - 1_000) / 1_000)
        let store = ElicitationStore(clients: [fixture.vault], now: { before })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))

        let settled = await store.answerSecretUse(record, envelope: Data("kept envelope".utf8))
        #expect(settled)
        let answers = await fixture.vault.calls(.consentAnswer)
        #expect(answers.map { $0.params["choiceId"] } == ["approve"])
    }

    @Test func updateKeepsTheChangesAndItsVersionOneComparison() async throws {
        let record = try await Card.agentUpdate.record()
        let summary = "Checks twice as often so the queue count stays current."
        #expect(record.changes == .init(label: "What changed", text: summary))
        #expect(record.comparison == ElicitationComparison(
            against: "version 1, which you approved", note: summary, rows: [
                .init(label: "Runs", change: "changed", before: "Every hour", after: "Every 30 minutes"),
                .init(label: "Script", change: "changed", before: nil, after: "New version. The source view shows it."),
            ]))
        #expect(record.hasStructuredSections)
    }

    @Test func packageRegistrationKeepsItsPackageBody() async throws {
        let record = try await Card.packageRegister.record()
        let body = try #require(record.package)
        #expect(body.name == "sample-template")
        #expect(body.version == 1)
        #expect(body.script == "return 1;")
        #expect(record.flowSecrets == nil)
        #expect(record.facts.contains(.init(label: "Parameter interval", value: "A duration from 30 minutes to 1 day")))
    }

    @Test func operatorInstallNamesTheOperatorAsYou() async throws {
        let record = try await Card.operatorInstall.record()
        #expect(record.facts.contains(.init(label: "Author", value: "You")))
    }

    @Test func noCardCarriesDryRunTokensFact() async throws {
        for card in Card.allCases {
            let record = try await card.record()
            #expect(!record.facts.contains(where: { $0.label == "Dry run tokens" }), "\(card.rawValue)")
        }
        let page = try await BasalFlowCardSamples.list()
        for record in page.records {
            #expect(!record.facts.contains(where: { $0.label == "Dry run tokens" }), "\(record.elicitationID)")
        }
    }

    @Test func packageRegistrationUsesNewTemplateTitle() async throws {
        let record = try await Card.packageRegister.record()
        #expect(record.title == "New template")
    }

    @Test func packageRegistrationRunsOnEachAgentsInterval() async throws {
        let record = try await Card.packageRegister.record()
        #expect(record.capabilities?.rows.contains(.init(label: "Runs", value: "on an interval each agent sets")) == true)
    }

    @Test func explanationKeepsAllCharactersInBothReads() async throws {
        let get = try await Card.maxExplanation.record()
        let page = try await BasalFlowCardSamples.list()
        let listed = try #require(page.records.first { $0.elicitationID == Card.maxExplanation.id })
        for record in [get, listed] {
            let explanation = try #require(record.explanation)
            #expect(explanation.text.count == 1_500)
            #expect(explanation.text == BasalFlowCardSamples.explanation)
        }
    }

    @Test(arguments: Card.allCases.filter { $0 != .flowSecrets }, [nil, "future-group"] as [String?])
    func genericCardsOfferNoGrantWithoutAKnownOption(_ card: Card, group: String?) async throws {
        var envelope = try #require(JSONSerialization.jsonObject(with: card.envelope()) as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var options = try #require(result["options"] as? [[String: Any]])
        let grant = try #require(options.firstIndex { $0["effect"] as? String == "grant" })
        // An absent group on an option is valid. Probe an empty option list and
        // explicit group values separately so the wire distinction is exercised.
        if let group { options[grant]["group"] = group } else { options = [] }
        result["options"] = options
        envelope["result"] = result
        let record = try await card.record(envelope: JSONSerialization.data(withJSONObject: envelope))
        let phone = try ApprovalPageTests.Phone(record)
        let offered = try #require(phone.page).options
        if group == nil {
            #expect(!offered.contains { $0.allows })
        } else {
            #expect(offered.allSatisfy { !$0.allows || $0.isDangerous })
        }
    }

    private func checkModuleCard(_ record: ElicitationRecord, card: Card) {
        #expect(record.elicitationID == card.id)
        #expect(record.kind == card.kind)
        #expect(record.isPending && !record.inputsUnreadable)
        #expect(record.subject == .init(agentID: nil, headAgentID: nil, label: "reserved:basal"))
        #expect(record.requesterName == "Automations")
        #expect(record.options.map(\.effect) == [.grant, .decline])
        #expect(record.options.allSatisfy { $0.group == nil })
        switch card {
        case .agentNew, .agentUpdate, .flowSecrets, .maxExplanation, .switchRefile:
            #expect(record.facts.contains(.init(label: "Author", value: "Sample Agent (verified)")))
        case .operatorInstall:
            #expect(record.facts.contains(.init(label: "Author", value: "You")))
        case .packageRegister:
            break
        }
        #expect(AskAsker.resolve(record, in: AgentCreatureDirectory()).title == "Automations asks")
        #expect(!AgentPagePresentation.consent(record, belongsTo: "ag_vector_sample"))
    }
}
