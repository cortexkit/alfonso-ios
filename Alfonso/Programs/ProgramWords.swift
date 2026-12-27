import Foundation

/// What is said about a program that a sign-in or a chat works only through. The words are the desktop's
/// dialog, with the computer's name in place of "this computer". What the desktop offers a button for and the
/// phone can't do (its settings, its updates, its check) is named with the place to do it.
enum ProgramWords {
    static let install = "Install"
    static let notNow = "Not now"
    static let close = "Close"
    static let done = "Done"
    static let tryAgain = "Try again"
    static let installMore = "Install…"
    /// For a program of the person's own that CortexKit doesn't use yet: it is there, and only what CortexKit adds is missing.
    static let setUp = "Set up"
    static let setUpMore = "Set up…"
    static let tryAgainMore = "Try again…"
    static let goesOn = "It goes on when you close this."
    static let starting = "Starting…"
    static let checking = "Checking…"

    struct Terms: Equatable {
        let name: String
        let url: URL
    }

    static func name(_ program: HarnessProgram) -> String {
        switch program {
        case .claudeCode: "Claude Code"
        case .antigravity: "Antigravity"
        case .openCode: "OpenCode 2"
        case .pi: "Pi"
        }
    }

    /// Whose terms apply to the program. OpenCode 2 and Pi have none to agree to.
    static func terms(_ program: HarnessProgram) -> Terms? {
        switch program {
        case .claudeCode: terms("Anthropic’s terms", "https://code.claude.com/docs/en/legal-and-compliance")
        case .antigravity: terms("Google’s terms", "https://antigravity.google/terms")
        case .openCode, .pi: nil
        }
    }

    private static func terms(_ name: String, _ address: String) -> Terms? {
        URL(string: address).map { Terms(name: name, url: $0) }
    }

    // MARK: The first page

    static func asks(_ program: HarnessProgram, on computer: String) -> String { "Install \(name(program)) on \(computer)?" }
    static func asksForOneThatWorks(_ program: HarnessProgram, on computer: String) -> String {
        "Install \([.antigravity, .openCode].contains(program) ? "an" : "a") \(name(program)) that works on \(computer)?"
    }
    static func isMissing(_ program: HarnessProgram, on computer: String) -> String { "\(name(program)) isn’t on \(computer)" }
    static func copyFails(_ program: HarnessProgram, on computer: String) -> String {
        "The copy of \(name(program)) on \(computer) doesn’t work"
    }

    static func why(_ program: HarnessProgram, on computer: String) -> String {
        let only = switch program {
        case .claudeCode: "Your Claude subscription works only through Claude Code, Anthropic’s own program."
        case .antigravity: "Your Google sign-in works only through Antigravity, Google’s own program."
        case .openCode: "Some chats run only in OpenCode 2."
        case .pi: "Some chats run only in Pi."
        }
        return "\(only) It isn’t on \(computer) yet."
    }

    static func downloads(_ computer: String, bytes: UInt64?) -> String {
        "\(computer) downloads a version that CortexKit has tested\(size(bytes)) and keeps it for itself."
    }

    static func asksToSetUp(_ program: HarnessProgram, on computer: String) -> String {
        "Set up your \(name(program)) on \(computer) for CortexKit?"
    }

    static func isUnused(_ row: ProgramRow, on computer: String) -> String {
        let version = served(row.version, limit: 40).map { " \($0)" } ?? ""
        return "\(name(row.program))\(version) is on \(computer), and CortexKit doesn’t use it yet."
    }

    static func adds(_ row: ProgramRow, on computer: String) -> String {
        "\(computer) downloads what CortexKit adds\(size(row.downloadBytes)) and keeps it for itself. Your \(name(row.program)) stays as it is."
    }

    private static func size(_ bytes: UInt64?) -> String {
        bytes.flatMap { $0 > 0 ? ", \(megabytes(total: $0)) MB," : nil } ?? ""
    }

    /// Why nothing can be installed for a program that is missing or doesn't work. CortexKit has no Pi of its own.
    static func cantInstall(_ row: ProgramRow, on computer: String) -> String {
        guard row.program == .pi else { return "\(computer) has no list of tested versions yet." }
        return row.state == .needsUpdate ? "Update Pi on \(computer) first." : "CortexKit uses the Pi that you install on \(computer)."
    }

