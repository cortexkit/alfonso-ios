import Foundation
import UIKit

/// One item of a `secret_use` card, read from its statement's bytes.
///
/// The card shows only what the statement says: the statement is what the
/// vault stored and what the envelope's hash binds, while the record's title,
/// prompt and facts are Cingulate's own words around it.
struct SecretUseCardItem: Equatable, Sendable, Identifiable {
    /// The item's place on the card, from zero.
    let index: Int
    /// The request id as the card served it, when it served one.
    let requestID: String?
    /// The statement and the request to sign, or nil when the item can't be
    /// read. An unreadable item is shown, and can't be allowed.
    let readable: Readable?

    struct Readable: Equatable, Sendable {
        let statement: SecretUseStatement
        let request: SecretUseRequest
        /// The computer whose vault serves the grant, by its index into the
        /// paired computers: the one `member_id` names. For a local
        /// statement it is the card's own computer; for a forwarded one,
        /// the home.
        let vaultComputer: Int
    }

    var id: Int { index }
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
        let items = wires.enumerated().map { index, wire in
            SecretUseCardItem(
                index: index, requestID: wire.requestID,
                readable: read(wire, seen: &seen, members: members, cardComputer: record.computer))
        }
        let statements = wires.compactMap { wire in
            wire.statementB64URL.flatMap(Base64URL.decode).flatMap { try? SecretUseStatement(bytes: $0) }
        }
        let askers = Set(statements.map(\.askingMemberID))
        guard askers.count <= 1, Set(statements.map(\.isFleet)).count <= 1,
              Set(items.compactMap(\.readable?.vaultComputer)).count <= 1 else {
            return items.map { SecretUseCardItem(index: $0.index, requestID: $0.requestID, readable: nil) }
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
        return SecretUseCardItem.Readable(
            statement: statement,
            request: SecretUseRequest(
                requestID: requestID, statement: bytes, expiresAtMillis: statement.requestExpiresAtMillis),
            vaultComputer: vaultComputer)
    }

    /// The computer whose vault the approval of `items` goes to, or nil when
    /// none of them is readable. `items(_:members:)` leaves readable only
    /// items that agree on it.
    static func vaultComputer(_ items: [SecretUseCardItem]) -> Int? {
        items.lazy.compactMap(\.readable?.vaultComputer).first
    }

    /// The line naming the computer a forwarded request came from, which is
    /// the computer that filed the card, such as "Asked from Studio". Nil for
    /// a local statement, whose card stays as it was.
    static func askedFromLine(_ statement: SecretUseStatement, computer: String?) -> String? {
        guard statement.askingMemberID != nil else { return nil }
        return String(localized: .Elicitations.askedFrom(computer: computer))
    }

