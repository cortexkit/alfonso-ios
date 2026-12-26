import Foundation

enum SandboxEscapeCard {
    static let kind = "sandbox_escape"
    static let feature = "sandbox-escape-approval"
    static let alwaysProgramsFeature = "sandbox-escape-always"
    static let title = "Run one command outside the sandbox?"
    static let commandLabel = "Command"
    static let folderLabel = "Folder"
    static let shellLabel = "Shell"
    static let projectLabel = "Project"
    static let programsLabel = "Programs"
    static let alwaysProgramsWarning = "The Fonso can make these programs run any code, through their options or the project's build files, with your full access."
    static let otherWorktreesLabel = "Also in this project's other worktrees"
    static let reasonLabel = "Fonso's words"
    static let backgroundLine = "Keeps running after you answer."
    static let cannotShow = "This command has characters the phone can't show, so it can't be run from here."
    static let cannotShowAlwaysPrograms = "These programs or folders have characters the phone can't show, so they can't be allowed from here."
    static let notPlainAlwaysPaths = "These programs or folders aren't written as plain paths, so they can't be allowed from here."
    static let cannotProveApp = "This device can't prove that it runs the official Alfonso app, so it can't approve running this command. You can still decline."
    static let lookalikeWarning = "Underlined characters can look like other characters."
    static let lookalikeCheck = "Check them before you tap Run once."

    static func lookalikeNote(runOnceOffered: Bool, alwaysProgramsOffered: Bool = false) -> String {
        if alwaysProgramsOffered { return "\(lookalikeWarning) Check them before you tap Run once or Always allow." }
        return runOnceOffered ? "\(lookalikeWarning) \(lookalikeCheck)" : lookalikeWarning
    }

    enum Choice: String {
        case runOnce = "run_once"
        case alwaysPrograms = "always_programs"
        case decline

        var requiresOwnerCheck: Bool { self != .decline }

        func ownerCheckReason(includeWorktrees: Bool?) -> String {
            guard self == .alwaysPrograms else { return SandboxEscapeCard.title }
            return includeWorktrees == true
                ? "Always allow these programs for this project and its other worktrees?"
                : "Always allow these programs for this project?"
        }

        var answerFeatures: [String] {
            self == .alwaysPrograms ? [SandboxEscapeCard.feature, SandboxEscapeCard.alwaysProgramsFeature] : [SandboxEscapeCard.feature]
        }

        var label: String {
            switch self {
            case .runOnce: "Run once"
            case .alwaysPrograms: "Always allow these programs for this project"
            case .decline: "Don't run"
            }
        }
    }

    /// Display-only text: never use it as the command, or as text sent with an answer.
    struct MarkedText {
        struct Part: Equatable {
            let text: String
            let isMarker: Bool
        }

        let parts: [Part]
        var string: String { parts.map(\.text).joined() }

        init(_ text: String, allowsTab: Bool = false) {
            var parts: [Part] = []
            var literal = ""
            for scalar in text.unicodeScalars {
                if (allowsTab && scalar == "\t") || SecretLocalUse.isSingleLineText(String(scalar)) {
                    literal.unicodeScalars.append(scalar)
                } else {
                    if !literal.isEmpty { parts.append(Part(text: literal, isMarker: false)) }
                    literal = ""
                    parts.append(Part(text: SandboxEscapeCard.marker(scalar), isMarker: true))
                }
            }
            if !literal.isEmpty { parts.append(Part(text: literal, isMarker: false)) }
            self.parts = parts
        }
    }

    private static func marker(_ scalar: Unicode.Scalar) -> String {
        String(format: "⟨U+%04X⟩", scalar.value)
    }

    /// One displayed line of command or path. The approval check and renderer
    /// use the same token types so an unsafe scalar cannot be drawn as plain text.
    struct CodeText {
        enum Style { case plain, underline, marker, space, tab, visibleWhitespace, padding }

        struct Token {
            var text: String
            var style: Style
        }

        let tokens: [Token]
        var hasMarkers: Bool { tokens.contains { $0.style == .marker } }
        var hasUnderlines: Bool { tokens.contains { $0.style == .underline } }
        var string: String { tokens.map(\.text).joined() }

