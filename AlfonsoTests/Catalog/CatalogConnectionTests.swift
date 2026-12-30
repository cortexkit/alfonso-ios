import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// The Catalog over the app's own connection to a computer. The other tests hand the recorded answers to the rules directly, and wouldn't see what
/// happens to them on the way.
@MainActor @Suite(.serialized) struct CatalogConnectionTests {
    private typealias Peer = PretendCatalog
    private static let studio = PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "Studio")

    @Test func whatAComputerSaysIsInstalledReachesTheRulesAsItWasServed() async throws {
        let installed = try Peer.installed(4, file: "update-check.json")
        let peer = ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data())
        await peer.serve(.catalogInstalled, of: "entorhinal", reply: installed)
        let client = try FedManagementClient(
            computer: Self.studio, account: FedSettings(), dialOverride: { try await peer.openSession() },
            handshakePacer: HandshakePacer(), connectionLog: OwnProofTestsHelpers.quietLog(), isStillInAccount: { true })
        let real = CatalogDriver(computers: [.init(id: Self.studio.id, name: "Studio", client: client)],
                                 hands: AppCatalogHands(registry: nil, keys: nil), languages: ["en"])
        defer { real.stop() }
        real.appears()
        try await readTestProgress("The computer's answer did not reach the Catalog") { real.list?.rows.isEmpty == false }

        let given = try Peer(fetch: { _ in .noAnswer }, read: { ask, _ in ask.operation == .installed ? .answer(body: installed) : .noAnswer })
        let quiet = Peer.Computer(reviews: false)
        let expected = CatalogDriver(computers: [.init(id: Self.studio.id, name: "Studio", client: quiet)], hands: given, languages: ["en"])
        defer { expected.stop() }
        expected.appears()
        try await readTestProgress { expected.list?.rows.isEmpty == false }
        let rows = try #require(real.list?.rows)
        #expect(rows == expected.list?.rows)
        for row in rows { #expect(real.package(row.key) == expected.package(row.key), "\(row.key.name)") }
    }
}
