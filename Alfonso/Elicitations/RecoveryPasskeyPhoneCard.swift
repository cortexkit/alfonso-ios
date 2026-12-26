import Foundation

enum RecoveryPasskeyPhoneCard {
    static let kind = "vault_recovery_passkey"
    static let title = "Make a recovery passkey file"
    static let symbol = "key.horizontal.fill"
    static func sender(_ computer: String) -> String { "Vault on \(computer)" }

    static func computer(_ statement: RecoveryPasskeyPhoneStatement?, members: SecretVaultMembers, names: [String]) -> String? {
        guard let statement, let index = members.computer(named: statement.computer),
              names.indices.contains(index), !names[index].isEmpty else { return nil }
        return VaultAccessLiteral(value: names[index], monospaced: false).spelling(expanded: false)
    }

    static func expiry(_ millis: Int64, now: Date) -> String {
        let minutes = (Double(millis) / 1_000 - now.timeIntervalSince1970) / 60
        return minutes > 0 ? "Expires in \(Int(minutes.rounded(.up))) min" : "Expired"
    }

    static func recoveryKey(_ value: String) -> String {
        let spelling = VaultAccessLiteral(value: String(value.prefix(8))).spelling(expanded: false)
        return spelling.count > 4 ? "\(spelling.prefix(4)) \(spelling.dropFirst(4))" : spelling
    }

    static func asked(_ millis: Int64) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm"
        return format.string(from: Date(timeIntervalSince1970: Double(millis) / 1_000))
    }
}
