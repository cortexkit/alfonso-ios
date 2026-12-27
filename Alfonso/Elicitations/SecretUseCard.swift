import Foundation
import UIKit

/// One item of a `secret_use` card, read from its statement's bytes.
///
/// The card shows only what the statement says: the statement is what the
/// vault stored and what the envelope's hash binds, while the record's title,
/// prompt and facts are Cingulate's own words around it.
struct SecretUseCardItem: Equatable, Sendable {
    /// Keep a place for unreadable items so the bell can count them without naming them.
    let readable: Readable?

    struct Readable: Equatable, Sendable {
        let statement: SecretUseStatement
        /// The computer whose vault serves the grant, by its index into the
        /// paired computers: the one `member_id` names. For a local
        /// statement it is the card's own computer; for a forwarded one,
        /// the home.
        let vaultComputer: Int
    }

    var statement: SecretUseStatement? { readable?.statement }
}

/// Who asked, as the card names them: by the statement's signed `agent_id`,
/// looked up in this phone's own agent list.
struct SecretUseAgent: Equatable {
    enum Identity: Equatable {
        /// One of the person's agents, by its name on this phone.
        case known(name: String)
        /// An id this phone's agent list doesn't have, shown as it is.
        case unknown(id: String)
        /// The statement names no agent (`agent_id` is null).
        case unnamed
        case workerWithoutAgent
    }

    let identity: Identity
    /// Worker scopes name their head agent without making the head the asker.
    let isWorker: Bool
    let creature: UIImage?
    let tint: CreatureTint
    /// Set when Cingulate's subject line names a different agent from the one
    /// the statement names, worded for the card.
    let mismatchWarning: String?

    static func == (lhs: SecretUseAgent, rhs: SecretUseAgent) -> Bool {
        lhs.identity == rhs.identity && lhs.isWorker == rhs.isWorker
            && lhs.creature === rhs.creature && lhs.tint == rhs.tint
            && lhs.mismatchWarning == rhs.mismatchWarning
    }

    /// The line naming the agent.
    var title: String {
        switch identity {
        case let .known(name): isWorker ? String(localized: .Elicitations.workerOf(name: name)) : name
        case let .unknown(id): isWorker ? String(localized: .Elicitations.workerOf(name: nil)) : id
        case .unnamed: String(localized: .Elicitations.noFonsoNamed)
        case .workerWithoutAgent: String(localized: .Elicitations.askerWorker)
        }
    }

    /// The line above the card, when it's the agent who asks.
    var asksTitle: String {
        guard isWorker else { return String(localized: .Elicitations.whoAsks(name: title)) }
        if case let .known(name) = identity { return String(localized: .Elicitations.workerAsks(name: name)) }
        return String(localized: .Elicitations.workerAsks(name: nil))
    }

    /// A second line for an agent the card can't name from the agent list.
    var note: String? {
        if case .unknown = identity { return String(localized: .Elicitations.askerNotYours) }
        return nil
    }

    /// The face the card draws beside the name.
    var asker: AskAsker { AskAsker(title: title, creature: creature, tint: tint) }
}

/// The rules and words of a `secret_use` card, as pure functions of the record,
/// so each can be tested without drawing the card.
enum SecretUseCard {
    /// How many items a card may carry, as the vault's envelope limit.
    static let maximumItems = SecretModule.maximumEnvelopeItems

    /// The coverages this app can put into words. A statement with any other
    /// coverage is shown as unreadable, since the person couldn't tell what
    /// they were allowing.
    static let knownCoverages: Set<String> = ["scope", "agent_and_workers"]

    /// The card's items, each read strictly from its statement bytes.
    ///
    /// An item is readable only when its request id is a canonical ULID, its
    /// statement is strict unpadded base64url, the statement parses as a
    /// `ck-secret-use-statement/v1` to `/v4`, or a local-use version, in exact JCS form with its exact
    /// key set, the statement names the same request id, its coverage is one
    /// this app can describe, it offers at least one duration, and `members`
    /// matches its `member_id` (and a forwarded request's `asking_member_id`) to the paired
    /// computers as `SecretVaultMembers.vaultComputer` requires. A second
    /// item naming a request already on the card is unreadable too: the
    /// vault refuses an envelope that names one request twice. One envelope
    /// goes to one vault, so when the readable items name more than one
    /// vault, none of them is readable. Nor is any item when the card's
    /// statements name more than one asker, a local statement beside a
    /// forwarded one included: Cingulate refuses to file such a card, so one
    /// that arrives can't be the vault's. Nor, finally, is any item when the
    /// card's statements mix fleet and forwarded modes: the vault refuses
    /// that envelope (`mixed_mode`) whichever key signs it, so the phone never
    /// asks for a device check to sign it.
    static func items(_ record: ElicitationRecord, members: SecretVaultMembers) -> [SecretUseCardItem] {
        var seen = Set<String>()
        let wires = record.secretUseItems ?? []
        let items = wires.map { wire in
            SecretUseCardItem(readable: read(wire, seen: &seen, members: members, cardComputer: record.computer))
        }
        let statements = wires.compactMap { wire in
            wire.statementB64URL.flatMap(Base64URL.decode).flatMap { try? SecretUseStatement(bytes: $0) }
        }
        let askers = Set(statements.map(\.askingMemberID))
        guard askers.count <= 1, Set(statements.map(\.isFleet)).count <= 1,
              Set(items.compactMap(\.readable?.vaultComputer)).count <= 1 else {
            return items.map { _ in SecretUseCardItem(readable: nil) }
        }
        return items
    }