    /// "Your Claude Code 2.1.9 doesn’t work with CortexKit: ‹reason›."
    static func doesntWork(_ row: ProgramRow) -> String {
        let whose = row.source == "thalamus" ? "CortexKit’s" : "Your"
        let version = served(row.version, limit: 40).map { " \($0)" } ?? ""
        return doesntWork("\(whose) \(name(row.program))\(version)", reason: row.reason)
    }

    static func settingsCopyFails(_ program: HarnessProgram, reason: String?, on computer: String) -> String {
        doesntWork("The \(name(program)) named in the settings", reason: reason) + " Open the settings in Alfonso on \(computer)."
    }

    private static func doesntWork(_ what: String, reason: String?) -> String {
        var reason = served(reason, limit: 200) ?? ""
        while reason.hasSuffix(".") { reason.removeLast() }
        return reason.isEmpty ? "\(what) doesn’t work with CortexKit." : "\(what) doesn’t work with CortexKit: \(reason)."
    }

    /// Text from the computer as it may stand on the screen: one line, of limited length, and without the
    /// characters that turn the direction of what stands beside it.
    static func served(_ text: String?, limit: Int) -> String? {
        text.flatMap { PushPayloadReader.displayText($0, limit: limit) }
    }

    // MARK: While it runs

    static func installs(_ program: HarnessProgram, on computer: String, setsUp: Bool) -> String {
        "\(setsUp ? "Setting up" : "Installing") \(name(program)) on \(computer)…"
    }
    static func waiting(for computer: String) -> String { "Waiting for \(computer)…" }

    /// How far an installation is, in words and as a share for the bar. Without a total the share isn't known.
    static func progress(received: UInt64?, total: UInt64?) -> (words: String, share: Double?) {
        let received = received ?? 0
        guard received > 0 else { return (starting, 0) }
        guard let total, total > 0 else { return ("\(received / 1_000_000) MB", nil) }
        if received >= total { return (checking, 1) }
        return ("\(received / 1_000_000) of \(megabytes(total: total)) MB", Double(received) / Double(total))
    }

    /// Whole megabytes, rounded up, so a size never reads as 0.
    private static func megabytes(total bytes: UInt64) -> UInt64 { bytes / 1_000_000 + (bytes % 1_000_000 == 0 ? 0 : 1) }

    // MARK: How it ended

    static func isReady(_ program: HarnessProgram, on computer: String) -> String { "\(name(program)) is ready on \(computer)" }

    static func nowPossible(_ program: HarnessProgram) -> String {
        switch program {
        case .claudeCode: "Your Claude models can be used now."
        case .antigravity: "Your Google models can be used now."
        case .openCode, .pi: "Chats can run in it now."
        }
    }

    static func couldnt(_ program: HarnessProgram, on computer: String?) -> String {
        "\(name(program)) couldn’t be \(program == .pi ? "set up" : "installed")" + (computer.map { " on \($0)" } ?? "")
    }

    static func failure(_ row: ProgramRow, on computer: String) -> String {
        switch row.failure {
        case .downloadFailed where row.connection != nil: noConnection(row.connection!, on: computer)
        case .downloadFailed: "The download didn’t finish. Check \(computer)’s internet connection, then try again."
        case .checksumMismatch: "What arrived isn’t the version CortexKit tested, so it wasn’t installed. Try again."
        case .diskFull: "\(computer)’s disk is full. Make some room, then try again."
        // Nothing is downloaded for a copy of the person's own. The computer's own words, shown below, say what is wrong with it.
        case .doesntStart where row.source == "person", .unnamed where row.source == "person": "The copy of \(name(row.program)) on \(computer) can’t be used."
        case .doesntStart: "It was downloaded, but it doesn’t start on \(computer)."
        case .tookTooLong: "\(name(row.program)) didn’t answer in time on \(computer). Close other programs there, then try again."
        case .unsafePath: recordDamaged(computer)
        case .other, .unnamed: wentWrong(computer)
        }
    }

    /// Something stood between the computer and the publisher. What helps differs for each.
    private static func noConnection(_ trouble: ProgramRow.ConnectionTrouble, on computer: String) -> String {
        switch trouble {
        case .proxyUnreachable: "The proxy of \(computer) doesn’t answer. Check its network or its proxy settings, then try again."
        case .proxyRefused: "The proxy of \(computer) doesn’t let it download this. Whoever runs that network can allow it."
        case .proxyWantsSignIn: "The proxy of \(computer) wants a sign-in. Add it to the proxy settings of that computer."
        case .untrusted: "The connection of \(computer) isn’t trusted. A company network or an antivirus program may be inspecting it."
        case .expired: "The certificate on the connection has expired. Check the date and time of \(computer)."
        case .wrongHost: "Something else answered in place of the download. Check the network of \(computer), for example for a sign-in page."
        }
    }

