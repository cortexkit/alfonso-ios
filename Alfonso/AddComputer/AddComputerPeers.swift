import Foundation

/// A computer of this phone's own list, as the question about a new one names it.
struct AddComputerPeer: Equatable, Sendable {
    /// Its key.
    let id: String
    let name: String
    /// Nil when it can't take this phone's word for a new computer. The question then says that it isn't connected with it.
    let statement: Statement?

    struct Statement: Equatable, Sendable {
        let machineID: String
        /// Under which it knows this phone.
        let pairingID: String
    }
}

/// What identifies a device in the account's signed list, beside its enrollment.
struct AddComputerMember: Equatable, Sendable {
    let deviceKey: String
    let ed25519: String
}

enum AddComputerPeers {
    /// The phone signs one text with the confirmation key that it has now, and a computer checks it with the key that it holds. So it has to be
    /// the same key, under a pairing that this phone knows of and that hasn't ended.
    static func list(_ paired: [PairedComputer], keyFingerprint: String?, settings: UserDefaults = StoresInUse.settings) -> [AddComputerPeer] {
        let pairings = ConfirmationKeyPairings.load(settings), machines = ComputerMachineIDs.load(settings)
        let ended = EndedPairings.computers(settings), changed = ComputerMachineIDs.changed(settings)
        var seen: Set<String> = []
        // The newest entry first: of two with one machine id, that one is the computer as it is now.
        return paired.reversed().compactMap { computer in
            guard !ended.contains(computer.id) else { return nil }
            var statement: AddComputerPeer.Statement?
            // Two computers with one machine id are copies of one another, and the exchange takes each id once.
            if let known = pairings[computer.id], known.keyFingerprint == keyFingerprint, let machine = machines[computer.id],
               !changed.contains(computer.id), seen.insert(machine).inserted {
                statement = .init(machineID: machine, pairingID: known.pairingID)
            }
            return AddComputerPeer(id: computer.id, name: computer.name, statement: statement)
        }.reversed()
    }
}
