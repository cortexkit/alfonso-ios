import Foundation
import SignedKit

extension PermissionSection.Holder {
    static var otherHolders: [Self] { [.modules, .enrolled, .flows, .operatorHeld, .other] }

    var listTitle: String {
        switch self {
        case .agent: String(localized: .Permissions.permUnknownFonso)
        case .agentAndWorkers: String(localized: .Permissions.holderWithWorkersUnknownFonso)
        case .anyAlfonso: String(localized: .Permissions.permAnyFonso)
        case let .project(root, _): String(localized: .Permissions.permEveryoneIn(project: ComputerPath(root).parts.last.map(String.init) ?? ComputerPath(root).root))
        case .modules: String(localized: .Permissions.permHeadingModules)
        case .enrolled: String(localized: .Permissions.permPrograms)
        case .flows: String(localized: .Permissions.permHeadingFlows)
        case .operatorHeld: String(localized: .Permissions.permHeadingYours)
        case .other: String(localized: .Permissions.permOthers)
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
    /// shows as is, or nil for a Fonso without a known name.
    func fonsoTitle(_ name: String?) -> String {
        guard let name else { return listTitle }
        if case .agentAndWorkers = self { return Self.workersTitle(name) }
        return name
    }

    static func workersTitle(_ name: String) -> String { String(localized: .Permissions.holderWithWorkers(name: name)) }
}

/// Who has to ask again once a permission is gone, or can act again once a refusal is. Each kind has its own sentences.
enum PermissionAskingHolder: Equatable {
    case named(String)
    /// A Fonso and its workers. Nil without a known name.
    case withWorkers(String?)
    /// A module that the person installed, by its label and id.
    case installedModule(String)
    case fonso, anyFonso, flow, you, unknown

    /// On a line of its own.
    var title: String {
        switch self {
        case let .named(name): name
        case let .withWorkers(name?): String(localized: .Permissions.holderWithWorkers(name: name))
        case .withWorkers(nil): String(localized: .Permissions.holderWithWorkersTheFonso)
        case let .installedModule(name): String(localized: .Permissions.permInstalledModule(name: name))
        case .fonso: String(localized: .Permissions.theFonsoFirst)
        case .anyFonso: String(localized: .Permissions.permAnyFonso)
        case .flow: String(localized: .Permissions.permTheFlow)
        case .you: String(localized: .Permissions.permYou)
        case .unknown: String(localized: .Permissions.permItsHolder)
        }
    }

    var willAskAgain: String {
        switch self {
        case let .named(name): String(localized: .Permissions.permWillAskAgain(holder: name))
        case let .withWorkers(name?): String(localized: .Permissions.permWillAskAgainWithWorkers(holder: name))
        case .withWorkers(nil): String(localized: .Permissions.permWillAskAgainTheFonsoWithWorkers)
        case let .installedModule(name): String(localized: .Permissions.permWillAskAgainInstalledModule(holder: name))
        case .fonso: String(localized: .Permissions.permWillAskAgainTheFonso)
        case .anyFonso: String(localized: .Permissions.permWillAskAgainAnyFonso)
        case .flow: String(localized: .Permissions.permWillAskAgainTheFlow)
        case .you: String(localized: .Permissions.permWillAskAgainYou)
        case .unknown: String(localized: .Permissions.permWillAskAgainItsHolder)
        }
    }

    var canAgain: String {
        switch self {
        case let .named(name): String(localized: .Permissions.permCanAgain(holder: name))
        case let .withWorkers(name?): String(localized: .Permissions.permCanAgainWithWorkers(holder: name))
        case .withWorkers(nil): String(localized: .Permissions.permCanAgainTheFonsoWithWorkers)
        case let .installedModule(name): String(localized: .Permissions.permCanAgainInstalledModule(holder: name))
        case .fonso: String(localized: .Permissions.permCanAgainTheFonso)
        case .anyFonso: String(localized: .Permissions.permCanAgainAnyFonso)
        case .flow: String(localized: .Permissions.permCanAgainTheFlow)
        case .you: String(localized: .Permissions.permCanAgainYou)
        case .unknown: String(localized: .Permissions.permCanAgainItsHolder)
        }
    }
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
        if minutes == 0 { return String(localized: .Permissions.permCheckedNow) }
        if minutes < 60 { return String(localized: .Permissions.permCheckedMinutes(minutes: minutes)) }
        if minutes < 1_440 { return String(localized: .Permissions.permCheckedHours(hours: minutes / 60)) }
        let days = minutes / 1_440
        return String(localized: .Permissions.permCheckedDays(count: days))
    }

    static func notChecked(_ date: Date, now: Date, locale: Locale = .current) -> String {
        let time = clock(date, locale: locale)
        guard let day = otherDay(date, now: now, locale: locale) else { return String(localized: .Permissions.permNotSince(time: time)) }
        return String(localized: .Permissions.permNotSinceDay(day: day, time: time))
    }

    /// What a module that is off held when it was read last: "… at 18:05.", or "… on 21 Dec at 18:05." for another day.
    static func lastRead(_ date: Date, hadNone: Bool, now: Date) -> String {
        let time = clock(date)
        guard let day = otherDay(date, now: now) else {
            return hadNone ? String(localized: .Permissions.permOffEmpty(time: time)) : String(localized: .Permissions.permOffRows(time: time))
        }
        return hadNone ? String(localized: .Permissions.permOffEmptyDay(day: day, time: time))
            : String(localized: .Permissions.permOffRowsDay(day: day, time: time))
    }

    static func clock(_ date: Date, locale: Locale = .current) -> String { SentenceValues(locale: locale).time(date) }

    /// The day of a time that isn't today's.
    static func otherDay(_ date: Date, now: Date, locale: Locale = .current) -> String? {
        Calendar.current.isDate(date, inSameDayAs: now) ? nil
            : PermissionsViewModel.grantDate(Int64(date.timeIntervalSince1970 * 1_000), now: now, locale: locale)
    }

    static func ends(_ grant: PermissionGrant, now: Date, calendar: Calendar = .current) -> String? {
        guard grant.expiresAtMs != nil || grant.endsWithHolder == true || grant.isHeldByFlow else { return nil }
        if let millis = grant.expiresAtMs, grant.endsWithHolder != true,
           let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(Date(timeIntervalSince1970: Double(millis) / 1_000), inSameDayAs: tomorrow) {
            return String(localized: .Permissions.permEndsTomorrow)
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
            return [String(localized: .Permissions.permMailUnreadable), String(localized: .Permissions.permMailRuleId(id: DisplayLiteral.text(id)))]
        }
        if emailScope.isReply {
            guard isEmailReplyRule, let destination = emailScope.from.first else { return nil }
            return [String(localized: .Permissions.permMailAccount(address: DisplayLiteral.text(emailScope.account.address))),
                    String(localized: .Permissions.permMailReplies(address: DisplayLiteral.text(destination)))]
        }
        guard isSendingEmailRule, let recipients = emailScope.recipients else { return nil }
        let recipient = switch recipients {
        case .anyone: String(localized: .Permissions.permMailToAnyone)
        case let .domain(value): String(localized: .Permissions.permMailToDomain(domain: value))
        case let .exact(value): DisplayLiteral.text(value)
        }
        var lines = [String(localized: .Permissions.permMailAccount(address: DisplayLiteral.text(emailScope.account.address)))]
        if emailScope.from.count > 1 {
            lines += emailScope.from.map { String(localized: .Permissions.permMailFrom(address: DisplayLiteral.text($0))) }
        }
        return lines + [String(localized: .Permissions.permMailTo(recipient: recipient))]
    }

    var permissionTitle: String {
        if isEmailReplyRule {
            guard emailScope != nil else { return subjectLabel }
            return module == "plexus" ? String(localized: .Permissions.permMailReplyGmail) : String(localized: .Permissions.permMailReplyAppleMail)
        }
        guard isSendingEmailRule else { return subjectLabel }
        return module == "plexus" ? String(localized: .Permissions.permMailSendGmail) : String(localized: .Permissions.permMailSendAppleMail)
    }
}

struct PermissionRowPresentation: Equatable {
    let located: LocatedPermissionGrant
    let details: [String]
    let stale: String?
    let canRevoke: Bool
    let revoking: Bool
    let revokeTitle: String
    var rulePendingLine: TroubleNote? = nil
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
    var subjectText: PermissionText? = nil
    var detailLanguages: [Int: String] = [:]