        init(_ line: String, allowsTab: Bool = false) {
            var tokens: [Token] = []
            var marksRemaining = 0
            for scalar in line.unicodeScalars {
                let category = scalar.properties.generalCategory
                if !Self.isUnsafe(scalar), Self.isMark(category), marksRemaining > 0 {
                    tokens[tokens.count - 1].text.unicodeScalars.append(scalar)
                    tokens[tokens.count - 1].style = .underline
                    marksRemaining -= 1
                    continue
                }
                marksRemaining = 0
                if scalar == "\t", allowsTab {
                    tokens.append(Token(text: "\t", style: .tab))
                } else if scalar == " " {
                    tokens.append(Token(text: " ", style: .space))
                } else if Self.isUnsafe(scalar) || Self.isMark(category) {
                    tokens.append(Token(text: SandboxEscapeCard.marker(scalar), style: .marker))
                } else {
                    tokens.append(Token(text: String(scalar), style: scalar.isASCII ? .plain : .underline))
                    if Self.isLetterOrNumber(category) { marksRemaining = 2 }
                }
            }
            self.tokens = tokens
        }

        private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.properties.isDefaultIgnorableCodePoint || scalar.properties.isNoncharacterCodePoint
                || scalar.value == 0x2800 { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return true
            case .spaceSeparator: return scalar != " "
            default: return false
            }
        }

        private static func isMark(_ category: Unicode.GeneralCategory) -> Bool {
            switch category {
            case .nonspacingMark, .spacingMark, .enclosingMark: true
            default: false
            }
        }

        private static func isLetterOrNumber(_ category: Unicode.GeneralCategory) -> Bool {
            switch category {
            case .lowercaseLetter, .uppercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }
    }

    struct AlwaysPrograms: Decodable, Equatable, Sendable {
        let projectRoot: String
        let programs: [String]
        let worktrees: [String]?

        private enum CodingKeys: String, CodingKey {
            case projectRoot = "project_root"
            case programs, worktrees
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            projectRoot = try values.decode(String.self, forKey: .projectRoot)
            programs = try values.decode([String].self, forKey: .programs)
            // Only an absent key means no checkbox. Null is not a worktree list.
            worktrees = values.contains(.worktrees) ? try values.decode([String].self, forKey: .worktrees) : nil
        }

        var isFaithful: Bool { refusalNote == nil }

        var refusalNote: String? {
            let otherFolders = worktrees ?? []
            let paths = [projectRoot] + programs + otherFolders
            if paths.contains(where: { CodeText($0).hasMarkers }) { return SandboxEscapeCard.cannotShowAlwaysPrograms }
            guard !programs.isEmpty, worktrees?.isEmpty != true, paths.allSatisfy(Self.isPlainPath),
                  Set(programs.map { Data($0.utf8) }).count == programs.count,
                  Set(otherFolders.map { Data($0.utf8) }).count == otherFolders.count,
                  !otherFolders.contains(where: { $0.utf8.elementsEqual(projectRoot.utf8) })
            else { return SandboxEscapeCard.notPlainAlwaysPaths }
            return nil
        }

        /// An absolute path below its root, in which no name is missing or
        /// stands for another folder.
        private static func isPlainPath(_ text: String) -> Bool {
            let path = ComputerPath(text)
            return path.isAbsolute && path.names.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            func equalPaths(_ a: [String], _ b: [String]) -> Bool {
                a.elementsEqual(b) { $0.utf8.elementsEqual($1.utf8) }
            }
            return lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
                && equalPaths(lhs.programs, rhs.programs)
                && (lhs.worktrees == nil) == (rhs.worktrees == nil)
                && equalPaths(lhs.worktrees ?? [], rhs.worktrees ?? [])
        }
    }

    struct Request: Decodable, Equatable, Sendable {
        enum Level: String, Decodable, Sendable {
            case credentials, standard, strict
        }

        let command: String
        let callKey: String
        let expiresInMs: Int64
        let cwd: String
        let shell: String
        let level: Level
        let background: Bool
        let reason: String
        let alwaysPrograms: AlwaysPrograms?

        private enum CodingKeys: String, CodingKey {
            case command, cwd, shell, background, reason
            case callKey = "call_key"
            case expiresInMs = "expires_in_ms"
            case level = "escapes_level"
            case alwaysPrograms = "always_programs"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            command = try values.decode(String.self, forKey: .command)
            callKey = try values.decode(String.self, forKey: .callKey)
            expiresInMs = try values.decode(Int64.self, forKey: .expiresInMs)
            cwd = try values.decode(String.self, forKey: .cwd)
            shell = try values.decode(String.self, forKey: .shell)
            level = try values.decode(Level.self, forKey: .level)
            background = try values.decode(Bool.self, forKey: .background)
            reason = try values.decode(String.self, forKey: .reason)
            // An unreadable broader offer must not hide the one-run request.
            alwaysPrograms = try? values.decode(AlwaysPrograms.self, forKey: .alwaysPrograms)
        }

