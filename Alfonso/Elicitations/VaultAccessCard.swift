import Foundation

enum VaultAccessCard {
    static let kind = "vault_access"
    static let feature = "vault-access-approval"

    static func statementBytes(from card: [String: Any]) -> Data? {
        guard let body = card["vaultAccess"] as? [String: Any], Set(body.keys) == ["statement_b64url"],
              let encoded = body["statement_b64url"] as? String else { return nil }
        return Base64URL.decode(encoded)
    }

    static func read(_ card: [String: Any]) throws -> VaultAccessStatement {
        guard let bytes = statementBytes(from: card) else { throw VaultAccessStatement.Invalid.statement }
        let statement = try VaultAccessStatement(bytes: bytes)
        guard try StatementReading.integer(card, "expiresAtMs") == statement.expiresAtMillis
        else { throw VaultAccessStatement.Invalid.statement }
        return statement
    }
}
