import Foundation
import SignedKit

extension PermissionSection.Holder {
    static var otherHolders: [Self] { [.modules, .enrolled, .flows, .operatorHeld, .other] }

    var listTitle: String {
        switch self {
        case .agent: "Unknown Fonso"
        case .agentAndWorkers: Self.workersTitle("Unknown Fonso")
        case .anyAlfonso: "Any Fonso"
        case let .project(root, _): "Everyone in \(ComputerPath(root).parts.last.map(String.init) ?? ComputerPath(root).root)"
        case .modules: "Modules"
        case .enrolled: "Programs"
        case .flows: "Flows"
        case .operatorHeld: "Yours"
        case .other: "Other holders"
        }
    }

    /// The Fonso a roster entry belongs to, for its own grants and for those
    /// it shares with its workers alike.
    var fonsoID: String? {
        switch self {
        case let .agent(id), let .agentAndWorkers(id): id
        default: nil
        }
    }

    /// The entry's title given the Fonso's display name, which its own entry
    /// shows as is.
    func fonsoTitle(_ name: String) -> String {
        if case .agentAndWorkers = self { return Self.workersTitle(name) }
        return name
    }

    static func workersTitle(_ name: String) -> String { "\(name) and its workers" }
}

struct PermissionSearch {
    private let words: [String]
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    init(_ query: String) { words = query.split(whereSeparator: \.isWhitespace).map(String.init) }
    var isEmpty: Bool { words.isEmpty }

    func matches(_ text: String) -> Bool {
        words.allSatisfy { text.range(of: $0, options: Self.options) != nil }
    }

    func ranges(in text: String) -> [NSRange] {
        words.flatMap { word -> [NSRange] in
            var start = text.startIndex
            var results: [NSRange] = []
            while start < text.endIndex,
                  let range = text.range(of: word, options: Self.options, range: start..<text.endIndex) {
                results.append(NSRange(range, in: text))
                start = range.upperBound
            }
            return results
        }
    }
}

enum PermissionsPresentation {
    static func checked(_ date: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes == 0 { return "Checked just now" }
        if minutes < 60 { return "Checked \(minutes) min ago" }
        if minutes < 1_440 { return "Checked \(minutes / 60) hr ago" }
        let days = minutes / 1_440
        return days == 1 ? "Checked 1 day ago" : "Checked \(days) days ago"
    }

    static func notChecked(_ date: Date, now: Date) -> String {
        let time = clock(date)
        guard let day = otherDay(date, now: now) else { return "Not checked since \(time)" }
        return "Not checked since \(day), \(time)"
    }

    /// "at 18:05", or "on 21 Dec at 18:05" for another day.
    static func moment(_ date: Date, now: Date) -> String {
        otherDay(date, now: now).map { "on \($0) at \(clock(date))" } ?? "at \(clock(date))"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }

    /// The day of a time that isn't today's.
    static func otherDay(_ date: Date, now: Date) -> String? {
        Calendar.current.isDate(date, inSameDayAs: now) ? nil
            : PermissionsViewModel.grantDate(Int64(date.timeIntervalSince1970 * 1_000), now: now)
    }

    static func ends(_ grant: PermissionGrant, now: Date, calendar: Calendar = .current) -> String? {
        guard grant.expiresAtMs != nil || grant.endsWithHolder == true || grant.isHeldByFlow else { return nil }
        if let millis = grant.expiresAtMs, grant.endsWithHolder != true,
           let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(Date(timeIntervalSince1970: Double(millis) / 1_000), inSameDayAs: tomorrow) {
            return "Ends tomorrow"
        }
        return PermissionsViewModel.timing(for: grant, now: now).expiry
    }
}

extension PermissionGrant {
    var isSendingEmailRule: Bool { scope == "email_send" && (module == "plexus" || module == "cerebellum") }
    var isEmailReplyRule: Bool { scope == "email_reply" && (module == "plexus" || module == "cerebellum") }
    var isEmailRule: Bool { isSendingEmailRule || isEmailReplyRule }