        static func read(_ wire: Any?) -> Self? {
            guard let object = wire as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: object)
            else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }

        var warning: String {
            "Runs outside the \(level.rawValue) sandbox, with full access to your logins and files."
        }

        var backgroundNote: String? { background ? SandboxEscapeCard.backgroundLine : nil }

        var commandLines: [String] { command.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }

        var codeCommand: [CodeText] { commandLines.map { CodeText($0, allowsTab: true) } }
        var codeFolder: CodeText { CodeText(cwd) }
        var codeShell: CodeText { CodeText(shell) }

        var isFaithful: Bool {
            !(codeCommand + [codeFolder, codeShell]).contains(where: \.hasMarkers)
                && SecretLocalUse.isSingleLineText(reason)
        }

        // This comparison protects the reviewed bytes across an asynchronous unlock.
        // Swift String equality alone treats canonically equivalent text as equal.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.command.utf8.elementsEqual(rhs.command.utf8)
                && lhs.callKey.utf8.elementsEqual(rhs.callKey.utf8)
                && lhs.expiresInMs == rhs.expiresInMs
                && lhs.cwd.utf8.elementsEqual(rhs.cwd.utf8)
                && lhs.shell.utf8.elementsEqual(rhs.shell.utf8)
                && lhs.reason.utf8.elementsEqual(rhs.reason.utf8)
                && lhs.level == rhs.level && lhs.background == rhs.background
                && lhs.alwaysPrograms == rhs.alwaysPrograms
        }
    }

    static let runOnceHint = "Tap again to run it"

    /// `name` is the Fonso's name as this phone shows it. Without one, the
    /// card's own label stands there.
    static func agentLine(_ subject: ElicitationRecord.Subject, name: String? = nil) -> String {
        subject.viaWorker ? "A worker of \(name ?? subject.label)" : name ?? subject.label
    }

    static func headerAgentLine(_ subject: ElicitationRecord.Subject, name: String? = nil) -> String {
        ElicitationCardPresentation.workerLine(subject) == nil ? name ?? subject.label : "\(name ?? subject.label) asks"
    }

    static func isExpired(_ record: ElicitationRecord, nowMs: Int64) -> Bool {
        record.expiresAtMs.map { $0 <= nowMs } ?? false
    }

    static func expiryLine(_ record: ElicitationRecord, now: Date) -> String? {
        guard record.state != ElicitationWireKeys.stateExpired,
              !record.isPending || !isExpired(record, nowMs: Int64(now.timeIntervalSince1970 * 1_000))
        else { return nil }
        return record.expiresAtMs.map {
            let date = Date(timeIntervalSince1970: Double($0) / 1_000)
            return "Expires at \(SendProblem.accountTime(date, now: now))."
        }
    }

    static func status(_ record: ElicitationRecord, local: ElicitationLocalState, nowMs: Int64) -> String? {
        if local == .settling { return "Checking your answer…" }
        if record.isPending, local == .none, isExpired(record, nowMs: nowMs) {
            return "Expired without an answer"
        }
        return ElicitationCardPresentation.outcomeLine(record, local: local)
    }

    static func choices(_ record: ElicitationRecord, nowMs: Int64) -> [Choice] {
        guard record.isSandboxEscape, record.isPending, !isExpired(record, nowMs: nowMs) else { return [] }
        var choices: [Choice] = []
        if record.expiresAtMs != nil, !record.inputsUnreadable,
           record.sandboxEscape?.isFaithful == true,
           record.option(id: Choice.runOnce.rawValue)?.effect.isGrant == true {
            choices.append(.runOnce)
            if record.sandboxEscape?.alwaysPrograms?.isFaithful == true,
               record.option(id: Choice.alwaysPrograms.rawValue)?.effect.isGrant == true {
                choices.append(.alwaysPrograms)
            }
        }
        if record.option(id: Choice.decline.rawValue)?.effect.isDecline == true {
            choices.append(.decline)
        }
        return choices
    }
}