    /// A computer's own sentence, shown word for word below the row.
    struct Problem: Equatable {
        /// Which computer says it, if the phone has several.
        let computer: String?
        let text: String
        var language: String? = nil

        var spoken: String { (computer.map { "\($0): " } ?? "") + text }
    }

    /// Drawn in place of Revoke, which `canRevoke` withholds for such a row.
    var revokePending: Bool { located.grant.revokePending }

    var subject: String { subjectText?.text ?? located.grant.permissionTitle }
    var broad: Bool { located.grant.isBroad }

    var spokenDetails: [PermissionText] {
        details.enumerated().map { PermissionText($0.element, language: detailLanguages[$0.offset]) }
    }

    func matches(_ search: PermissionSearch) -> Bool {
        let lines = [subject] + details + warnings + [problem?.spoken, hold, sent, stale, rulePendingLine?.short].compactMap { $0 }
        return search.matches(lines.joined(separator: " "))
    }
}

extension PermissionsFleetViewModel {
    func recordText(for row: LocatedPermissionGrant, languages: [String] = Bundle.main.preferredLocalizations) -> PermissionRecordText? {
        guard !row.grant.isEmailRule, let record = row.grant.displayRecord else { return nil }
        let names = computerDisplayNames
        // A shared row describes the grant on all its places, not just the computer that listed this copy.
        let shared = row.grant.shared
        let hasOtherPlaces = shared?.computers.contains { !$0.isThis } == true
            || (row.grant.isSharedRefusal && shared?.record?.computers == nil)
        return PermissionWords.read(record, kind: .row, module: row.grant.module,
                                    computer: hasOtherPlaces ? nil : names.label(for: row.computerID), languages: languages,
                                    names: .init(computers: names.labelsByMachineID)).map { PermissionRecordText(words: $0) }
    }