    static func isOff(_ program: HarnessProgram, on computer: String) -> String { "\(name(program)) is switched off on \(computer)" }
    static func switchOn(_ computer: String) -> String {
        "Switch it on in Alfonso on \(computer), in the settings under Third-Party Harnesses."
    }

    static func wentWrong(_ computer: String) -> String { "Something went wrong on \(computer). Try again." }
    static func recordDamaged(_ computer: String) -> String {
        "CortexKit can’t read its record of installed programs. Check CortexKit in Alfonso on \(computer)."
    }

    // MARK: When it couldn't start

    static func installThere(_ computer: String) -> String { "Install it in Alfonso on \(computer)." }
    static func notReached(_ computer: String) -> String { "Not installed. Couldn’t reach \(computer)." }
    static func nothingStarted(_ computer: String) -> String { "\(computer) didn’t answer, and nothing was installed." }
    static func mayRun(_ program: HarnessProgram, on computer: String) -> String {
        "\(computer) didn’t answer, so \(name(program)) may be installing already. Trying again doesn’t start it twice."
    }
    static let notVerified = "Not installed. \(VerificationWords.incomplete)"
    static func cantReach(_ computer: String) -> String { "Can’t reach \(computer)" }
    static func isntAnswering(_ computer: String) -> String { SignInsWords.sourceOffline(computer) }
}

/// A page of the sheet that installs a program, worked out from what the computer said last.
struct ProgramPage: Equatable {
    enum Kind: Equatable {
        /// Nothing is known yet.
        case waits
        case asks, runs, ready, failed, cantStart
        /// The computer couldn't be asked how the program stands.
        case unreachable
    }

    enum Action: Equatable {
        case install, close
        /// Asks the computer again how the program stands. Installs nothing.
        case readAgain
    }

    struct Button: Equatable {
        let title: String
        let action: Action
        var isMain = false
    }

    let kind: Kind
    let title: String
    var paragraphs: [String] = []
    /// Whose terms apply, said at the end of the last paragraph.
    var terms: ProgramWords.Terms? = nil
    /// What came of the last press, over the buttons of a page that asks again.
    var notice: String? = nil
    /// The computer's own words, in quiet type.
    var served: String? = nil
    /// From top to bottom.
    var buttons: [Button]

    private static let close = Button(title: ProgramWords.close, action: .close)
    private static let again = Button(title: ProgramWords.tryAgain, action: .install, isMain: true)
}

extension ProgramPage {
    /// What a page is worked out from.
    struct Facts: Equatable {
        var row: ProgramRow?
        var isSending = false
        var trouble: ComputerPrograms.Trouble?
        var offersInstalling: Bool? = true
        var isUnanswered = false
        /// The computer was asked since the sheet came into sight.
        var isChecked = true
    }

    init(_ program: HarnessProgram, on computer: String, _ facts: Facts) {
        if facts.isSending || facts.row?.state == .installing {
            self = Self.runs(program, computer, facts)
            return
        }
        switch facts.trouble {
        case .refused(let code, let message)?:
            self = Self.refused(program, computer, code: code, message: message)
            return
        case .asksAlready?:
            self = Self.stopped(program, computer, "\(computer) is waiting for your answer to an earlier question. Answer that first, then try again.")
            return
        case .notSent?:
            self = Self.stopped(program, computer, ProgramWords.notReached(computer))
            return
        case .nothingStarted?:
            self = Self.stopped(program, computer, ProgramWords.nothingStarted(computer))
            return
        case .unknown?:
            self = Self.stopped(program, computer, ProgramWords.mayRun(program, on: computer))
            return
        case .notVerified?, nil:
            break
        }
        if facts.offersInstalling == false {
            self = Self.elsewhere(program, computer)
            return
        }
        // "Ready" from an earlier look may no longer hold, so it waits for this one.
        guard let row = facts.row, row.state != .ready || (facts.isChecked && !facts.isUnanswered) else {
            if !facts.isChecked {
                self = ProgramPage(kind: .waits, title: "\(ProgramWords.name(program)) on \(computer)", buttons: [Self.close])
            } else if facts.isUnanswered {
                self = ProgramPage(kind: .unreachable, title: ProgramWords.cantReach(computer),
                                   paragraphs: [ProgramWords.isntAnswering(computer)],
                                   buttons: [Button(title: ProgramWords.tryAgain, action: .readAgain, isMain: true), Self.close])
            } else {
                self = Self.elsewhere(program, computer)
            }
            return
        }
        if row.isSwitchedOff {
            self = ProgramPage(kind: .cantStart, title: ProgramWords.isOff(program, on: computer),
                               paragraphs: [ProgramWords.switchOn(computer)], buttons: [Self.close])
            return
        }
        if row.settingsCopyFails {
            self = ProgramPage(kind: .cantStart, title: ProgramWords.couldnt(program, on: computer),
                               paragraphs: [ProgramWords.settingsCopyFails(program, reason: row.reason, on: computer)],
                               buttons: [Self.close])
            return
        }
        let notice = facts.trouble == .notVerified ? ProgramWords.notVerified : nil
        switch row.state {
        case .ready:
            self = ProgramPage(kind: .ready, title: ProgramWords.isReady(program, on: computer),
                               paragraphs: [ProgramWords.nowPossible(program)],
                               buttons: [Button(title: ProgramWords.done, action: .close, isMain: true)])
        case .failed where notice == nil:
            self = Self.failed(row, computer)
        case .notInstalled, .needsUpdate, .failed:
            self = Self.asks(row, computer, notice: notice)
        case .installing:
            self = Self.runs(program, computer, facts)
        case .unknown:
            self = Self.elsewhere(program, computer)
        }
    }

