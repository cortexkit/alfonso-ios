/// Whether this phone is currently paired with a computer. The RootView gate
/// reads it on launch to choose the first-run flow or the home screen.
protocol PairingStateStore: Sendable {
    func isPaired() async -> Bool
    func setPaired(_ paired: Bool) async
}

// MARK: - Dev-provisioned trust

/// Reports the phone as paired when the computer list holds a computer with a
/// whole pinned key. Pairing saves the computer to that trusted list.
struct DevProvisionedPairingStateStore: PairingStateStore {
    func isPaired() async -> Bool {
        PairedComputerList.primary(of: PairedComputerList.load()) != nil
    }

    /// Records nothing: the saved computer is the record, and unpairing means
    /// removing the saved computers.
    func setPaired(_ paired: Bool) async {}
}

// MARK: - Fixture

/// In-memory paired flag for UI development and tests. Defaults to unpaired so
/// the first-run flow shows on launch; nothing is persisted.
actor InMemoryPairingStateStore: PairingStateStore {
    private var paired: Bool

    init(paired: Bool = false) {
        self.paired = paired
    }

    func isPaired() async -> Bool { paired }
    func setPaired(_ paired: Bool) async { self.paired = paired }
}
