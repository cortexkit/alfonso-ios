import CoreFoundation
import CryptoKit
import Foundation

enum ManifestBindingFault: Error, Equatable {
    case notAnObject
    case missing(String)
    case unexpectedMember
    case invalid(String)
    case nonCanonical
    case expired
    case servedFieldsMismatch
}

/// Read only from the vault's exact bytes. Display fields and the signed hash
/// must describe the same request, not a separately decoded card summary.
struct ManifestBindingStatement: Equatable, Sendable {
    static let tag = "ck-manifest-binding-statement/v1"

    enum Permission: String, Sendable {
        case read, write, admin
    }

    let proposalID: String
    let agentID: String
    let appSlug: String
    let repo: String
    let manifestVersion: Int64
    let manifestSHA256: String
    let priorVersion: Int64
    let priorSHA256: String
    let installationPermissions: [String: Permission]
    let expiresAtMillis: Int64
    let statementSHA256: String

    init(bytes: Data, nowMillis: Int64) throws(ManifestBindingFault) {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { throw .notAnObject }
        try ManifestBindingReading.keys(root, [
            "v", "proposal_id", "agent_id", "app_slug", "repo", "installation_permissions",
            "manifest_version", "manifest_sha256", "prior_version", "prior_sha256", "expires_at_ms",
        ])
        guard root["v"] as? String == Self.tag else { throw .invalid("v") }
        guard let id = root["proposal_id"] as? String, CrockfordULID.isCanonical(id)
        else { throw .invalid("proposal_id") }
        proposalID = id
        agentID = try ManifestBindingReading.text(root, "agent_id", pattern: "[A-Za-z0-9_-]{1,128}")
        appSlug = try ManifestBindingReading.text(root, "app_slug", pattern: "[a-z0-9-]{1,100}")
        let repo = try ManifestBindingReading.text(root, "repo", pattern: "[A-Za-z0-9._-]{1,100}/[A-Za-z0-9._-]{1,100}")
        guard repo.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." })
        else { throw .invalid("repo") }
        self.repo = repo
        manifestVersion = try ManifestBindingReading.integer(root, "manifest_version", positive: true)
        priorVersion = try ManifestBindingReading.integer(root, "prior_version", positive: true)
        guard manifestVersion == priorVersion + 1 else { throw .invalid("manifest_version") }
        manifestSHA256 = try ManifestBindingReading.hash(root, "manifest_sha256")
        priorSHA256 = try ManifestBindingReading.hash(root, "prior_sha256")
        guard let permissions = root["installation_permissions"] as? [String: String],
              (1...64).contains(permissions.count),
              permissions.keys.allSatisfy({ $0.range(of: "\\A[a-z][a-z0-9_]{0,63}\\z", options: .regularExpression) != nil })
        else { throw .invalid("installation_permissions") }
        var readable: [String: Permission] = [:]
        for (key, value) in permissions {
            guard let permission = Permission(rawValue: value) else { throw .invalid("installation_permissions") }
            readable[key] = permission
        }
        installationPermissions = readable
        expiresAtMillis = try ManifestBindingReading.integer(root, "expires_at_ms", positive: true)
        guard SecretCanonicalJSON.encode(root) == bytes else { throw .nonCanonical }
        guard nowMillis < expiresAtMillis else { throw .expired }
        statementSHA256 = Hex.lowercase(Data(SHA256.hash(data: bytes)))
    }

    /// Cingulate's redundant fields are consistency checks, never display or
    /// signing authority. The card must refuse any disagreement before approval.
    struct ServedFields: Equatable, Sendable {
        let repo: String
        let appSlug: String
        let installationPermissions: [String: String]
        let agentID: String
        let expiresAtMillis: Int64
        let statementSHA256: String
    }

    func requireMatching(_ served: ServedFields) throws(ManifestBindingFault) {
        guard served.repo == repo, served.appSlug == appSlug, served.agentID == agentID,
              SecretCanonicalJSON.encode(served.installationPermissions) == SecretCanonicalJSON.encode(installationPermissions.mapValues(\.rawValue)),
              served.expiresAtMillis == expiresAtMillis, served.statementSHA256 == statementSHA256
        else { throw .servedFieldsMismatch }
    }
}

/// Closed shapes and JSON integers are checked before canonical encoding, so
/// booleans and floating-point numbers cannot masquerade as versions or times.
enum ManifestBindingReading {
    static func keys(_ root: [String: Any], _ expected: Set<String>) throws(ManifestBindingFault) {
        if let missing = expected.subtracting(root.keys).sorted().first { throw .missing(missing) }
        guard Set(root.keys) == expected else { throw .unexpectedMember }
    }

    static func integer(_ root: [String: Any], _ key: String, positive: Bool = false) throws(ManifestBindingFault) -> Int64 {
        guard let n = root[key] as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(n), n.int64Value >= (positive ? 1 : 0),
              n.int64Value <= 9_007_199_254_740_991
        else { throw .invalid(key) }
        return n.int64Value
    }

    static func text(_ root: [String: Any], _ key: String, pattern: String) throws(ManifestBindingFault) -> String {
        guard let text = root[key] as? String,
              text.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
        else { throw .invalid(key) }
        return text
    }

    static func hash(_ root: [String: Any], _ key: String) throws(ManifestBindingFault) -> String {
        try text(root, key, pattern: "[0-9a-f]{64}")
    }
}
