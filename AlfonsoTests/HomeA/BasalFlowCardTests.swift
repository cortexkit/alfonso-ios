import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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
        let signedID = "consent:" + ElicitationRecord.key(Card.flowSecrets.id, computer: 0)
        #expect(notes.first { $0.id == signedID }?.byline == "Approval needed")
        #expect(notes.filter { $0.id != signedID }.allSatisfy { $0.byline == "Automations asks" })
    }

    @Test func theBellNamesTheInstallAndKeepsItsSignedDeadline() async throws {
        let opened = try await Card.flowSecrets.record()
        let page = try await BasalFlowCardSamples.list()
        let listed = try #require(page.records.first { $0.elicitationID == Card.flowSecrets.id })
        for record in [opened, listed] {
            let row = try #require(AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [],
                directory: AgentCreatureDirectory(), members: .oneFakeVault, computerNames: ["Studio"]).first)
            #expect(row.question == "Install the automation “sample-vault”?")
            #expect(row.approvalExpiry == BasalFlowCardSamples.deadline)
            let entries = try #require(record.flowSecrets?.entries)
            #expect(entries.map(\.requestID) == ["01HF7YAT000000000000000001", "01HF7YAT000000000000000002"])
            let statements = try entries.map { entry in
                try SecretFlowStatement(bytes: #require(entry.statementB64URL.flatMap(Base64URL.decode)))
            }
            #expect(statements.map(\.entry.name) == ["inventory-token", "status-token"])
            #expect(statements.allSatisfy { $0.flow == record.flowSecrets?.identity && $0.askingMemberID == nil })
        }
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