    private static func runs(_ program: HarnessProgram, _ computer: String, _ facts: Facts) -> ProgramPage {
        let setsUp = facts.row.map { $0.isOwnUnused || $0.isSettingUp } ?? false
        return ProgramPage(kind: .runs, title: ProgramWords.installs(program, on: computer, setsUp: setsUp),
                    paragraphs: (facts.isUnanswered ? [ProgramWords.isntAnswering(computer)] : []) + [ProgramWords.goesOn], buttons: [close])
    }

    private static func asks(_ row: ProgramRow, _ computer: String, notice: String?) -> ProgramPage {
        let program = row.program
        if row.isOwnUnused, row.canInstall {
            return ProgramPage(
                kind: .asks, title: ProgramWords.asksToSetUp(program, on: computer),
                paragraphs: [ProgramWords.isUnused(row, on: computer), ProgramWords.adds(row, on: computer)],
                terms: ProgramWords.terms(program), notice: notice,
                buttons: [Button(title: ProgramWords.setUp, action: .install, isMain: true),
                          Button(title: ProgramWords.notNow, action: .close)])
        }
        let isBroken = row.state == .needsUpdate
        let why = isBroken ? ProgramWords.doesntWork(row) : ProgramWords.why(program, on: computer)
        guard row.canInstall else {
            return ProgramPage(
                kind: .cantStart,
                title: isBroken ? ProgramWords.copyFails(program, on: computer) : ProgramWords.isMissing(program, on: computer),
                paragraphs: [why, ProgramWords.cantInstall(row, on: computer)], buttons: [close])
        }
        // CortexKit replaces its own copy and leaves anybody else's alone.
        let staysAsItIs = isBroken && row.source != "thalamus" ? " Yours stays as it is." : ""
        return ProgramPage(
            kind: .asks,
            title: isBroken ? ProgramWords.asksForOneThatWorks(program, on: computer) : ProgramWords.asks(program, on: computer),
            paragraphs: [why, ProgramWords.downloads(computer, bytes: row.downloadBytes) + staysAsItIs],
            terms: ProgramWords.terms(program), notice: notice,
            buttons: [Button(title: ProgramWords.install, action: .install, isMain: true),
                      Button(title: ProgramWords.notNow, action: .close)])
    }

    private static func failed(_ row: ProgramRow, _ computer: String) -> ProgramPage {
        let canHelp = row.canInstall && row.failure != .unsafePath
        return ProgramPage(
            kind: .failed, title: ProgramWords.couldnt(row.program, on: computer),
            paragraphs: [ProgramWords.failure(row, on: computer)] + (row.canInstall ? [] : [ProgramWords.cantInstall(row, on: computer)]),
            served: ProgramWords.served(row.reason, limit: 300), buttons: canHelp ? [again, close] : [close])
    }

    private static func stopped(_ program: HarnessProgram, _ computer: String, _ sentence: String, served: String? = nil,
                                canHelp: Bool = true) -> ProgramPage {
        ProgramPage(kind: .cantStart, title: ProgramWords.couldnt(program, on: computer), paragraphs: [sentence],
                    served: served, buttons: canHelp ? [again, close] : [close])
    }

