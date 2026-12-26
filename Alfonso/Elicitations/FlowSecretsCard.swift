import Foundation

/// One entry a flow install asks for, read from its statement's bytes.
struct FlowSecretsCardItem: Equatable, Sendable, Identifiable {
    /// The item's place on the card, from zero.
    let index: Int
    let statement: SecretFlowStatement
    /// The request to sign: the request id and the exact statement bytes.
    let request: SecretUseRequest

    var id: Int { index }
    var requestID: String { request.requestID }
}

/// What a flow install that asks for secrets says, once every part of it has
/// been read strictly.
struct FlowSecretsCardBody: Equatable, Sendable {
    /// The installed version the grants would be held by.
    let flow: SecretFlowIdentity
    /// The vault every statement was drawn up by.
    let memberID: String
    /// For forwarded (`v2`) statements, the computer the flow is installed
    /// on, which every statement names alike; nil for local ones.
    let askingMemberID: String?
    /// The computer whose vault serves the grants, by its index into the
    /// paired computers: the one `memberID` names, where `secret.approve`
    /// goes.
    let vaultComputer: Int
    /// Every secret, in the card's order. Allow approves all of them.
    let items: [FlowSecretsCardItem]

    /// Permissions lists all flow access. Secrets lists only agent secrets.
    var needsPermissionsPage: Bool {
        items.contains { item in
            switch item.statement.entry {
            case .credential, .connect: true
            case .secret: false
            }
        }
    }
}

/// The rules and words of a flow install card that asks for secrets, as pure
/// functions of the record, so each can be tested without drawing the card.
///
/// Unlike a `secret_use` card there is nothing to choose per secret: allowing
/// installs the flow and approves every secret it listed, and refusing any of
/// them means declining the install. So the card is read as a whole, and any
/// part that fails makes the whole card unreadable, with no Allow.
enum FlowSecretsCard {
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
    static func body(_ record: ElicitationRecord, members: SecretVaultMembers) -> FlowSecretsCardBody? {
        guard record.isFlowInstallSecrets, let wire = record.flowSecrets,
              let flow = wire.identity, let entries = wire.entries,
              (1...maximumItems).contains(entries.count)
        else { return nil }
        var seen = Set<String>()
        var items: [FlowSecretsCardItem] = []
        for (index, entry) in entries.enumerated() {
            guard let requestID = entry.requestID, CrockfordULID.isCanonical(requestID),
                  seen.insert(requestID).inserted,
                  // An entry carrying a vault grant is read only by `grantsBody`.
                  !entry.members.contains(ElicitationWireKeys.flowInstallGrant),
                  let encoded = entry.statementB64URL, let bytes = Base64URL.decode(encoded),
                  let statement = try? SecretFlowStatement(bytes: bytes),
                  statement.requestID == requestID,
                  statement.flow == flow
            else { return nil }
            items.append(FlowSecretsCardItem(
                index: index, statement: statement,
                request: SecretUseRequest(
                    requestID: requestID, statement: bytes, expiresAtMillis: statement.requestExpiresAtMillis)))
        }
        // Fleet entry-only cards are answered after direct per-item approval,
        // not with a single forwarded envelope.
        guard !items.allSatisfy(\.statement.isFleetEntry), let first = items.first?.statement,
              items.allSatisfy({
                  $0.statement.memberID == first.memberID && $0.statement.askingMemberID == first.askingMemberID
              }),
              let vaultComputer = members.vaultComputer(
                  memberID: first.memberID, askingMemberID: first.askingMemberID, cardComputer: record.computer)
        else { return nil }
        return FlowSecretsCardBody(
            flow: flow, memberID: first.memberID, askingMemberID: first.askingMemberID,
            vaultComputer: vaultComputer, items: items)
    }

    /// When the card stops accepting an Allow: the earliest request expiry
    /// among its secrets. An envelope issued at or after it is refused.
    static func earliestExpiry(_ body: FlowSecretsCardBody) -> Int64? {
        body.items.map(\.statement.requestExpiresAtMillis).min()
    }

    // MARK: Words

    /// The card's heading: the flow by its signed id.
    static func heading(_ flow: SecretFlowIdentity?) -> String {
        flow.map { "Install \($0.flowID)" } ?? "Install a flow"
    }

    /// The line under the heading: which version, and on which computer.
    static func versionLine(_ flow: SecretFlowIdentity, computer: String?) -> String {
        let version = "Version \(flow.version)"
        guard let computer else { return version }
        return "\(version) on \(computer)"
    }

    /// What Allow does, said once for the whole card in place of a switch
    /// per secret.
    static let explanation =
        "Allowing installs this version of the flow and lets it use every secret listed, until it's uninstalled or its version changes. To refuse a secret, decline the install."

    static let keyAccessCoverage =
        "Approval covers all the key uses below. This version can run only after the vault allows them all."
    static let keyAccessTitle = "Key access for this version"

    /// Two entries can have the same name in a flow. Only the signed ID
    /// distinguishes the saved keys. The vault's revision stays private.
    static func secretLine(_ statement: SecretFlowStatement) -> (
        name: String, kind: String, savedKeyID: String?, provider: String?
    ) {
        switch statement.entry {
        case let .secret(secret):
            (secret.name, SecretPresentation.kindLabel(secret.kind), nil, nil)
        case let .credential(id, _, name):
            (name, "Saved key", id, nil)
        case let .connect(_, name, provider):
            (name, "Connection", nil, provider)
        }
    }

