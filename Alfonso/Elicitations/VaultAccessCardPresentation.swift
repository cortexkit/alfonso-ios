import Foundation

enum VaultAccessCardPresentation {
    /// A signed identifier is a single literal span, not markup or prose.
    struct Words {
        let text: String

        init(_ text: String) {
            self.text = text
        }

        init(_ prefix: String, literal: VaultAccessLiteral, _ suffix: String = "") {
            text = prefix + literal.spelling(expanded: false) + suffix
        }

        /// `sentence` gets a stand-in for the literal, which the page draws in letters of its own.
        init(literal: VaultAccessLiteral, in sentence: (String) -> LocalizedStringResource) {
            let around = SentenceAround(sentence)
            self.init(around.before, literal: literal, around.after)
        }

        init(code: String, in sentence: (String) -> LocalizedStringResource) {
            self.init(literal: VaultAccessLiteral(value: code), in: sentence)
        }

    }

    static let unreadable = String(localized: .Elicitations.accessUnreadable)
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
}