    private static func read(
        _ wire: ElicitationRecord.SecretUseWireItem, seen: inout Set<String>, members: SecretVaultMembers,
        cardComputer: Int
    ) -> SecretUseCardItem.Readable? {
        guard let requestID = wire.requestID, CrockfordULID.isCanonical(requestID),
              let encoded = wire.statementB64URL, let bytes = Base64URL.decode(encoded),
              let statement = try? SecretUseStatement(bytes: bytes),
              statement.requestID == requestID,
              knownCoverages.contains(statement.coverage),
              !statement.durations.isEmpty,
              let vaultComputer = members.vaultComputer(
                  memberID: statement.memberID, askingMemberID: statement.askingMemberID, cardComputer: cardComputer),
              seen.insert(requestID).inserted
        else { return nil }
        return SecretUseCardItem.Readable(statement: statement, vaultComputer: vaultComputer)
    }

    /// When the card stops accepting an answer: the earliest request expiry
    /// among its readable items, which is also the card's own expiry.
    static func earliestExpiry(_ items: [SecretUseCardItem]) -> Int64? {
        items.compactMap { $0.statement?.requestExpiresAtMillis }.min()
    }

    /// Older requests can name the requester through the scope the computer assigned, without an agent ID.
    static func isUnattributedFleetRequest(_ statement: SecretUseStatement) -> Bool {
        statement.isFleet && statement.agentID == nil
    }

    /// Unreadable items can't establish that every request is an unattributed fleet request.
    static func hasOnlyUnattributedRequests(_ items: [SecretUseCardItem]) -> Bool {
        !items.isEmpty && items.allSatisfy { item in
            item.statement.map(isUnattributedFleetRequest) == true
        }
    }

    // MARK: Who asked

    /// Resolves a vault-named agent using the same phone directory for grants
    /// and approval cards. Scope refs identify execution scopes, not agents.
    static func agent(
        agentID: String?, isWorker: Bool = false, mismatchWarning warning: String? = nil,
        lookup: (String) -> AgentCreatureDirectory.Entry?
    ) -> SecretUseAgent {
        guard let agentID else {
            return SecretUseAgent(
                identity: .unnamed, isWorker: isWorker, creature: nil, tint: .neutral, mismatchWarning: warning)
        }
        guard let entry = lookup(agentID) else {
            return SecretUseAgent(
                identity: .unknown(id: agentID), isWorker: isWorker,
                creature: nil, tint: .neutral, mismatchWarning: warning)
        }
        return SecretUseAgent(
            identity: .known(name: entry.name), isWorker: isWorker, creature: entry.creature, tint: entry.tint,
            mismatchWarning: warning)
    }

    /// The face and title for the approval page's top bar: the agent every
    /// readable item names, when this phone knows it, else a plain line.
    static func asker(
        _ record: ElicitationRecord, members: SecretVaultMembers, lookup: (String) -> AgentCreatureDirectory.Entry?
    ) -> AskAsker {
        let items = items(record, members: members)
        if workerLine(record, items: items) != nil, let id = record.subject.agentID {
            let entry = lookup(id), name = entry?.name ?? "\(record.subject.label) ‹\(id)›"
            return AskAsker(title: String(localized: .Elicitations.whoAsks(name: name)), creature: entry?.creature, tint: entry?.tint ?? .neutral)
        }
        if hasOnlyUnattributedRequests(items) {
            let title = record.requesterName.map { String(localized: .Elicitations.whoAsks(name: $0)) } ?? String(localized: .Elicitations.approvalNeeded)
            return AskAsker(title: title, creature: nil, tint: .neutral)
        }
        let statements = items.compactMap(\.statement)
        if let id = statements.first?.agentID, statements.allSatisfy({ $0.agentID == id }) {
            let worker = statements.allSatisfy { $0.scope.kind == "worker" }
            let head = statements.allSatisfy { $0.scope.kind == "head" }
            if worker || (head && !id.isEmpty && lookup(id) != nil) {
                let agent = agent(agentID: id, isWorker: worker, lookup: lookup)
                return AskAsker(title: agent.asksTitle, creature: agent.creature, tint: agent.tint)
            }
        }
        return AskAsker(title: String(localized: .Elicitations.whoAFonsoAsks), creature: nil, tint: .neutral)
    }

    static func workerLine(_ record: ElicitationRecord, items: [SecretUseCardItem]) -> String? {
        guard items.count == 1, let statement = items.first?.statement, isLocalWorker(statement) else { return nil }
        return ElicitationCardPresentation.workerLine(record.subject)
    }

    private static func isLocalWorker(_ statement: SecretUseStatement) -> Bool {
        statement.localUse != nil && !statement.isFleet && statement.scope.kind == "worker"
    }

    // MARK: Words

    /// The card's heading.
    static func heading(itemCount: Int) -> String {
        String(localized: .Elicitations.wantsToUseSecrets(count: max(1, itemCount)))
    }

    /// The heading for one saved login. The browser asks nothing more before the
    /// Fonso presses the page's sign-in button, so this says what a yes means.
    static func signInHeading(name: String, origins: [String]) -> String {
        guard origins.count == 1, let origin = origins.first else { return String(localized: .Elicitations.wantsLoginSeveral(name: name)) }
        // Anything but https on its usual port stays in sight.
        var site = origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
        if site != origin, site.hasSuffix(":443") { site = String(site.dropLast(":443".count)) }
        return String(localized: .Elicitations.wantsLogin(site: site, name: name))
    }

    static func heading(_ record: ElicitationRecord, items: [SecretUseCardItem], computer: String?) -> String {
        if hasOnlyUnattributedRequests(items) { return record.prompt }
        if items.count == 1, let statement = items.first?.statement, let origins = statement.use.loginOrigins {
            return signInHeading(name: statement.secret.name, origins: origins)
        }
        guard items.count == 1, let use = items.first?.statement?.localUse else { return heading(itemCount: items.count) }
        return use.title(computer: computer)
    }
}
