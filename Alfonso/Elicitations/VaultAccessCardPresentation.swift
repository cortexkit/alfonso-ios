import Foundation

enum VaultAccessCardPresentation {
    /// A signed identifier is a single literal span, not markup or prose.
    struct Words {
        let text: String
        let code: NSRange?
        private let prefix: String
        private let suffix: String
        let literal: VaultAccessLiteral?

        init(_ text: String) {
            self.text = text
            code = nil
            prefix = text
            suffix = ""
            literal = nil
        }

        init(_ prefix: String, code: String, _ suffix: String = "") {
            self.init(prefix, literal: VaultAccessLiteral(value: code), suffix, expanded: false)
        }

        init(_ prefix: String, literal: VaultAccessLiteral, _ suffix: String = "", expanded: Bool = false) {
            self.prefix = prefix
            self.suffix = suffix
            self.literal = literal
            let spelling = literal.spelling(expanded: expanded)
            text = prefix + spelling + suffix
            code = NSRange(location: prefix.utf16.count, length: spelling.utf16.count)
        }

        /// `sentence` gets a stand-in for the literal, which the page draws in letters of its own.
        init(literal: VaultAccessLiteral, in sentence: (String) -> LocalizedStringResource) {
            let around = SentenceAround(sentence)
            self.init(around.before, literal: literal, around.after)
        }

        init(code: String, in sentence: (String) -> LocalizedStringResource) {
            self.init(literal: VaultAccessLiteral(value: code), in: sentence)
        }

        func expanded() -> Words {
            guard let literal else { return self }
            return Words(prefix, literal: literal, suffix, expanded: true)
        }
    }

    static let grantsHeading = String(localized: .Elicitations.accessCan)
    static let noGrants = String(localized: .Elicitations.accessNothing)
    static let unreadable = String(localized: .Elicitations.accessUnreadable)
    static let expired = String(localized: .Elicitations.accessExpired)
    static let alreadyAnswered = String(localized: .Elicitations.codeDecided)
    static let unconfirmed = String(localized: .Elicitations.approvalUnconfirmed)
    static let wrongComputer = String(localized: .Elicitations.accessWrongComputer)

    static func statement(_ record: ElicitationRecord) -> VaultAccessStatement? {
        record.inputsUnreadable || record.inputSupplied ? nil : record.vaultAccess
    }

    static func title(_ statement: VaultAccessStatement) -> Words {
        switch statement.kind {
        case .enroll:
            if let displayName = statement.displayName {
                if displayName.unicodeScalars.contains(where: { "‘’‚‛“”„‟".unicodeScalars.contains($0) }) {
                    return Words(code: displayName) { .Elicitations.accessAddCode(name: $0) }
                }
                return Words(String(localized: .Elicitations.accessAdd(name: displayName)))
            }
            return Words(code: statement.finalName ?? "") { .Elicitations.accessAddCode(name: $0) }
        case .grant:
            if statement.principal.utf8.starts(with: "enrolled:".utf8) {
                let plugin = String(decoding: statement.principal.utf8.dropFirst("enrolled:".utf8.count), as: UTF8.self)
                return Words(code: plugin) { .Elicitations.accessGivePlugin(name: $0) }
            }
            let module = String(decoding: statement.principal.utf8.dropFirst("reserved:".utf8.count), as: UTF8.self)
            if let name = ModuleNames.knownName(for: module) { return Words(String(localized: .Elicitations.accessGivePart(name: name))) }
            return Words(code: module) { .Elicitations.accessGiveModule(name: $0) }
        }
    }

    static func names(_ statement: VaultAccessStatement, computer: String?) -> [Words] {
        guard let final = statement.finalName else { return [] }
        var lines = [Words(code: final) { .Elicitations.accessItsName(computer: computer, name: $0) }]
        if let proposed = statement.proposedName, proposed != final {
            lines.append(Words(code: proposed) { .Elicitations.accessAskedForName(name: $0) })
        }
        return lines
    }

    static func grant(_ grant: VaultAccessStatement.Grant) -> Words {
        switch (grant.selectorKind, grant.operation) {
        case (.exact, .read): Words(code: grant.selector) { .Elicitations.accessReads(name: $0) }
        case (.exact, .list): Words(code: grant.selector) { .Elicitations.accessSees(name: $0) }
        case (.category, .read): Words(code: grant.selector) { .Elicitations.accessReadsGroup(name: $0) }
        case (.category, .list): Words(code: grant.selector) { .Elicitations.accessSeesGroup(name: $0) }
        }
    }

    static func computer(_ statement: VaultAccessStatement, members: SecretVaultMembers, names: [String]) -> Words? {
        guard let member = statement.computer else { return nil }
        guard let index = members.computer(named: member), names.indices.contains(index), !names[index].isEmpty else {
            return Words(String(localized: .Elicitations.accessOnUnknown))
        }
        let name = VaultAccessLiteral(value: names[index], monospaced: false)
        if !name.canExpand, name.spelling(expanded: false) == names[index] { return Words(String(localized: .Elicitations.approvalOn(computer: names[index]))) }
        return Words(literal: name) { .Elicitations.approvalOn(computer: $0) }
    }

    static func expiry(_ millis: Int64, now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(millis) / 1_000)
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d, HH:mm"
        return String(localized: .Elicitations.accessOpenUntil(time: format.string(from: date)))
    }

    static func approved(_ kind: VaultAccessStatement.Kind) -> String {
        String(localized: kind == .enroll ? .Elicitations.accessAddedPlugin : .Elicitations.accessGiven)
    }

    static func outcome(_ outcome: VaultAccessOutcome, statement: VaultAccessStatement,
                          computer: String? = nil) -> Words? {
        switch outcome {
        case .approved: Words(approved(statement.kind))
        case .couldNotConfirm: Words(unconfirmed)
        case .refused(.expired): Words(expired)
        case .refused(.alreadyDecided): Words(alreadyAnswered)
        case .refused(.statementChanged), .refused(.principalNotEnrolled), .refused(.notFound):
            Words(String(localized: .Elicitations.codeChanged))
        case .refused(.enrollmentNameInUse), .refused(.enrollmentNameHasGrants):
            statement.finalName.map { Words(code: $0) { .Elicitations.accessNameTaken(name: $0) } }
                ?? Words(String(localized: .Elicitations.accessNotAccepted))
        case .refused(.phoneNotAttested): Words(String(localized: .Elicitations.codeNotGenuine))
        case .refused: Words(String(localized: .Elicitations.accessNotAccepted))
        case .notSent: Words(String(localized: .Elicitations.accessNotSent))
        case .notAnswerable: Words(String(localized: .Elicitations.accessRequestChanged))
        case .unprovenHome: Words(wrongComputer)
        case .signingFailed(.cancelled): nil
        case .signingFailed(.keyUnavailable(let state)): Words(state.sentence)
        case .signingFailed(.keyConflict): Words(registrationRefusal(SecretRefusal(code: SecretCode.phoneKeyConflict.rawValue), computer: computer))
        case .signingFailed(.registration(.refused(let refusal))): Words(registrationRefusal(refusal, computer: computer))
        case .signingFailed(.registration(let failure)): Words(SecretUseCard.notSentLine(failure, computer: computer))
        }
    }

    private static func registrationRefusal(_ refusal: SecretRefusal, computer: String?) -> String {
        String(localized: .Elicitations.accessNothingApproved(why: refusal.sentence(computer: computer ?? SecretUseCard.unnamedComputer)))
    }
}