    /// `namesHolder` is for a row that stands apart from its holder's heading,
    /// such as a search result. A module the person installed is then named on
    /// the row itself, so nobody takes its permission for an own module's.
    func rowPresentation(_ row: LocatedPermissionGrant, now: Date, namesHolder: Bool = false,
                         languages: [String] = Bundle.main.preferredLocalizations) -> PermissionRowPresentation {
        let grant = row.grant
        let record = recordText(for: row, languages: languages)
        func filed(_ path: String, _ text: String?) -> PermissionText? {
            record?.text(at: path, filed: text) ?? text.map { PermissionText($0, language: "en") }
        }
        let subject = grant.isEmailRule ? PermissionText(grant.permissionTitle) : filed("subject_label", grant.subjectLabel)
        let scope = grant.scopeLabel.isEmpty || grant.scopeLabel == grant.subjectLabel ? nil : filed("scope_label", grant.scopeLabel)
        let installedModule = (namesHolder ? grant.installedModuleTitle : nil).map { PermissionText($0) }
        func languagesOf(_ lines: [PermissionText]) -> [Int: String] {
            Dictionary(uniqueKeysWithValues: lines.enumerated().compactMap { index, line in line.language.map { (index, $0) } })
        }
        if grant.keptRemoval.isKept {
            let lines = [installedModule, scope].compactMap { $0 }
            let removal = keptRemoval(for: row)
            return PermissionRowPresentation(located: row, details: lines.map(\.text) + removal.details,
                stale: notCheckedSince(row).map { PermissionsPresentation.notChecked($0, now: now) }, canRevoke: false,
                revoking: false, revokeTitle: revokeConfirmButtonTitle(for: row), warnings: removal.warnings,
                subjectText: subject, detailLanguages: languagesOf(lines))
        }
        let ends = PermissionsPresentation.ends(grant, now: now)
        let places = placeLines(for: row)
        // What stands there about each computer says which one it is.
        let location = places == nil && (showsComputerNames || grant.isEmailRule) ? row.computerName : nil
        let metadata = [location, ends].compactMap { $0 }.joined(separator: " · ")
        // "Not allowed" is only said of the computers that have said it.
        let status = grant.isSharedRefusal ? nil : grant.effectStatusLine.map { PermissionText($0) }
        let holder = grant.holderKind == "federated" ? grant.holderLabel.map { PermissionText($0) } : installedModule
        var lines = [status, holder].compactMap { $0 }
        if grant.isSharedRefusal, let line = grant.line {
            lines += [filed("line", line)].compactMap { $0 }
        } else {
            lines += emailDetails(for: row)?.map { PermissionText($0) } ?? [scope].compactMap { $0 }
        }
        var details = lines.map(\.text)
        details += [places?.counts].compactMap { $0 } + (places?.others ?? [])
        details += [metadata.isEmpty ? nil : metadata, leftoverLine(for: row)].compactMap { $0 }
        if grant.isInForce, let methods = grant.methods, !methods.isEmpty {
            details.append(String(localized: .Permissions.permOnlyMethods(methods: methods.joined(separator: ", "))))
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
             problem: grant.problem.flatMap { filed("problem", $0) }.map {
                 .init(computer: showsComputerNames ? row.computerName : nil, text: $0.text, language: $0.language)
             }, subjectText: subject, detailLanguages: languagesOf(lines))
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
        let words = KeptRemovalWords(isRefusal: row.grant.effect == "deny")
        switch row.grant.keptRemoval {
        case .notKept: return ([], [])
        case .local: return ([words.from(source)], [])
        case let .awaitingRecord(computers), let .inProgress(computers):
            // The row is kept here because it's removed here. Of the others only their own word counts.
            let others = computers.filter { !$0.isThis }
            let waiting = others.filter { $0.state != .applied }.map(name)
            return ([words.on([source] + others.filter { $0.state == .applied }.map(name))],
                    waiting.isEmpty ? [] : [words.unconfirmed(waiting)])
        case let .complete(computers):
            return ([words.everywhere] + lines(computers, status: words.state), [])
        case let .failed(computers):
            return ([words.failed(source)] + lines(computers) { $0 == .removed ? words.removed : Self.grantStateLabel($0) }, [])
        case .unreadable:
            return ([String(localized: .Permissions.permRemovalUnknown)], [])
        }
    }

