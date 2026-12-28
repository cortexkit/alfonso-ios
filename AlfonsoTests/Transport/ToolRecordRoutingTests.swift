import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A call's page reads its detail and what its view asks for from Occipital
/// through the chat's route. The route lets through only the session operations
/// it names, so a read missing from that list was reported as unavailable, and
/// a tap opened the generic sheet instead of the provider's page.
@MainActor
struct ToolRecordRoutingTests {
    @Test(arguments: [
        FedOperation.sessionToolDetail, FedOperation.sessionViewRead,
    ])
    func anOccipitalChatRoutePassesToolDisplayReads(_ operation: FedOperation) async {
        let routed = SessionRouteClient(
            base: occipitalTestReader(FixtureManagementClient()), lifetime: SessionRouteLifetime(), computerID: nil,
            allowedSessionOperations: ModuleRoutedClient.sessionReadOperations)
        #expect(await routed.isOperationAvailable(operation.rawValue))
    }

    @Test func toolDisplayReadsGoToOccipital() {
        let reads: Set<String> = [
            FedOperation.sessionToolDetail.rawValue, FedOperation.sessionViewRead.rawValue,
        ]
        #expect(reads.isSubset(of: ModuleRoutedClient.sessionReadOperations))
        #expect(reads.allSatisfy { FedManagementClient.moduleOverrides[$0] == ModuleRoutedClient.sessionReaderModule })
    }

    @Test func everyChatReadKeepsOnlyTheExplicitRequest() throws {
        let reads = ModuleRoutedClient.sessionReadOperations
        let pageReads: [FedOperation] = [.sessionTranscriptPage, .sessionChatRead, .sessionDetails, .sessionMedia,
                                         .sessionRequestContext]
        try #require(Set(pageReads.map(\.rawValue)).isSubset(of: reads))
        let target = ["session": "the-chat", "harness": "broca"]
        for operation in reads.sorted() {
            let bytes = try FedManagementClient.wireParams(target, harness: "phone", sessionID: "unrelated",
                                                          callerDirectory: "/unused", method: operation).jsonData()
            let sent = try JSONSerialization.jsonObject(with: bytes) as? [String: String]
            #expect(sent == target, "Unexpected chat fields for \(operation)")
        }
    }
}
