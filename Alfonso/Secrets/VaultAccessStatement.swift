import CryptoKit
import Foundation

/// Keep the vault's original signed facts, including their spelling. A parsed
/// field is suitable for display only after the whole statement validates.
struct VaultAccessStatement: Equatable, Sendable {
    static let tag = "ck-vault-access-statement/v1"

    enum Kind: String, Sendable { case enroll, grant }
    enum Invalid: Error { case statement }

    struct Grant: Equatable, Sendable {
        enum SelectorKind: String, Sendable { case exact, category }
        enum Operation: String, Sendable { case read, list }

        let selectorKind: SelectorKind
        let selector: String
        let operation: Operation

        init(_ value: Any, principal: String) throws(Invalid) {
            guard let object = value as? [String: Any],
                  Set(object.keys) == ["selector_kind", "selector", "operation"],
                  let kind = (object["selector_kind"] as? String).flatMap(SelectorKind.init),
                  let operation = (object["operation"] as? String).flatMap(Operation.init),
                  let selector = object["selector"] as? String, !selector.isEmpty
            else { throw .statement }
            switch kind {
            case .category:
                guard VaultAccessStatement.validName(selector) else { throw .statement }
            case .exact:
                guard Self.admitsExact(selector, principal: principal, operation: operation) else { throw .statement }
            }
            selectorKind = kind
            self.selector = selector
            self.operation = operation
        }

        /// The vault reserves these credential namespaces even for selectors
        /// with unusual suffixes. Match their literal UTF-8 prefixes.
        private static func admitsExact(_ selector: String, principal: String, operation: Operation) -> Bool {
            func hasPrefix(_ prefix: String) -> Bool { selector.utf8.starts(with: prefix.utf8) }
            if hasPrefix("opaque:github-app-webhook:")
                || (hasPrefix("kem:secret-deposit:") && !selector.utf8.contains(0x7c)) { return false }
            let bus = ["signing:bus-leaf:", "signing:bus-hub-operator:", "signing:bus-hub-account:",
                       "signing:bus-federation-account:", "signing:bus-hub-tls:"]
            if bus.contains(where: hasPrefix) { return principal == "reserved:ckbus" && operation == .read }
            if hasPrefix("signing:fleet-record:") && principal == "reserved:entorhinal" { return operation == .read }
            if ["kem:vault-transfer:", "kem:fleet-epoch-wrap:", "signing:fleet-record:", "kem:bus-seal:"].contains(where: hasPrefix) {
                return principal == "reserved:callosum" && operation == .read
            }
            return true
        }
    }

    let bytes: Data
    let statementSHA256: String
    let requestID: String
    let computer: String?
    let opSHA256: String
    let kind: Kind
    let principal: String
    let proposedName: String?
    let finalName: String?
    let displayName: String?
    let grants: [Grant]
    let issuedAtMillis: Int64
    let expiresAtMillis: Int64

    init(bytes: Data) throws(Invalid) {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              object["v"] as? String == Self.tag,
              let requestID = try? ManifestBindingReading.hash(object, "request_id"),
              let opSHA256 = try? ManifestBindingReading.hash(object, "op_sha256"),
              let kind = (object["kind"] as? String).flatMap(Kind.init),
              let principal = object["principal"] as? String,
              let grants = object["grants"] as? [Any], grants.count <= 4,
              let issued = try? ManifestBindingReading.integer(object, "issued_at_ms"),
              let expiry = try? ManifestBindingReading.integer(object, "expires_at_ms"),
              expiry == issued + 3_600_000
        else { throw .statement }
        var keys: Set<String> = ["v", "request_id", "op_sha256", "kind", "principal", "grants", "issued_at_ms", "expires_at_ms"]
        if object["computer"] != nil {
            guard let computer = object["computer"] as? String, SecretRules.isMemberID(computer) else { throw .statement }
            self.computer = computer
            keys.insert("computer")
        } else { computer = nil }
        switch kind {
        case .enroll:
            keys.formUnion(["proposed_name", "final_name"])
            guard let proposed = object["proposed_name"] as? String, Self.validName(proposed),
                  let final = object["final_name"] as? String, Self.validName(final),
                  principal == "enrolled:" + final
            else { throw .statement }
            proposedName = proposed
            finalName = final
            if object["display_name"] != nil {
                guard let name = object["display_name"] as? String, Self.validDisplayName(name) else { throw .statement }
                keys.insert("display_name")
                displayName = name
            } else { displayName = nil }
        case .grant:
            guard grants.count == 1, Self.validPrincipal(principal) else { throw .statement }
            proposedName = nil
            finalName = nil
            displayName = nil
        }
        guard Set(object.keys) == keys, SecretCanonicalJSON.encode(object) == bytes else { throw .statement }
        var decodedGrants: [Grant] = []
        for grant in grants { decodedGrants.append(try Grant(grant, principal: principal)) }
        self.bytes = bytes
        statementSHA256 = Hex.lowercase(Data(SHA256.hash(data: bytes)))
        self.requestID = requestID
        self.opSHA256 = opSHA256
        self.kind = kind
        self.principal = principal
        self.grants = decodedGrants
        issuedAtMillis = issued
        expiresAtMillis = expiry
    }

    private static func validName(_ name: String) -> Bool {
        name.range(of: "\\A[a-z][a-z0-9-]{1,31}\\z", options: .regularExpression) != nil
    }

    private static func validPrincipal(_ principal: String) -> Bool {
        if principal.utf8.starts(with: "enrolled:".utf8) {
            return validName(String(decoding: principal.utf8.dropFirst("enrolled:".utf8.count), as: UTF8.self))
        }
        return principal.utf8.starts(with: "reserved:".utf8)
            && principal.utf8.count > "reserved:".utf8.count && !principal.utf8.contains(0x7c)
    }

    private static func validDisplayName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...40).contains(scalars.count),
              scalars.first?.properties.isWhitespace == false, scalars.last?.properties.isWhitespace == false
        else { return false }
        return scalars.allSatisfy {
            guard !$0.properties.isDefaultIgnorableCodePoint, $0.properties.generalCategory != .format else { return false }
            return switch $0.value {
            case 0...0x1f, 0x7f...0x9f, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff: false
            default: true
            }
        }
    }
}
