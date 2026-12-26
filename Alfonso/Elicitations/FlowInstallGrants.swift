import Foundation
import SignedKit

/// One secret a flow install asks for, read from the vault's prepared grant.
struct FlowGrantsCardItem: Equatable, Sendable, Identifiable {
    /// The item's place on the card, from zero.
    let index: Int
    let requestID: String
    /// The grant that Approve signs, as SignedKit reads it.
    let permission: SignedPermission
    /// The secret's name: the grant's secret subject.
    let secretName: String
    /// The secret's kind as the vault names it (`agent_api_key` or
    /// `site_login`), taken from the kind of place the grant sends it to.
    let secretKind: String
    /// Where the secret may be used, in the same form a flow statement's
    /// use takes, so the card says it in the same words.
    let use: SecretFlowStatement.Use

    var id: Int { index }
}

/// A grants-form install card, with prepared grants and any connection
/// statements that still need a separate approval from the vault.
struct FlowGrantsCardBody: Equatable, Sendable {
    /// The installed version every grant is held by.
    let flow: SecretFlowIdentity
    /// The machine id of the computer that filed the card, which every
    /// grant's holder names and every grant record lists. A card with only
    /// connection entries is bound to the vault member instead.
    let machineID: String?
    /// Every secret, in the card's order. Approve signs every grant.
    let items: [FlowGrantsCardItem]
    let connections: [FlowSecretsCardItem]

    /// Whether Approve signs several things at once: every record, and one
    /// envelope for all connections together. A card without a record isn't
    /// answered with a signature; the vault alone approves its connections.
    var signsList: Bool { !items.isEmpty && items.count + (connections.isEmpty ? 0 : 1) > 1 }

    /// What that one signature covers. `envelope` is the vault's, on a card
    /// that also has connections.
    func signatureList(envelope: Data?) -> SignatureList? {
        guard signsList, (envelope == nil) == connections.isEmpty else { return nil }
        return SignatureList(items.map(\.permission.served.record) + (envelope.map { [$0] } ?? []))
    }
}

extension FlowSecretsCard {
    /// The client feature that lets this phone read and answer flow install
    /// cards whose entries are the vault's prepared grants. Without it
    /// Cingulate leaves such cards out of list and watch, answers get with
    /// `elicitation_not_found`, and refuses even a decline.
    static let grantsFeature = "flow-install-grants"
    static let entryStatementsFeature = "flow-install-entry-statements"
    static let fleetStatementsFeature = "flow-install-fleet-statements"
    private static let grantEntryMembers: Set<String> = ["request_id", ElicitationWireKeys.flowInstallGrant]
    private static let connectionEntryMembers: Set<String> = ["request_id", "statement_b64url"]

    /// The permissions on an automation's card, by the id of the entry that
    /// asks for each. SignedKit reads the card as a whole, and refuses one
    /// where a permission isn't the vault's own for one use of one thing by
    /// this automation, or where two entries ask for the same. Such a card has
    /// none here. The words and rows that the computer has drawn beside the
    /// signed bytes are never compared, because the page shows none of them.
    /// `vault` is as in `SignedCardReader.read`.
    static func permissions(_ card: [String: Any], vault: String?) -> [String: SignedCard.Permission] {
        guard let contents = SignedCardReader.read(card, vault: vault)?.contents, contents.onlyNo.isEmpty,
              case let .install(install) = contents.facts else { return [:] }
        return Dictionary(install.permissions.map { ($0.requestID, $0.permission) }) { first, _ in first }
    }

