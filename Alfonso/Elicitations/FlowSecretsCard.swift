import Foundation

/// What the bell shows for an automation that asks for secrets.
struct FlowSecretsCardSummary {
    let flow: SecretFlowIdentity
    let expiresAtMs: Int64?
}

/// Reads the automation's name and deadline for the bell's row. The approval page reads the original request.
enum FlowSecretsCard {
    static let grantsFeature = "flow-install-grants"
    static let entryStatementsFeature = "flow-install-entry-statements"
    static let fleetStatementsFeature = "flow-install-fleet-statements"

    /// How many secrets a card may carry, as the vault's envelope limit.
    static let maximumItems = SecretModule.maximumEnvelopeItems

    /// The card's body, or nil when any part of it can't be read.
    ///
    /// Readable only when the card's `flow_identity` reads strictly; there are
    /// 1 to 16 entries; each entry's request id is a canonical ULID that no
    /// other entry names; each statement is strict unpadded base64url that
    /// parses as a canonical JSON flow statement (with durations `["version"]`); each
    /// statement names its entry's request id; each statement's `flow` equals
    /// the card's `flow_identity` field for field; every statement names the
    /// same vault and the same asker; and `members` matches them to the
    /// paired computers as `SecretVaultMembers.vaultComputer` requires.
    static func summary(_ record: ElicitationRecord, members: SecretVaultMembers) -> FlowSecretsCardSummary? {
        guard record.isFlowInstallSecrets, let wire = record.flowSecrets,
              let flow = wire.identity, let entries = wire.entries,
              (1...maximumItems).contains(entries.count)
        else { return nil }
        var seen = Set<String>()
        var statements: [SecretFlowStatement] = []
        for entry in entries {
            guard let requestID = entry.requestID, CrockfordULID.isCanonical(requestID),
                  seen.insert(requestID).inserted,
                  !entry.members.contains(ElicitationWireKeys.flowInstallGrant),
                  let encoded = entry.statementB64URL, let bytes = Base64URL.decode(encoded),
                  let statement = try? SecretFlowStatement(bytes: bytes),
                  statement.requestID == requestID,
                  statement.flow == flow
            else { return nil }
            statements.append(statement)
        }
        guard !statements.allSatisfy(\.isFleetEntry), let first = statements.first,
              statements.allSatisfy({
                  $0.memberID == first.memberID && $0.askingMemberID == first.askingMemberID
              }),
              members.vaultComputer(
                  memberID: first.memberID, askingMemberID: first.askingMemberID, cardComputer: record.computer) != nil
        else { return nil }
        return FlowSecretsCardSummary(flow: flow, expiresAtMs: statements.map(\.requestExpiresAtMillis).min())
    }

    // MARK: Words

    /// The card's heading: the flow by its signed id.
    static func heading(_ flow: SecretFlowIdentity?) -> String {
        String(localized: .Elicitations.flowInstall(flow: flow?.flowID))
    }
}
