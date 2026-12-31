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

    private func driver(_ peer: ProofLoopbackPeer) throws -> CatalogDriver {
        let client = try FedManagementClient(
            computer: Self.studio, account: FedSettings(), dialOverride: { try await peer.openSession() },
            handshakePacer: HandshakePacer(), connectionLog: OwnProofTestsHelpers.quietLog(), isStillInAccount: { true })
        return CatalogDriver(computers: [.init(id: Self.studio.id, name: "Studio", client: client)],
                             hands: AppCatalogHands(registry: nil, keys: nil), languages: ["en"])
    }

    @Test func whatAComputerSaysIsInstalledReachesTheRulesAsItWasServed() async throws {
        let installed = try Peer.installed(4, file: "update-check.json")
        let peer = ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data())
        await peer.serve(.catalogInstalled, of: "entorhinal", reply: installed)
        let real = try driver(peer)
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
        // Each also asks the Catalog on the internet, which has no answer here. Either may learn that first.
        _ = await WatchTestSupport.eventually { rows.allSatisfy { real.package($0.key) == expected.package($0.key) } }
        for row in rows { #expect(real.package(row.key) == expected.package(row.key), "\(row.key.name)") }
    }

    /// It is connected and doesn't offer this phone the list. "Doesn't answer" would send the person looking for a broken connection.
    @Test func aComputerThatDoesNotOfferItsListIsNotCalledSilent() async throws {
        let driver = try driver(ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data()))
        defer { driver.stop() }
        driver.appears()
        try await readTestProgress("The computer was not asked") { driver.list?.notes.first?.isChecking == false }
        #expect(driver.list?.notes.map { CauseText().string($0.words) } == ["Studio doesn’t tell this iPhone what is installed."])
    }

    /// A phone that knows no account still says what its computers have. It only can't change anything there.
    @Test func aComputerIsReadWithoutAnAccountButNotChanged() async throws {
        try await withPairingPreferences {
            PairedComputerList.save([Self.studio])
            let transport = AppEnvironment.transport(account: FedSettings(), computers: [Self.studio])
            let environment = AppEnvironment(managementClient: transport.client, transportDescription: "Catalog fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore(paired: true), computerClients: transport.computers, link: transport.link,
                pairingAccount: { "" })
            let driver = environment.catalog
            defer { driver.stop() }
            let computer = try #require(driver.computer(Self.studio.id))
            #expect(computer.client === transport.computers.first?.client as AnyObject?)
            #expect(computer.lease == nil && !computer.isLive())
        }
    }
}
