import Foundation

extension AppEnvironment {
    /// Reads the already-installed sessions, without dialing or making a call
    /// to a computer. Each result stays attached to the computer that owns it.
    func computerConnectionSnapshots() async -> [String: ComputerConnectionSnapshot] {
        let clients = computerClients
        var snapshots: [String: ComputerConnectionSnapshot] = [:]
        for item in clients {
            let snapshot = await item.client.connectionSnapshot()
            guard computerClients.contains(where: { $0.computer.id == item.computer.id && $0.client === item.client })
            else { continue }
            snapshots[item.computer.id] = snapshot
        }
        return snapshots
    }
}
