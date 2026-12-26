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

        func expanded() -> Words {
            guard let literal else { return self }
            return Words(prefix, literal: literal, suffix, expanded: true)
        }
    }

    static let grantsHeading = "It will be able to:"
    static let noGrants = "It asks for no access. You can give it access later."
    static let unreadable = "This request can't be read here, so it can't be approved."
    static let expired = "This request has expired. Start it again where you began it."
    static let alreadyAnswered = "This request was already answered."
    static let unconfirmed = "Couldn't confirm the approval."
    static let wrongComputer = "This request didn't come from the computer that holds your vault."

    static func statement(_ record: ElicitationRecord) -> VaultAccessStatement? {
        record.inputsUnreadable || record.inputSupplied ? nil : record.vaultAccess
    }

    static func title(_ statement: VaultAccessStatement) -> Words {
        switch statement.kind {
        case .enroll:
            if let displayName = statement.displayName {
                if displayName.unicodeScalars.contains(where: { "‘’‚‛“”„‟".unicodeScalars.contains($0) }) {
                    return Words("Add the plugin ", code: displayName, "?")
                }
                return Words("Add the plugin “\(displayName)”?")
            }
            return Words("Add the plugin ", code: statement.finalName ?? "", "?")
        case .grant:
            if statement.principal.utf8.starts(with: "enrolled:".utf8) {
                let plugin = String(decoding: statement.principal.utf8.dropFirst("enrolled:".utf8.count), as: UTF8.self)
                return Words("Give the plugin ", code: plugin, " more access?")
            }
            let module = String(decoding: statement.principal.utf8.dropFirst("reserved:".utf8.count), as: UTF8.self)
            if let name = ModuleNames.knownName(for: module) { return Words("Give \(name) more access?") }
            return Words("Give the module ", code: module, " more access?")
        }
    }

    static func names(_ statement: VaultAccessStatement, computer: String) -> [Words] {
        guard let final = statement.finalName else { return [] }
        var lines = [Words("Its name on \(computer): ", code: final)]
        if let proposed = statement.proposedName, proposed != final {
            lines.append(Words("It asked for the name ", code: proposed, "."))
        }
        return lines
    }

    static func grant(_ grant: VaultAccessStatement.Grant) -> Words {
        switch (grant.selectorKind, grant.operation) {
        case (.exact, .read): Words("Read ", code: grant.selector)
        case (.exact, .list): Words("See that ", code: grant.selector, " exists, without reading it")
        case (.category, .read): Words("Read every secret in ", code: grant.selector)
        case (.category, .list): Words("See the secrets in ", code: grant.selector, ", without reading them")
        }
    }

    static func computer(_ statement: VaultAccessStatement, members: SecretVaultMembers, names: [String]) -> Words? {
        guard let member = statement.computer else { return nil }
        guard let index = members.computer(named: member), names.indices.contains(index), !names[index].isEmpty else {
            return Words("On a computer this app doesn't know")
        }
        let name = VaultAccessLiteral(value: names[index], monospaced: false)
        if !name.canExpand, name.spelling(expanded: false) == names[index] { return Words("On \(names[index])") }
        return Words("On ", literal: name)
    }

    static func expiry(_ millis: Int64, now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(millis) / 1_000)
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "MMM d, HH:mm"
        return "Open until \(format.string(from: date))"
    }

    static func approved(_ kind: VaultAccessStatement.Kind) -> String {
        kind == .enroll ? "Approved. The plugin can sign in now." : "Approved. It can use this access now."
    }

    static func outcome(_ outcome: VaultAccessOutcome, statement: VaultAccessStatement,
                          computer: String = "the computer") -> Words? {
        switch outcome {
        case .approved: Words(approved(statement.kind))
        case .couldNotConfirm: Words(unconfirmed)
        case .refused(.expired): Words(expired)
        case .refused(.alreadyDecided): Words(alreadyAnswered)
        case .refused(.statementChanged), .refused(.principalNotEnrolled), .refused(.notFound):
            Words("Something changed on the computer since this card was made. Start it again where you began it.")
        case .refused(.enrollmentNameInUse), .refused(.enrollmentNameHasGrants):
            statement.finalName.map { Words("Another plugin already has the name ", code: $0, ". Start it again with another name.") }
                ?? Words("The computer didn't accept the approval, so nothing changed.")
        case .refused(.phoneNotAttested): Words("Only a release build of Alfonso can approve this.")
        case .refused: Words("The computer didn't accept the approval, so nothing changed.")
        case .notSent: Words("The approval didn't reach the computer, so nothing changed. You can approve again.")
        case .notAnswerable: Words("This request changed or closed while you were approving. Nothing was sent.")
        case .unprovenHome: Words(wrongComputer)
        case .signingFailed(.cancelled): nil
        case .signingFailed(.keyUnavailable(let state)): Words(state.sentence)
        case .signingFailed(.keyConflict): Words(registrationRefusal(SecretRefusal(code: SecretCode.phoneKeyConflict.rawValue), computer: computer))
        case .signingFailed(.registration(.refused(let refusal))): Words(registrationRefusal(refusal, computer: computer))
        case .signingFailed(.registration(let failure)): Words(SecretUseCard.notSentLine(failure, computer: computer))
        }
    }

    private static func registrationRefusal(_ refusal: SecretRefusal, computer: String) -> String {
        SecretUseCard.vaultRefusalLine(refusal, computer: computer).replacingOccurrences(of: "Nothing was allowed.", with: "Nothing was approved.")
    }
}