    /// Never infer a sender or a destination from a provider's caption. An
    /// older computer can omit the entire scope and still accept a revoke.
    var emailDetails: [String]? {
        guard isEmailRule else { return nil }
        guard let emailScope else {
            // A reply row without readable metadata keeps the provider's own subject and scope labels.
            guard isSendingEmailRule else { return nil }
            return ["Sender and recipients unavailable.", "Rule ID: \(DisplayLiteral.text(id))"]
        }
        if emailScope.isReply {
            guard isEmailReplyRule, let destination = emailScope.from.first else { return nil }
            return ["Account: \(DisplayLiteral.text(emailScope.account.address))",
                    "Only replies to mail sent to \(DisplayLiteral.text(destination))"]
        }
        guard isSendingEmailRule, let recipients = emailScope.recipients else { return nil }
        let recipient = switch recipients {
        case .anyone: "Anyone"
        case let .domain(value): "Anyone at \(value)"
        case let .exact(value): DisplayLiteral.text(value)
        }
        var lines = ["Account: \(DisplayLiteral.text(emailScope.account.address))"]
        if emailScope.from.count > 1 {
            lines += emailScope.from.map { "From: \(DisplayLiteral.text($0))" }
        }
        return lines + ["To: \(recipient)"]
    }

    var permissionTitle: String {
        if isEmailReplyRule {
            guard emailScope != nil else { return subjectLabel }
            return module == "plexus" ? "Reply to email with Gmail" : "Reply to email with Apple Mail"
        }
        guard isSendingEmailRule else { return subjectLabel }
        return module == "plexus" ? "Send email with Gmail" : "Send email with Apple Mail"
    }
}

struct PermissionRowPresentation: Equatable {
    let located: LocatedPermissionGrant
    let details: [String]
    let stale: String?
    let canRevoke: Bool
    let revoking: Bool
    let revokeTitle: String
    var rulePendingLine: String? = nil
    /// Why an allowing row doesn't count on its computer, or why a refusal can't be taken back here.
    var hold: String? = nil
    /// The refusal that `hold` names, which a tap on it leads to.
    var stoppedBy: LocatedPermissionGrant? = nil
    /// "Confirm…", beside the removal, or "Allow again…", which is the only way back from a refusal for several computers.
    var signing: PreparedRecords.Action? = nil
    /// Stands in place of that button after the signature, until the list says more.
    var sent: String? = nil

    /// Computers that may still have access although it was removed here.
    var warnings: [String] = []
    /// Why the permission is in force and still doesn't work.
    var problem: Problem? = nil

    /// A computer's own sentence, shown word for word below the row.
    struct Problem: Equatable {
        /// Which computer says it, if the phone has several.
        let computer: String?
        let text: String

        var spoken: String { (computer.map { "\($0): " } ?? "") + text }
    }

    /// Drawn in place of Revoke, which `canRevoke` withholds for such a row.
    var revokePending: Bool { located.grant.revokePending }

    var subject: String { located.grant.permissionTitle }
    var broad: Bool { located.grant.isBroad }
}