    /// Nothing is offered here, so the sheet says where it is done.
    private static func elsewhere(_ program: HarnessProgram, _ computer: String) -> ProgramPage {
        stopped(program, computer, ProgramWords.installThere(computer), canHelp: false)
    }

    /// The computer's refusal, told apart by its code alone.
    private static func refused(_ program: HarnessProgram, _ computer: String, code: String, message: String?) -> ProgramPage {
        let name = ProgramWords.name(program)
        return switch code {
        case "no_list", "not_listed":
            stopped(program, computer, "CortexKit doesn’t have its list of tested versions yet. "
                + "Check \(computer)’s internet connection, then try again.")
        // Why the list is no good is in the computer's own sentence, with the date.
        case "list_expired", "clock_wrong":
            stopped(program, computer, ProgramWords.served(message, limit: 300) ?? ProgramWords.wentWrong(computer))
        case "busy":
            stopped(program, computer, "\(name) is in use right now. Try again in a moment.")
        case "update_required":
            stopped(program, computer, "This needs a newer CortexKit. Open Updates in Alfonso on \(computer).", canHelp: false)
        case "unsupported_platform":
            stopped(program, computer, "There is no \(name) for this kind of computer.", canHelp: false)
        case "unsupported_harness":
            stopped(program, computer, "CortexKit can’t install it in this version yet.", canHelp: false)
        case "harness_broken":
            stopped(program, computer, ProgramWords.settingsCopyFails(program, reason: message, on: computer), canHelp: false)
        case "list_damaged", "install_state_damaged", "unsafe_path":
            stopped(program, computer, ProgramWords.recordDamaged(computer), canHelp: false)
        case "caller_forbidden":
            elsewhere(program, computer)
        default:
            stopped(program, computer, ProgramWords.wentWrong(computer), served: ProgramWords.served(message, limit: 300))
        }
    }
}

/// The line under a sign-in whose program isn't ready on a computer.
struct ProgramLine: Equatable {
    let program: HarnessProgram
    let words: String
    /// The button that opens the sheet, where installing can help.
    var button: String? = nil
    /// An installation runs, so `words` go on changing (`installing`).
    var isInstalling = false

    /// Nil where there is nothing to say: the program is ready, or in a state this app doesn't know.
    /// `namesComputer` is for a sign-in that stands on several computers, with a line for each.
    init?(_ row: ProgramRow, isSending: Bool, on computer: String, namesComputer: Bool) {
        program = row.program
        let name = ProgramWords.name(program)
        if isSending || row.state == .installing {
            words = Self.installing(program, on: namesComputer ? computer : nil, received: nil, total: row.totalBytes,
                                    setsUp: row.isOwnUnused || row.isSettingUp)
            isInstalling = true
            return
        }
        if row.isSwitchedOff {
            words = "\(ProgramWords.isOff(program, on: computer)). \(ProgramWords.switchOn(computer))"
            return
        }
        if row.settingsCopyFails {
            words = "The \(name) named in the settings of \(computer) doesn’t work."
            return
        }
        let noList = row.canInstall ? "" : " \(ProgramWords.cantInstall(row, on: computer))"
        let offers = { (title: String) in row.isInstallable ? title : nil }
        switch row.state {
        case .ready, .installing, .unknown:
            return nil
        case .notInstalled where row.isOwnUnused:
            words = "Needs \(name), and yours on \(computer) isn’t set up for CortexKit yet."
            button = offers(ProgramWords.setUpMore)
        case .notInstalled:
            words = "Needs \(name), which isn’t on \(computer).\(noList)"
            button = offers(ProgramWords.installMore)
        case .needsUpdate:
            words = "\(ProgramWords.copyFails(program, on: computer)).\(noList)"
            button = offers(ProgramWords.installMore)
        case .failed:
            words = "\(ProgramWords.couldnt(program, on: namesComputer ? computer : nil)).\(noList)"
            button = offers(ProgramWords.tryAgainMore)
        }
    }

    /// "Installing Claude Code, 84 of 231 MB"
    static func installing(_ program: HarnessProgram, on computer: String?, received: UInt64?, total: UInt64?,
                           setsUp: Bool) -> String {
        let what = "\(setsUp ? "Setting up" : "Installing") \(ProgramWords.name(program))" + (computer.map { " on \($0)" } ?? "")
        return switch ProgramWords.progress(received: received, total: total).words {
        case ProgramWords.starting: "\(what)…"
        case ProgramWords.checking: "\(what), almost done"
        case let far: "\(what), \(far)"
        }
    }
}
