import CryptoKit
import Foundation

enum ManifestBindingCard {
    static let unreadable = "This request can't be read here, so it can't be allowed."
    static let expired = "This request has expired. The Fonso has to ask again."

    struct Answer: Equatable, Sendable {
        let decision: String
        let statementSHA256: String
        let envelopeSHA256: String?

        init?(wire: Any?) {
            guard let object = wire as? [String: Any], let decision = object["decision"] as? String,
                  decision == "allow" || decision == "decline",
                  let hash = try? ManifestBindingReading.hash(object, "statement_sha256") else { return nil }
            if decision == "allow" {
                guard Set(object.keys) == ["decision", "statement_sha256", "envelope_sha256"],
                      let envelope = try? ManifestBindingReading.hash(object, "envelope_sha256") else { return nil }
                envelopeSHA256 = envelope
            } else {
                guard Set(object.keys) == ["decision", "statement_sha256"] else { return nil }
                envelopeSHA256 = nil
            }
            self.decision = decision
            statementSHA256 = hash
        }
    }

    /// Historical cards retain their signed facts for display. Live expiry is
    /// checked separately before any tap can reach signing or an answer call.
    static func read(_ card: [String: Any]) throws -> ManifestBindingStatement {
        guard let body = card["manifestBinding"] as? [String: Any],
              let encoded = body["statement_b64url"] as? String, let bytes = Base64URL.decode(encoded),
              let agent = body["agent_id"] as? String, let app = body["app_slug"] as? String,
              let repo = body["repo"] as? String,
              let permissions = body["installation_permissions"] as? [String: String],
              let hash = body["statement_sha256"] as? String
        else { throw ManifestBindingFault.servedFieldsMismatch }
        let statement = try ManifestBindingStatement(bytes: bytes, nowMillis: 0)
        let expiry = try ManifestBindingReading.integer(card, "expiresAtMs", positive: true)
        try statement.requireMatching(.init(repo: repo, appSlug: app, installationPermissions: permissions,
                                            agentID: agent, expiresAtMillis: expiry, statementSHA256: hash))
        return statement
    }

    static func heading(statement: ManifestBindingStatement?, agentName: String?) -> String {
        guard let statement else { return "Repository approval" }
        return "Let \(agentName ?? statement.agentID)'s bot work on \(statement.repo)?"
    }

    static func permissionLabel(_ key: String) -> String {
        let words = key.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func sameCard(_ returned: ElicitationRecord, _ attempted: ElicitationRecord) -> Bool {
        returned.elicitationID == attempted.elicitationID && returned.round == attempted.round
            && returned.isManifestBinding && attempted.isManifestBinding
            && returned.manifestBinding != nil
            && returned.manifestBinding?.statementSHA256 == attempted.manifestBinding?.statementSHA256
    }

    static func allowed(_ record: ElicitationRecord, envelope: Data? = nil) -> Bool {
        guard record.state == "answered", record.answeredChoiceID == "allow", let statement = record.manifestBinding,
              let answer = record.manifestBindingAnswer, answer.decision == "allow",
              answer.statementSHA256 == statement.statementSHA256 else { return false }
        return envelope.map { answer.envelopeSHA256 == Hex.lowercase(Data(SHA256.hash(data: $0))) } ?? true
    }

    static func declined(_ record: ElicitationRecord) -> Bool {
        record.state == "answered" && record.answeredChoiceID == "decline"
            && record.manifestBindingAnswer?.decision == "decline"
            && record.manifestBinding != nil
            && record.manifestBindingAnswer?.statementSHA256 == record.manifestBinding?.statementSHA256
    }

    @MainActor static func agent(_ id: String?, directory: AgentCreatureDirectory) -> AgentCreatureDirectory.Entry? {
        guard let id else { return nil }
        let entries = directory.entries.values.filter { $0.agentID == id }
        guard Set(entries.map(\.name)).count == 1, let entry = entries.first,
              !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return entry
    }

    static func envelopeMatches(_ bytes: Data, statement: ManifestBindingStatement) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(object.keys) == ["v", "proposal_id", "statement_sha256", "decision", "device_fingerprint", "issued_at_ms"],
              SecretCanonicalJSON.encode(object) == bytes,
              object["v"] as? String == ManifestBindingApproval.envelopeTag,
              object["decision"] as? String == "allow",
              object["proposal_id"] as? String == statement.proposalID,
              object["statement_sha256"] as? String == statement.statementSHA256,
              let fingerprint = object["device_fingerprint"] as? String,
              fingerprint.range(of: "\\A[0-9a-f]{32}\\z", options: .regularExpression) != nil,
              (try? ManifestBindingReading.integer(object, "issued_at_ms", positive: false)) != nil else { return false }
        return true
    }
}