    /// Reads prepared grants and connection statements bound to this install
    /// and filing computer. No other statement kind is accepted here.
    static func grantsBody(_ record: ElicitationRecord, filingMachineID: String?,
                           filingMemberID: String? = nil) -> FlowGrantsCardBody? {
        guard record.isFlowInstallSecrets, let wire = record.flowSecrets,
              let flow = wire.identity, let entries = wire.entries,
              (1...maximumItems).contains(entries.count),
              let cardExpiry = record.expiresAtMs,
              !record.requirePresence, !record.asksForPicks, !record.inputsUnreadable,
              !record.inputSupplied, record.sealedTextInput == nil
        else { return nil }
        var items: [FlowGrantsCardItem] = []
        var connections: [FlowSecretsCardItem] = []
        var seen = Set<String>()
        for (index, entry) in entries.enumerated() {
            guard let requestID = entry.requestID, CrockfordULID.isCanonical(requestID),
                  seen.insert(requestID).inserted else { return nil }
            if entry.members == connectionEntryMembers {
                guard let filingMemberID, let encoded = entry.statementB64URL, let bytes = Base64URL.decode(encoded),
                      let statement = try? SecretFlowStatement(bytes: bytes), statement.isConnectionEntry,
                      statement.requestID == requestID, statement.flow == flow,
                      statement.memberID == filingMemberID, statement.askingMemberID == nil
                else { return nil }
                connections.append(FlowSecretsCardItem(index: index, statement: statement,
                    request: SecretUseRequest(requestID: requestID, statement: bytes, expiresAtMillis: statement.requestExpiresAtMillis)))
                continue
            }
            guard entry.members == grantEntryMembers, let permission = entry.permission, let filingMachineID,
                  let item = grantItem(permission, index: index, requestID: requestID, flow: flow, machineID: filingMachineID),
                  cardExpiry <= permission.record.deliverUntilMs
            else { return nil }
            items.append(item)
        }
        if items.isEmpty {
            guard !connections.isEmpty, connections.allSatisfy(\.statement.isFleetEntry) else { return nil }
            return FlowGrantsCardBody(flow: flow, machineID: nil, items: [], connections: connections)
        }
        return FlowGrantsCardBody(flow: flow, machineID: filingMachineID, items: items, connections: connections)
    }

    /// The card's item for one grant, or nil when it mustn't be approved from
    /// this card.
    ///
    /// The grant must replace no other one and list `machineID`, the computer
    /// that filed the card, among its computers. Its only row must be held by
    /// exactly the card's flow on that computer (flow id, install id, version,
    /// code hash and machine id), for a secret the card can show
    /// (`readableUse`), with only the published `use` action, no permission
    /// groups and no resource.
    static func grantItem(
        _ permission: SignedPermission, index: Int, requestID: String, flow: SecretFlowIdentity, machineID: String
    ) -> FlowGrantsCardItem? {
        let says = permission.says
        guard says.decision == .use, says.replaces.isEmpty, says.computers.contains(where: { $0.machineID == machineID }),
              says.rows.count == 1, let row = says.rows.first, let holder = row.holder.automation,
              holder.computer?.machineID == machineID, holder.flowID.utf8.elementsEqual(flow.flowID.utf8),
              holder.installID.utf8.elementsEqual(flow.installID.utf8), holder.version == flow.version,
              holder.codeHash == flow.codeHash,
              [.secret, .credential].contains(row.subject.kind), row.resource == nil,
              row.abilities.count == 1, row.abilities.allSatisfy(isSecretUse), let use = readableUse(row)
        else { return nil }
        return FlowGrantsCardItem(index: index, requestID: requestID, permission: permission,
                                  secretName: row.subject.name.id, secretKind: use.kind.rawValue, use: use.place)
    }

    /// The published `use` action, with its exact digest, label and effect.
    private static func isSecretUse(_ ability: SignedCard.Ability) -> Bool {
        !ability.isSet && ability.id == "use" && ability.label == "Use this secret" && ability.effect == .send
            && ability.digest == "68830269f3dbeae0fb95c89a3522b703a9dde4cfd673c99db667954f3e4f8bbe"
    }

    /// Where a grant row's secret may be used, when the card has words for
    /// it: an API key sent to one exact host and path prefix, in a place
    /// the Secrets page can describe, with the methods it may be used with;
    /// or a site login at one origin. Nil for every other destination,
    /// which leaves the card unreadable.
    private static func readableUse(_ row: SignedCard.Row) -> (kind: SecretModule.Kind, place: SecretFlowStatement.Use)? {
        switch row.subject.destination {
        case let .key(rules, location):
            guard rules.count == 1, let rule = rules.first, !rule.host.hasPrefix("*."), !row.methods.isEmpty,
                  (try? SecretLocation(wire: location)) != nil else { return nil }
            return (.agentAPIKey, .apiKey(host: rule.host, pathPrefix: rule.pathPrefix, location: location, methods: row.methods))
        case let .login(origins):
            guard origins.count == 1, let origin = origins.first, row.methods.isEmpty else { return nil }
            return (.siteLogin, .siteLogin(origin: origin))
        case .sudo, nil:
            return nil
        }
    }

