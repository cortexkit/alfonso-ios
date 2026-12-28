import CryptoKit
import Testing
import UIKit
@testable import Alfonso

actor ProjectFolderPeer: ManagementCatalogSource {
    nonisolated let folders: FolderApprovalDispatchClient
    nonisolated let watch = ScriptedWatch()
    private let projectID: String
    private(set) var watchCount = 0
    private(set) var answers: [[String: String]] = []

    init(folders: FolderApprovalDispatchClient, projectID: String) {
        self.folders = folders
        self.projectID = projectID
    }

    nonisolated func presenceComputer(key: String) -> OperatorPresenceService.Computer {
        .init(id: key, name: "Studio", identity: ObjectIdentifier(self), client: self, availability: { .offered },
              changes: { AsyncStream { _ in } }, openWatch: { await self.openWatch() },
              liveSession: { self.folders.session.current })
    }

    private func openWatch() -> OperatorPresenceSubscription {
        watchCount += 1
        return OperatorPresenceSubscription(watch: watch, session: folders.session.current, includesShared: false)
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        // The Kind and Memory pack view does not subscribe to session replacements.
        guard includeSessionReplacements else { return AsyncStream { $0.finish() } }
        return await folders.reachabilityChanges(includeSessionReplacements: includeSessionReplacements,
                                                  includeCatalogChanges: includeCatalogChanges)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.projectSetDomain, .projectPackChangePreview, .projectClearPack].contains { $0.rawValue == method }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .projectKinds:
            return catalogData(["kinds": [["domain": "writing", "title": "Writing"]]])
        case .projectGetDomain:
            #expect(params["project_id"] as? String == projectID)
            return catalogData(["projectId": projectID, "domain": "writing"])
        case .projectGetPack:
            #expect(params["project_id"] as? String == projectID)
            return catalogData(["projectId": projectID, "state": "set", "pack": ["name": "@fixture/writing", "version": "1.0.0"],
                                "local": true, "status": ["state": "available", "blocked": false]])
        case .catalogInstalled:
            return catalogData(["packages": []])
        default:
            return try await folders.call(method: method, params: params)
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await folders.callTracked(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if method == FedOperation.presenceAnswer.rawValue {
            try #require(dispatchAllowed?() == true)
            answers.append(params.compactMapValues { $0 as? String })
            return ManagementTrackedReply(body: Data("{}".utf8), effect: nil)
        }
        return try await folders.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await folders.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }
}
