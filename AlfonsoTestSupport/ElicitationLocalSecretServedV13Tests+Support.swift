import Foundation
import Testing
@testable import Alfonso

enum LocalSecretServedV13Samples {
    static let folder = LocalSecretServedSamples.folder.deletingLastPathComponent()
        .appendingPathComponent("local-secret-cards-served-v1.3")
    static let ordinary = LocalSecretServedSamples.ordinary
    static let vault = ["sudo-vault", "ssh-vault"]
    static let all = ordinary + vault
    static let worker = "sudo-vault-worker"
    static let filedAt: Int64 = 1_700_000_000_000
    static let expiresAt: Int64 = 1_700_000_600_000
    static let memberID = SecretFakeVault.memberID
    static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    @MainActor static func loaded(_ name: String) async throws -> (ElicitationStore, ElicitationRecord) {
        let client = try LocalSecretServedClient(name, folder: folder, vaultMemberID: memberID, getOnly: name == worker)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_000) })
        let record = try #require(await store.loadRecord(id: "el_1"))
        return (store, record)
    }
}
