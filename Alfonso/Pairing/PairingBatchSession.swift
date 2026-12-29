import Foundation
import SubcFed

/// A watch and its answers stay on the same verified session and rendezvous socket.
struct PairingBatchWatch: Sendable {
    let listen: @Sendable (@escaping @Sendable (PairingBatchSnapshot) async -> Void) async -> Bool
    let cancel: @Sendable () async -> Void
    let accept: @Sendable (String) async throws -> Void
    let decline: @Sendable (String) async throws -> Void
    let finish: @Sendable (String) async -> PairingBatchSnapshot
}

struct PairingBatchSession: Sendable {
    let id: String
    let open: @Sendable () async throws -> PairingBatchWatch
}

struct PairingBatchPeer: Sendable {
    let id: ObjectIdentifier
    let name: String
    let changes: @Sendable () async -> AsyncStream<Void>
    let session: @Sendable () async -> PairingBatchSession?
}

extension PairingBatchPeer {
    @MainActor init(_ entry: AppEnvironment.ComputerClient) {
        let client = entry.client
        let name = entry.computer.name
        id = ObjectIdentifier(client)
        self.name = name
        changes = { await client.reachabilityChanges(includeSessionReplacements: true) }
        session = { await client.pairingBatchSession(confirmer: name) }
    }
}

extension FedManagementClient {
    nonisolated func pairingBatchSession(confirmer name: String) async -> PairingBatchSession? {
        guard let (id, fed) = await installedPairingSession() else { return nil }
        return PairingBatchSession(id: id) { [link] in
            let account = FedSettings.load()
            guard !RemotePairingScope.accountID(account: account).isEmpty else { throw FedRemotePairingError.unavailable }
            let socket = try await FedManagementClient.pairingRendezvous(account: account, link: link)
            let watch = try await fed.pairingOffers(rendezvous: socket)
            return PairingBatchWatch(listen: { receive in
                var received = false
                for await snapshot in watch {
                    received = true
                    await receive(PairingBatchSnapshot(snapshot, confirmer: name))
                }
                return received
            }, cancel: {
                await watch.cancel()
            }, accept: { id in
                try await fed.acceptPairingOffer(id, rendezvous: socket)
            }, decline: { id in
                try await fed.declinePairingOffer(id)
            }, finish: { id in
                PairingBatchSnapshot(await fed.finishPairingBatch(id), confirmer: name)
            })
        }
    }
}