    /// When the card stops accepting an Approve: the first moment any grant
    /// can no longer be delivered (its delivery deadline is inclusive) or
    /// has expired.
    static func grantsDeadline(_ body: FlowGrantsCardBody) -> Int64? {
        (body.items.map(\.permission.cutoffMs)
            + body.connections.map(\.request.expiresAtMillis)).min()
    }

    /// Why Approve can't be tapped now on a card whose entries are grants,
    /// or nil when it can.
    static func grantsAllowBlocker(_ record: ElicitationRecord, body: FlowGrantsCardBody?, nowMillis: Int64,
                                   computer: String? = nil) -> String? {
        guard record.soleOrdinaryOption(effect: .grant) != nil, let body else { return unreadableLine }
        if let deadline = grantsDeadline(body), nowMillis >= deadline { return expiredLine }
        if let expiry = record.expiresAtMs, nowMillis >= expiry { return expiredLine }
        return grantsUnavailableLine(record, body: body, computer: computer)
    }

    /// Why a card that signs several things offers no Approve at all, or nil
    /// when it may. Waiting doesn't change either reason: the vault that wrote
    /// the connections doesn't keep the key a list is signed with, or
    /// something on the computer doesn't take a list yet.
    static func grantsUnavailableLine(_ record: ElicitationRecord, body: FlowGrantsCardBody, computer: String?) -> String? {
        guard body.signsList else { return nil }
        guard body.connections.allSatisfy(\.statement.isFleetEntry) else { return unsupportedAnswerLine }
        return record.signatureList ? nil : SignatureList.updateLine(computer: computer)
    }

    /// The secret's name and kind, in the same words a statement's line uses.
    static func secretLine(_ item: FlowGrantsCardItem) -> (name: String, kind: String) {
        if item.permission.says.rows.first?.subject.kind == .credential { return (item.secretName, "Saved key") }
        return (item.secretName, SecretPresentation.kindLabel(item.secretKind))
    }
}

/// The answer that approves a flow install card whose entries are the
/// vault's grants: the card's own grant choice with one signature, over the
/// card's only record or over the list of everything it signs. A card with
/// only connections carries none, since the vault has approved them itself.
struct FlowInstallGrantsAnswer: Sendable {
    let choiceID: String
    let signature: GrantAnswerSignature?
    let connections: [SecretUseRequest]
    /// The envelope the vault granted the connections with, when the list
    /// covers it. Never sent to Approvals, which only counts its digest.
    var envelope: Data? = nil

    /// What a flow install card with grant entries is answered with, for
    /// Approve and Decline alike, as Cingulate's recorded answers show it.
    static let features = [ElicitationWireKeys.featureSecretUseApproval, FlowSecretsCard.grantsFeature]
    static let mixedFeatures = features + [FlowSecretsCard.entryStatementsFeature]
    static let fleetEntryFeatures = [ElicitationWireKeys.featureSecretUseApproval,
        FlowSecretsCard.entryStatementsFeature, FlowSecretsCard.fleetStatementsFeature]
    static let fleetMixedFeatures = mixedFeatures + [FlowSecretsCard.fleetStatementsFeature]

    /// Whether the signature covers exactly what `body` shows: nothing left
    /// out, nothing added.
    func matches(_ body: FlowGrantsCardBody) -> Bool {
        guard connections == body.connections.map(\.request) else { return false }
        return switch signature {
        case nil: body.items.isEmpty && envelope == nil
        case let .record(permission, _, _):
            !body.signsList && body.items.map(\.permission.served) == [permission.served] && envelope == nil
        case let .list(list, _, _): list == body.signatureList(envelope: envelope)
        }
    }

    var params: [String: any Sendable] {
        let clientFeatures = connections.isEmpty ? Self.features
            : signature == nil ? Self.fleetEntryFeatures : Self.fleetMixedFeatures
        let params: [String: any Sendable] = [
            ElicitationWireKeys.paramChoiceID: choiceID,
            ElicitationWireKeys.paramClientFeatures: clientFeatures,
        ]
        return params.merging(signature?.params ?? [:]) { $1 }
    }
}