extension PermissionsFleetViewModel {
    /// `namesHolder` is for a row that stands apart from its holder's heading,
    /// such as a search result. A module the person installed is then named on
    /// the row itself, so nobody takes its permission for an own module's.
    func rowPresentation(_ row: LocatedPermissionGrant, now: Date, namesHolder: Bool = false) -> PermissionRowPresentation {
        let grant = row.grant
        let installedModule = namesHolder ? grant.installedModuleTitle : nil
        if grant.keptRemoval.isKept {
            let scope = [installedModule, grant.scopeLabel.isEmpty || grant.scopeLabel == grant.subjectLabel ? nil : grant.scopeLabel]
                .compactMap { $0 }
            let removal = keptRemoval(for: row)
            return PermissionRowPresentation(located: row, details: scope + removal.details,
                stale: notCheckedSince(row).map { PermissionsPresentation.notChecked($0, now: now) }, canRevoke: false,
                revoking: false, revokeTitle: revokeConfirmButtonTitle(for: row), warnings: removal.warnings)
        }
        let ends = PermissionsPresentation.ends(grant, now: now)
        let places = placeLines(for: row)
        // What stands there about each computer says which one it is.
        let location = places == nil && (showsComputerNames || grant.isEmailRule) ? row.computerName : nil
        let metadata = [location, ends].compactMap { $0 }.joined(separator: " · ")
        let scope = grant.scopeLabel.isEmpty || grant.scopeLabel == grant.subjectLabel ? nil : grant.scopeLabel
        // "Not allowed" is only said of the computers that have said it.
        var details = [grant.isSharedRefusal ? nil : grant.effectStatusLine, grant.holderKind == "federated" ? grant.holderLabel : installedModule].compactMap { $0 }
        details += grant.isSharedRefusal && grant.line != nil ? [grant.line].compactMap { $0 }
            : emailDetails(for: row) ?? [scope].compactMap { $0 }
        details += [places?.counts].compactMap { $0 } + (places?.others ?? [])
        details += [metadata.isEmpty ? nil : metadata, leftoverLine(for: row)].compactMap { $0 }
        if grant.isInForce, let methods = grant.methods, !methods.isEmpty {
            details.append("only \(methods.joined(separator: ", "))")
        }
        let signing = signingAction(for: row), sent = sentLine(for: row)
        // A row that waits here can be in force on another computer, so its removal is always offered.
        let canRevoke = canRevoke(row)
        let rulePendingLine = ruleRemovalStatusLine(for: row)
        if grant.isPlexusRule, !canRevoke, rulePendingLine == nil, !grant.isSharedRefusal,
           !(grant.isRecognizedPlexusRule && isRuleRemovalPending(row)) {
            details.append(PermissionRuleRemovalCopy.unverifiable)
        }
        return PermissionRowPresentation(located: row, details: details,
            stale: notCheckedSince(row).map { PermissionsPresentation.notChecked($0, now: now) }, canRevoke: canRevoke,
             revoking: isRevoking(row), revokeTitle: revokeConfirmButtonTitle(for: row), rulePendingLine: rulePendingLine,
             hold: holdLine(for: row), stoppedBy: stoppingRow(of: row), signing: signing, sent: sent,
             problem: grant.problem.map { .init(computer: showsComputerNames ? row.computerName : nil, text: $0) })
    }

    private func keptRemoval(for row: LocatedPermissionGrant) -> (details: [String], warnings: [String]) {
        let names = computerDisplayNames
        // The list route names the computer that removed the grant. It may
        // not appear in the grant's list of computers at all.
        let source = names.label(for: row.computerID) ?? row.computerName
        func name<State>(_ computer: PermissionKeptRemoval.Computer<State>) -> String {
            switch names.match(machineID: computer.machineID) {
            case .paired(let key): names.label(for: key) ?? computer.name
            case .unpaired, .ambiguous: computer.name
            }
        }
        func lines<State>(_ computers: [PermissionKeptRemoval.Computer<State>], status: (State) -> String) -> [String] {
            computers.map { "\(name($0)): \(status($0.state))" }
        }
        switch row.grant.keptRemoval {
        case .notKept: return ([], [])
        case .local: return (["Removed on \(source)."], [])
        case let .awaitingRecord(computers), let .inProgress(computers):
            // The row is kept here because it's removed here. Of the others only their own word counts.
            let others = computers.filter { !$0.isThis }
            let waiting = others.filter { $0.state != .applied }.map(name)
            return ([PermissionRevokeWords.removed(on: [source] + others.filter { $0.state == .applied }.map(name))],
                    waiting.isEmpty ? [] : [PermissionRevokeWords.unconfirmed(waiting)])
        case let .complete(computers):
            return (["Removed on all computers."] + lines(computers, status: Self.removalStateLabel), [])
        case let .failed(computers):
            return (["Removed on \(source). Its removal elsewhere couldn’t be confirmed. Remove it on any computer below where it’s still active."]
                + lines(computers, status: Self.grantStateLabel), [])
        case .unreadable:
            return (["Removal status unavailable."], [])
        }
    }

    static func grantStateLabel(_ state: PermissionKeptRemoval.GrantState) -> String {
        switch state {
        case .applied: "Active"
        case .removed: "Removed"
        case .expired: "Expired"
        case .superseded: "Replaced"
        case .queued: "Queued"
        case .pending: "Pending"
        case .unconfirmed: "Not confirmed"
        case .unknown: "Status unavailable"
        }
    }

    private static func removalStateLabel(_ state: PermissionKeptRemoval.RemovalState) -> String {
        switch state {
        case .applied: "Removed"
        case .queued: "Queued"
        case .pending: "Pending"
        case .unconfirmed: "Not confirmed"
        case .unknown: "Status unavailable"
        }
    }
}
