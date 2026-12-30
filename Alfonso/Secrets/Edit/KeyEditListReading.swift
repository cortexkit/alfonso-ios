import SignedKit

/// A fresh reading of one vault's list, never the older list left on screen after a failure.
enum KeyEditListReading {
    case listed([SecretListEntry], rulePorts: Bool)
    case unavailable

    func event(for name: String, id: UInt64) -> KeyEditRules.Event {
        switch self {
        case .unavailable: return .read(id: id, reading: .unavailable, rulePorts: false)
        case let .listed(rows, ports):
            // A name in program_secrets isn't an editable row, even if it matches the name that was open.
            let body = rows.first { $0.name == name && $0.vaultRow != nil }?.vaultRow
            let reading: KeyEditRules.Reading = body.map { .row(body: $0) } ?? .gone
            return .read(id: id, reading: reading, rulePorts: ports)
        }
    }
}
