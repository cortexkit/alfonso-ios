import Foundation
import Testing
@testable import Alfonso

/// Which key signs an approval is chosen from its statements alone, so a
/// statement the phone can't read must never pick one.
struct SecretApprovalModeTests {
    private func request(_ statement: Data) -> SecretUseRequest {
        SecretUseRequest(requestID: "01HF0000000000000000000000", statement: statement, expiresAtMillis: 0)
    }

    @Test func anUnreadableStatementIsSignedUnderNoKey() throws {
        let fleet = request(try SecretFleetReaderSamples.pinnedFleetStatement("v4-get.json"))
        let unreadable = request(Data(#"{"v":"ck-secret-use-statement/v9"}"#.utf8))
        #expect(SecretApprovalMode([fleet]) == .fleet)
        #expect(SecretApprovalMode([unreadable]) == .mixed)
        #expect(SecretApprovalMode([fleet, unreadable]) == .mixed)
    }

    /// A flow being installed carries flow statements, which name no mode:
    /// its approval is signed with the approval key and sent to the vault as
    /// before, never refused as unreadable.
    @MainActor
    @Test func aFlowInstallCardIsApprovedThroughTheVault() async throws {
        let record = try FlowSecretsSamples.phoneRecord()
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt },
                                     makeSecretSession: { _ in fixture.session() })
        let body = try #require(FlowSecretsCard.body(record, members: store.secretVaultMembers))
        let requests = body.items.map(\.request)
        try #require(!requests.isEmpty)
        #expect(requests.allSatisfy { (try? SecretFlowStatement(bytes: $0.statement)) != nil })
        #expect(SecretApprovalMode(requests) == .forwarded)
        // A statement readable as neither kind still signs under no key.
        #expect(SecretApprovalMode(requests + [request(Data(#"{"v":"ck-secret-flow-statement/v9"}"#.utf8))])
                == .mixed)

        let granted = requests.map { ["request_id": $0.requestID, "outcome": "granted"] }
        await fixture.vault.script(.secretApprove, .body(try SecretFleetReaderSamples.text(["results": granted])))
        await fixture.vault.script(.consentAnswer, .body(try FlowSecretsSamples.resultText("allow.json")))
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.flowSecretsModel(for: record)
        await model.allow(record, store: store, computer: "Studio", now: SecretSessionFixture.issuedAt)
        #expect(await fixture.vault.calls(.secretApprove).count == 1, "the flow's approval wasn't sent")
        #expect(fixture.maker.signatures == 1)
        #expect(store.localState(id: record.id) == .answeredHere)
    }
}