    static func grantStateLabel(_ state: PermissionKeptRemoval.GrantState) -> String {
        switch state {
        case .applied: String(localized: .Permissions.permStateActive)
        case .removed: String(localized: .Permissions.permStateRemoved)
        case .expired: String(localized: .Permissions.permStateExpired)
        case .superseded: String(localized: .Permissions.permStateReplaced)
        case .queued: String(localized: .Permissions.permStateWaiting)
        case .pending: String(localized: .Permissions.permStateSent)
        case .unconfirmed: String(localized: .Permissions.permStateNotConfirmed)
        case .unknown: String(localized: .Permissions.permStateUnknown)
        }
    }

}

/// What became of a permission or of a refusal that somebody took away. A permission is revoked. A refusal is removed: "Revoked" below a
/// "Don't allow" would say the opposite of what happened.
private struct KeptRemovalWords {
    let isRefusal: Bool

    var everywhere: String { String(localized: isRefusal ? .Permissions.permRefusalRemovedAll : .Permissions.permRemovedAll) }
    var removed: String { String(localized: isRefusal ? .Permissions.permRefusalStateRemoved : .Permissions.permStateRemoved) }

    func from(_ computer: String) -> String {
        String(localized: isRefusal ? .Permissions.permRefusalRemovedFrom(computer: computer) : .Permissions.permRemovedFrom(computer: computer))
    }

    func on(_ computers: [String]) -> String {
        isRefusal ? String(localized: .Permissions.permRefusalRemovedOn(computers: PermissionSigningWords.list(computers)))
            : PermissionRevokeWords.removed(on: computers)
    }

    func unconfirmed(_ computers: [String]) -> String {
        isRefusal ? String(localized: .Permissions.permRefusalUnconfirmed(computers: PermissionSigningWords.list(computers)))
            : PermissionRevokeWords.unconfirmed(computers)
    }

    func failed(_ computer: String) -> String {
        String(localized: isRefusal ? .Permissions.permRefusalRemovedFailed(computer: computer) : .Permissions.permRemovedFailed(computer: computer))
    }

    func state(_ state: PermissionKeptRemoval.RemovalState) -> String {
        switch state {
        case .applied: removed
        case .queued: String(localized: .Permissions.permStateWaiting)
        case .pending: String(localized: .Permissions.permStateSent)
        case .unconfirmed: String(localized: .Permissions.permStateNotConfirmed)
        case .unknown: String(localized: .Permissions.permStateUnknown)
        }
    }
}
