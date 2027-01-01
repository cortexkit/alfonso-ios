import Foundation
import SignedKit

enum SecretCopiesRead: Equatable, Sendable {
    case check, names

    var fed: FedOperation {
        switch self {
        case .check: .secretCopiesCheck
        case .names: .secretCopies
        }
    }
}

/// A removal may ask only the vault that verified itself as home. A fleet vault is not a substitute for the main computer.
enum SecretCopiesVault {
    enum Lookup {
        case home(SecretHomeComputer)
        case retry
        case stop
    }

    static func findHome(in computers: [SecretHomeComputer], main: String?, removing: String) async -> Lookup {
        guard !computers.isEmpty else { return .stop }
        let reading = await SecretHomeProbe.read(computers)
        let mainHome = computers.first { $0.key == main }.flatMap { computer in
            computer.client.vaultMemberID.map { SecretHome.Home(computerKey: computer.key, computerName: computer.name, memberID: $0) }
        }
        let resolution = SecretHome.resolve(reports: reading.reports, dropouts: reading.dropouts,
            unoffered: reading.unoffered, pairedMemberIDs: reading.pairedMemberIDs, remembered: mainHome)
        switch resolution {
        case let .found(home, _):
            guard let computer = computers.first(where: { $0.key == home.computerKey }),
                  computer.client.computerID == computer.key else { return .stop }
            let fleet = reading.reports.contains { report in
                guard report.computerKey == computer.key, case let .answer(answer) = report.result else { return false }
                return answer.isFleetHome
            }
            if fleet, computer.key != main {
                return reading.dropouts.contains(where: { $0.computerKey == main }) ? .retry : .stop
            }
            return computer.key == removing ? .stop : .home(computer)
        case .incomplete:
            return .retry
        case .noVault:
            // Somebody may allow it while the page is open.
            return await RemotePairingVaultHold.computers(among: computers).contains { $0.key != removing } ? .retry : .stop
        case .disagreement:
            return .stop
        }
    }

    enum Answer {
        case result(Data)
        case retry
        case stop
    }

    /// `register` gives the vault this phone's keys. It names what a computer had only to a phone whose keys it holds for its pairing, and
    /// this may be the first page that needs them.
    @MainActor static func ask(_ operation: SecretCopiesRead, arguments: String, on home: SecretHomeComputer,
                               register: (any ManagementClient) async -> SecretPhoneReadiness, allowed: () -> Bool) async -> Answer {
        guard allowed() else { return .stop }
        // An older vault must not get either request. A failed catalog read is not proof of absence.
        let operations: [SecretCopiesRead] = operation == .check ? [.check, .names] : [.names]
        for read in operations {
            guard let offered = await home.client.listsOperation(read.fed.rawValue) else { return .retry }
            guard offered, allowed(), !Task.isCancelled else { return .stop }
        }
        do {
            var answer = try await home.client.secretCopies(operation, arguments: arguments)
            if SecretRefusal(reply: answer)?.known == .phoneNotRegistered {
                switch await register(home.client) {
                case .ready: break
                case .notRegistered(.transport): return .retry
                case .notRegistered, .keyConflict, .cannotHoldKeys: return .stop
                }
                guard allowed(), !Task.isCancelled else { return .stop }
                answer = try await home.client.secretCopies(operation, arguments: arguments)
            }
            return RemovalRules.copiesAgain(answer) ? .retry : .result(answer)
        } catch {
            if case .transport = error { return .retry }
            return .stop
        }
    }
}
