import Foundation

/// A running demo: invented computers, and everything the pages need around
/// them. It has its own stores, so nothing a person does in it is kept, and
/// nothing the phone keeps shows up in it.
///
/// Its stores are in use from the moment it is made until it ends. Whoever
/// makes one has taken down the pages that use the app's own.
@MainActor
final class DemoSession {
    /// The world that ships with the app, or nil in a build without one.
    static let shippedWorld: URL? = {
        let folder = Bundle.main.bundleURL.appendingPathComponent("demo-world/alfonso", isDirectory: true)
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.json").path) ? folder : nil
    }()

    let environment: AppEnvironment
    /// Alerts belong to the app itself, so a tapped one never comes here.
    let pushReport = PushRegistrationReport()
    let stores: AppStores
    let folder: DemoFolder
    private let former: AppStores
    private let computers: [DemoComputer]
    private var hasEnded = false

    /// The world has at least one computer.
    init(world: DemoWorld, folder: DemoFolder = DemoFolder()) {
        let computers = world.computers.map { DemoComputer(world: world, computer: $0) }
        self.computers = computers
        self.folder = folder
        former = .current
        stores = AppStores(temporaryFolder: folder.url, reachesOutside: false)
        // Before the environment, which takes its stores from those in use.
        AppStores.use(stores)
        environment = AppEnvironment(
            managementClient: computers[0], transportDescription: String(localized: .Pairing.lineConnectedHere),
            enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true),
            computerClients: zip(world.computers, computers).map { computer, client in
                .init(computer: PairedComputer(peerPublicKeyHex: computer.key, name: computer.name), client: client)
            },
            askDrafts: .standard, diagnosticsVisibility: DiagnosticsVisibility(build: .release),
            pages: .served(by: world.computers.reduce(into: []) { $0.formUnion(world.operations(of: $1.id)) }),
            pushBridge: LiveUpdateBridge(), pairingAccount: { "" })
        environment.startQueues(takesShares: false)
    }

    /// The pages have to be taken down first.
    func end() {
        guard !hasEnded else { return }
        hasEnded = true
        environment.retire()
        AppStores.use(former)
        for computer in computers { Task { await computer.stop() } }
        folder.remove()
    }

}