    /// Where the secret will be used, in the Secrets page's words, then the
    /// methods an API key may be used with. Both an empty prefix and `/`
    /// display as every path on the signed host.
    static func useLines(_ statement: SecretFlowStatement) -> [String] {
        useLines(statement.use)
    }

    /// The same lines for a use read from a statement or from a vault grant.
    static func useLines(_ use: SecretFlowStatement.Use) -> [String] {
        switch use {
        case let .apiKey(host, pathPrefix, location, methods):
            SecretPresentation.useLines(
                .apiKey(host: host, pathPrefix: displayPath(pathPrefix), location: location), forApproval: true)
                + [methodsLine(methods)]
        case let .siteLogin(origin):
            SecretPresentation.useLines(.siteLogin(origin: origin))
        case let .extended(scope, methods):
            SecretPresentation.useLines(.extended(scope), forApproval: true) + (methods.isEmpty ? [] : [methodsLine(methods)])
        }
    }

    static func useDetails(_ statement: SecretFlowStatement) -> [SecretScopeDetail] {
        useDetails(statement.use)
    }

    static func useDetails(_ use: SecretFlowStatement.Use) -> [SecretScopeDetail] {
        switch use {
        case let .apiKey(host, pathPrefix, location, methods):
            SecretPresentation.useDetails(
                .apiKey(host: host, pathPrefix: displayPath(pathPrefix), location: location), forApproval: true)
                + [.methods(methodsLine(methods))]
        case let .siteLogin(origin):
            SecretPresentation.useDetails(.siteLogin(origin: origin))
        case let .extended(scope, methods):
            SecretPresentation.useDetails(.extended(scope), forApproval: true)
                + (methods.isEmpty ? [] : [.methods(methodsLine(methods))])
        }
    }

    private static func displayPath(_ prefix: String) -> String? {
        prefix.isEmpty || prefix == "/" ? nil : prefix
    }

    /// "Only GET requests", "Only GET and POST requests", "Only GET, POST and
    /// PUT requests".
    static func methodsLine(_ methods: [String]) -> String {
        let listed: String
        if methods.count <= 1 {
            listed = methods.first ?? ""
        } else {
            listed = methods.dropLast().joined(separator: ", ") + " and " + (methods.last ?? "")
        }
        return "Only \(listed) requests"
    }

    /// The line for one secret after the vault answered.
    static func resultLine(_ outcome: SecretItemResult.Outcome, computer: String? = nil) -> String {
        switch outcome {
        case .granted:
            "Allowed for this version of the flow."
        case let .refused(code, refusal):
            // Read by its code, through the vault's own sentences; a code this
            // app doesn't know is still named, so one refusal can be told
            // from another.
            "Not allowed. "
                + ((refusal ?? code.map { SecretRefusal(code: $0) })?.sentence(computer: computer) ?? "The computer didn't make this grant.")
        case .unknownOutcome:
            "The computer answered in a way this app doesn't know."
        }
    }

    /// A secret the vault granted while it refused another, so the install
    /// didn't go ahead. Decline or expiry queues removal of the grant;
    /// neither confirms that the vault has removed it yet.
    static let grantedButNotInstalledLine = "Accepted by the computer, but the flow wasn't installed."

    /// The vault answered and refused at least one secret, so the install
    /// wasn't allowed. Only Decline is offered after it.
    static let notAllAllowedLine =
        "The computer didn't allow every secret, so the flow wasn't installed. You can decline the install."

    static let unreadableLine = "This install can't be read here, so it can't be allowed."
    static let unsupportedAnswerLine = "This request can't be answered on this phone."
    static let unconfirmedAnswerLine = "The approval couldn't be confirmed."

    static func connectionRefusalLine(code: String?, refusal: SecretRefusal?, computer: String? = nil) -> String {
        if (refusal?.code ?? code) == "mode_changed" { return unconfirmedAnswerLine }
        let known = refusal?.known ?? code.flatMap(SecretCode.init(rawValue:))
        return known?.sentence(computer: computer) ?? "The computer refused the request."
    }

    /// Why one envelope for all connections wasn't granted as a whole: the
    /// first connection the vault refused, or that its answer can't be read.
    static func listRefusalLine(_ results: [SecretItemResult]) -> String {
        for result in results {
            if case let .refused(code, refusal) = result.outcome { return connectionRefusalLine(code: code, refusal: refusal) }
        }
        return unconfirmedAnswerLine
    }

    /// Sends the same signed bytes to the vault again, after an answer that
    /// was lost twice.
    static let checkAgainLabel = "Check again"
    static let expiredLine = "This request has expired. The flow has to ask again."
    static let cancelledLine = SecretUseCard.cancelledLine
    static let notSentAfterAllLine = SecretUseCard.notSentAfterAllLine

    /// The sentence for a refusal Cingulate gave the card's answer, read by
    /// its code alone. Nil for a code this card has no sentence for.
    static func cardRefusalSentence(code: String?) -> String? {
        if code == "elicitation_expired" { return expiredLine }
        return SecretUseCard.cardRefusalSentence(code: code)
    }
}