    /// Why the card as a whole can't be allowed, or nil when it can be read:
    /// it must carry between one and sixteen items.
    static func bodyProblem(_ record: ElicitationRecord) -> String? {
        guard let items = record.secretUseItems, (1...maximumItems).contains(items.count) else {
            return String(localized: .Elicitations.noUnreadable)
        }
        return nil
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

    /// The durations every one of `items` offers, narrowest first by the
    /// contract's order. Cingulate accepts an allow only for a duration every
    /// listed statement offers, and so does the vault.
    static func offeredDurations(_ items: [SecretUseCardItem]) -> [SecretModule.Duration] {
        let statements = items.compactMap(\.statement)
        guard let first = statements.first else { return [] }
        return first.durations
            .filter { duration in statements.allSatisfy { $0.durations.contains(duration) } }
            .sorted { ($0.safetyRank ?? .max) < ($1.safetyRank ?? .max) }
    }

    // MARK: Who asked

    /// Names the statement's agent from `lookup`, this phone's agent list, and
    /// warns when Cingulate's subject names someone else.
    ///
    /// The subject names an agent two ways: by id (`agentId`, and
    /// `headAgentId` for a worker's card) and by its label. When it names
    /// ids and none of them is the statement's, the card warns, naming the
    /// subject's agent as this phone knows it, else by the subject's own
    /// label. When the ids agree or are absent, the label is checked against
    /// the name this phone knows for the statement's agent: a label naming
    /// another agent is warned about too. The label is skipped when this
    /// phone doesn't know the statement's agent (a worker's own id is not in
    /// the agent list) and when it is just one of the ids. A worker's card
    /// carries its head agent's name as its label, which is the name the
    /// list gives the head, so a worker's request whose statement names its
    /// head is not warned about. For a named agent, neither a warning nor
    /// an unknown id hides Allow: the statement is what is signed.
    static func agent(
        for statement: SecretUseStatement, subject: ElicitationRecord.Subject,
        lookup: (String) -> AgentCreatureDirectory.Entry?
    ) -> SecretUseAgent {
        if statement.agentID == nil, isLocalWorker(statement), ElicitationCardPresentation.workerLine(subject) != nil {
            // The vault names a worker scope, not the agent shown in the card header.
            return SecretUseAgent(identity: .workerWithoutAgent, isWorker: true, creature: nil, tint: .neutral,
                                  mismatchWarning: nil)
        }
        let subjectIDs = [subject.agentID, subject.headAgentID].compactMap { $0 }.filter { !$0.isEmpty }
        let signed = statement.agentID.flatMap(lookup)
        var warning: String?
        if !subjectIDs.isEmpty, !subjectIDs.contains(where: { $0 == statement.agentID }) {
            let claimed = subjectIDs.compactMap { lookup($0)?.name }.first ?? subject.label
            warning = String(localized: .Elicitations.requestNamesItself(name: claimed))
        } else if let signed, labelNamesSomeoneElse(subject.label, signed: signed, ids: subjectIDs) {
            warning = String(localized: .Elicitations.requestNamesItself(
                name: subject.label.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return agent(
            agentID: statement.agentID, isWorker: statement.scope.kind == "worker",
            mismatchWarning: warning, lookup: { _ in signed })
    }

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

    /// Whether the subject's label names an agent other than `signed`, the
    /// statement's agent as this phone knows it. A blank label, or one that
    /// is only the statement's or the subject's id, names no one else.
    /// Letter case and surrounding spaces are ignored.
    private static func labelNamesSomeoneElse(
        _ label: String, signed: AgentCreatureDirectory.Entry, ids: [String]
    ) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return false }
        let same: (String) -> Bool = { $0.caseInsensitiveCompare(label) == .orderedSame }
        return !same(signed.name) && !same(signed.agentID) && !ids.contains(where: same)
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

    /// Under the heading: what allowing does and doesn't do.
    /// A login is typed into a page, which is something else than a key that goes along with a request.
    /// `signingIn` counts the logins whose yes also covers pressing the
    /// website's sign-in button.
    static func explanation(logins: Int, signingIn: Int, others: Int) -> String {
        if logins == 0 { return String(localized: .Elicitations.secretNeverSeen) }
        guard others == 0 else { return String(localized: .Elicitations.secretSeveralNeverSeen) }
        return String(localized: signingIn == logins ? .Elicitations.passwordTypedAndSent : .Elicitations.passwordTyped)
    }

    static func explanation(_ items: [SecretUseCardItem]) -> String {
        let logins = items.filter { $0.statement?.use.loginOrigins != nil }.count
        return explanation(logins: logins, signingIn: signingIn(items), others: items.count - logins)
    }

    /// The line on a request whose yes also covers the sign-in button, for a
    /// card where the explanation can't say it because it isn't true of all.
    static let alsoSignsIn = SecretScopeDetail.location(String(localized: .Elicitations.alsoSignsIn))

    static func signingIn(_ items: [SecretUseCardItem]) -> Int { items.filter { $0.statement?.signsIn == true }.count }

    /// The secret's name and kind, as the Secrets page labels the kind.
    static func secretLine(_ statement: SecretUseStatement) -> (name: String, kind: String) {
        (statement.secret.name, SecretPresentation.kindLabel(statement.secret.kind))
    }

    /// Where the secret will be used, in the Secrets page's words. An empty
    /// path prefix covers every path.
    static func useLines(_ statement: SecretUseStatement) -> [String] {
        switch statement.use {
        case let .apiKey(host, pathPrefix, location):
            SecretPresentation.useLines(
                .apiKey(host: host, pathPrefix: pathPrefix.isEmpty ? nil : pathPrefix, location: location), forApproval: true)
        case let .siteLogin(origin):
            SecretPresentation.useLines(.siteLogin(origin: origin))
        case let .extended(scope):
            SecretPresentation.useLines(.extended(scope), forApproval: true)
        case let .localProgram(use):
            use.factLines + use.agentLines
        }
    }

    static func useDetails(_ statement: SecretUseStatement) -> [SecretScopeDetail] {
        switch statement.use {
        case let .apiKey(host, pathPrefix, location):
            SecretPresentation.useDetails(
                .apiKey(host: host, pathPrefix: pathPrefix.isEmpty ? nil : pathPrefix, location: location), forApproval: true)
        case let .siteLogin(origin):
            SecretPresentation.useDetails(.siteLogin(origin: origin))
        case let .extended(scope):
            SecretPresentation.useDetails(.extended(scope), forApproval: true)
        case let .localProgram(use):
            (use.factLines + use.agentLines).map { .destination($0, explanation: nil) }
        }
    }

    /// Who the approval covers, in plain words.
    static func coverageLine(_ statement: SecretUseStatement) -> String {
        if statement.coverage == SecretUseStatement.agentAndWorkers { return coverageLine(workers: true) }
        switch statement.scope.kind {
        case "head": return coverageLine(workers: false)
        case "worker": return String(localized: .Elicitations.coversWorker)
        default: return String(localized: .Elicitations.coversWhatAsked)
        }
    }

    static func coverageLine(workers: Bool) -> String {
        String(localized: workers ? .Elicitations.coversWorkers : .Elicitations.coversFonso)
    }

    /// The duration's label on the card's chooser.
    static func durationLabel(_ duration: SecretModule.Duration) -> String {
        duration == .permanent ? String(localized: .Elicitations.lastsRevoked) : SecretPresentation.durationLabel(duration.rawValue)
    }

    /// The line for one item after the vault answered.
    static func resultLine(_ outcome: SecretItemResult.Outcome, duration: SecretModule.Duration, computer: String? = nil) -> String {
        switch outcome {
        case .granted:
            switch duration {
            case .once: String(localized: .Elicitations.allowedOnce)
            case .hour: String(localized: .Elicitations.allowedHour)
            case .session: String(localized: .Elicitations.allowedDay)
            case .permanent: String(localized: .Elicitations.allowedUntilRevoked)
            // No such card offers these two.
            case .version, .none: String(localized: .Elicitations.flowAllowed)
            }
        case let .refused(_, refusal):
            String(localized: .Elicitations.notAllowed(why: refusal?.sentence(computer: computer)))
        case .unknownOutcome:
            String(localized: .Elicitations.answerNotUnderstood)
        }
    }

    static let leftOutLine = String(localized: .Elicitations.thingLeftOut)
    static let unreadableLine = String(localized: .Elicitations.noUnreadable)

    /// The sentence for a refusal Cingulate gave the card's answer, read by
    /// its code alone. Nil for a code this card has no sentence for.
    static func cardRefusalSentence(code: String?) -> String? {
        switch code {
        case "elicitation_secret_use_approval_required":
            String(localized: .Elicitations.onlySecretPhone)
        case "elicitation_expired":
            String(localized: .Elicitations.codeExpired)
        case "invalid_params":
            String(localized: .Elicitations.answerVersionMismatch)
        case "elicitation_invalid_request":
            String(localized: .Elicitations.answerDetailsRefused)
        default:
            nil
        }
    }

    /// The vault's refusal of a whole envelope.
    static func vaultRefusalLine(_ refusal: SecretRefusal, computer: String? = nil) -> String {
        String(localized: .Elicitations.nothingAllowed(why: refusal.sentence(computer: computer)))
    }

    static let unconfirmedTitle = String(localized: .Elicitations.approvalUnconfirmed)
    static let unconfirmedDetail = String(localized: .Elicitations.approvalUnconfirmedDetail)
    /// The card answer failed in a way this app has no sentence for. Fixed,
    /// because the failure's own wording can carry text from the network or
    /// the computer.
    static let noneGrantedLine =
        String(localized: .Elicitations.secretsNoneAllowed)
    static let cancelledLine = String(localized: .Elicitations.lineNothingSent) + " " + VerificationWords.incomplete
    /// An approval whose answer was lost turned out never to have reached
    /// the computer.
    static let notSentAfterAllLine =
        String(localized: .Elicitations.approvalNeverArrived)

    /// The one action while an approval is unconfirmed: the computer's
    /// Secrets page, where the person can see its grants and revoke them.
    static func openSecretsLabel(computer: String?) -> String {
        String(localized: .Elicitations.openSecretsOn(computer: computer))
    }

    /// The sentences of the Secrets area write "Unnamed computer" where they
    /// get no name. The cards have always handed them these words instead.
    static let unnamedComputer = String(localized: .Elicitations.theComputer)

    // MARK: Permanent access

    static let permanentTitle = String(localized: .Elicitations.farTitle)
    static let permanentFooter = String(localized: .Elicitations.farFooter)
    static let permanentChoice = String(localized: .Elicitations.actAllowRevoked)

    /// What allowing permanently lets each chosen item's agent do, one line
    /// per item, such as "ALF can use key until you revoke it." or "ALF and
    /// its workers can use key until you revoke it."
    static func permanentLines(
        _ items: [SecretUseCardItem], subject: ElicitationRecord.Subject,
        lookup: (String) -> AgentCreatureDirectory.Entry?
    ) -> [String] {
        items.compactMap(\.statement).map { statement in
            permanentLine(agent(for: statement, subject: subject, lookup: lookup),
                          workers: statement.coverage == SecretUseStatement.agentAndWorkers, secret: statement.secret.name)
        }
    }

    static func permanentLine(_ agent: SecretUseAgent, workers: Bool, secret: String) -> String {
        let line: LocalizedStringResource = switch agent.identity {
        case let .known(name):
            workers ? .Elicitations.canUseFarWithWorkers(name: name, secret: secret) : .Elicitations.canUseFar(name: name, secret: secret)
        case let .unknown(id):
            workers ? .Elicitations.canUseFarWithWorkersUnknownFonso(id: id, secret: secret) : .Elicitations.canUseFarUnknownFonso(id: id, secret: secret)
        case .unnamed:
            workers ? .Elicitations.canUseFarWithWorkersUnnamed(secret: secret) : .Elicitations.canUseFarUnnamed(secret: secret)
        case .workerWithoutAgent:
            workers ? .Elicitations.canUseFarWithWorkersAWorker(secret: secret) : .Elicitations.canUseFarAWorker(secret: secret)
        }
        return String(localized: line)
    }

    /// The line when nothing could be sent to the computer.
    static func notSentLine(_ failure: SecretCallFailure, computer: String?) -> String {
        switch failure {
        case .transport, .unreadable:
            String(localized: .Elicitations.notReachedNothingSent(computer: computer))
        case .refused, .local:
            failure.sentence(computer: computer ?? unnamedComputer)
        }
    }
}
