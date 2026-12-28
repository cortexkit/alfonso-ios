import Foundation
import SignedKit
import SubcFed

/// What is said about a program that a sign-in or a chat works only through. The words are the desktop's
/// dialog, with the computer's name in place of "this computer". What the desktop offers a button for and the
/// phone can't do (its settings, its updates, its check) is named with the place to do it.
enum ProgramWords {
    static let install = String(localized: .Programs.pkgYesBaseInstall)
    static let notNow = String(localized: .Programs.notNow)
    static let close = String(localized: .Programs.verifyClose)
    static let done = String(localized: .Programs.doneCommand)
    static let tryAgain = String(localized: .Programs.tryAgain)
    static let installMore = String(localized: .Programs.programInstallOpens)
    /// For a program of the person's own that CortexKit doesn't use yet: it is there, and only what CortexKit adds is missing.
    static let setUp = String(localized: .Programs.programSetUp)
    static let setUpMore = String(localized: .Programs.programSetUpOpens)
    static let tryAgainMore = String(localized: .Programs.programTryAgainOpens)
    static let goesOn = String(localized: .Programs.programGoesOnClosed)
    static let starting = String(localized: .Programs.programStarting)
    static let checking = String(localized: .Programs.foldersChecking)

    struct Terms: Equatable {
        let name: String
        /// The sentence that ends the paragraph. The words of `name` in it become the link.
        let sentence: String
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
        case .claudeCode: terms(.Programs.programTermsAnthropic, .Programs.programTermsAnthropicApply,
                                "https://code.claude.com/docs/en/legal-and-compliance")
        case .antigravity: terms(.Programs.programTermsGoogle, .Programs.programTermsGoogleApply, "https://antigravity.google/terms")
        case .openCode, .pi: nil
        }
    }

    private static func terms(_ name: LocalizedStringResource, _ sentence: LocalizedStringResource, _ address: String) -> Terms? {
        URL(string: address).map { Terms(name: String(localized: name), sentence: String(localized: sentence), url: $0) }
    }

    // MARK: The first page

    static func asks(_ program: HarnessProgram, on computer: String) -> String { String(localized: .Programs.programAskInstall(program: name(program), computer: computer)) }
    static func asksForOneThatWorks(_ program: HarnessProgram, on computer: String) -> String {
        [.antigravity, .openCode].contains(program)
            ? String(localized: .Programs.programAskInstallWorkingVowel(program: name(program), computer: computer))
            : String(localized: .Programs.programAskInstallWorking(program: name(program), computer: computer))
    }
    static func isMissing(_ program: HarnessProgram, on computer: String) -> String { String(localized: .Programs.programMissingTitle(program: name(program), computer: computer)) }
    static func copyFails(_ program: HarnessProgram, on computer: String) -> String {
        String(localized: .Programs.programCopyFailsTitle(program: name(program), computer: computer))
    }

    static func why(_ program: HarnessProgram, on computer: String) -> String {
        let only = switch program {
        case .claudeCode: String(localized: .Programs.programOnlyClaude)
        case .antigravity: String(localized: .Programs.programOnlyGoogle)
        case .openCode: String(localized: .Programs.programOnlyOpencode)
        case .pi: String(localized: .Programs.programOnlyPi)
        }
        return "\(only) \(String(localized: .Programs.programNotThereYet(computer: computer)))"
    }

    static func downloads(_ computer: String, bytes: UInt64?) -> String {
        guard let amount = size(bytes) else { return String(localized: .Programs.programDownload(computer: computer)) }
        return String(localized: .Programs.programDownloadSize(computer: computer, size: amount))
    }

    static func asksToSetUp(_ program: HarnessProgram, on computer: String) -> String {
        String(localized: .Programs.programAskSetUp(program: name(program), computer: computer))
    }

    static func isUnused(_ row: ProgramRow, on computer: String) -> String {
        String(localized: .Programs.programUnused(program: nameWithVersion(row), computer: computer))
    }

    static func adds(_ row: ProgramRow, on computer: String) -> String {
        let adds = if let amount = size(row.downloadBytes) {
            String(localized: .Programs.programAddsSize(computer: computer, size: amount))
        } else { String(localized: .Programs.programAdds(computer: computer)) }
        return "\(adds) \(String(localized: .Programs.programYoursStaysNamed(program: name(row.program))))"
    }

    private static func size(_ bytes: UInt64?) -> String? {
        bytes.flatMap { $0 > 0 ? String(megabytes(total: $0)) : nil }
    }

    /// "Claude Code 2.1.9", or the name alone.
    private static func nameWithVersion(_ row: ProgramRow) -> String {
        [name(row.program), served(row.version, limit: 40)].compactMap(\.self).joined(separator: " ")
    }

    /// Why nothing can be installed for a program that is missing or doesn't work. CortexKit has no Pi of its own.
    static func cantInstall(_ row: ProgramRow, on computer: String) -> String {
        guard row.program == .pi else { return String(localized: .Programs.programNoList(computer: computer)) }
        return row.state == .needsUpdate ? String(localized: .Programs.programUpdatePi(computer: computer)) : String(localized: .Programs.programOwnPi(computer: computer))
    }

    /// A reason in the app's words: what happened, and what the person can do. Nil without causes, or with one that this app doesn't know.
    struct Cause: Equatable {
        let says: String
        let help: String?

        init?(_ causes: FedJSONValue?, on computer: String) {
            guard let causes, let kept = Trouble.Causes(detail: .object(.init(["causes": causes])), message: nil),
                  let first = Trouble(kept, module: HarnessInstallWire.moduleID, on: computer)?.first, first.isKnown else { return nil }
            says = CauseText().string(first.says)
            help = first.help.map { CauseText().string($0) }
        }

        var sentences: [String] { [says, help].compactMap(\.self) }
    }

    /// "Your Claude Code 2.1.9 doesn’t work with CortexKit: ‹reason›." With a known cause, that is a sentence of its own.
    static func doesntWork(_ row: ProgramRow, on computer: String) -> String {
        let program = nameWithVersion(row)
        if let cause = Cause(row.causes, on: computer) {
            let fails = row.source == "thalamus" ? String(localized: .Programs.programCortexkitCopyFails(program: program))
                : String(localized: .Programs.programYourCopyFails(program: program))
            return "\(fails) \(cause.says)"
        }
        return switch (row.source == "thalamus", inSentence(row.reason)) {
        case let (true, reason?): String(localized: .Programs.programCortexkitCopyFailsWhy(program: program, reason: reason))
        case (true, nil): String(localized: .Programs.programCortexkitCopyFails(program: program))
        case let (false, reason?): String(localized: .Programs.programYourCopyFailsWhy(program: program, reason: reason))
        case (false, nil): String(localized: .Programs.programYourCopyFails(program: program))
        }
    }

    static func settingsCopyFails(_ program: HarnessProgram, reason: String?, causes: FedJSONValue?, on computer: String) -> String {
        let fails = if let cause = Cause(causes, on: computer) {
            "\(String(localized: .Programs.programSettingsCopyFails(program: name(program)))) \(cause.says)"
        } else if let reason = inSentence(reason) {
            String(localized: .Programs.programSettingsCopyFailsWhy(program: name(program), reason: reason))
        } else { String(localized: .Programs.programSettingsCopyFails(program: name(program))) }
        return "\(fails) \(String(localized: .Programs.programOpenSettings(computer: computer)))"
    }

    /// The computer's reason without its own full stop, for a sentence that ends with it.
    private static func inSentence(_ reason: String?) -> String? {
        var reason = served(reason, limit: 200) ?? ""
        while reason.hasSuffix(".") { reason.removeLast() }
        return reason.isEmpty ? nil : reason
    }

    /// Text from the computer as it may stand on the screen: one line, of limited length, and without the
    /// characters that turn the direction of what stands beside it.
    static func served(_ text: String?, limit: Int) -> String? {
        text.flatMap { PushPayloadReader.displayText($0, limit: limit) }
    }

    // MARK: While it runs

    static func installs(_ program: HarnessProgram, on computer: String, setsUp: Bool) -> String {
        ProgramLine.installing(program, on: computer, .starting, setsUp: setsUp)
    }
    static func waiting(for computer: String) -> String { String(localized: .Programs.pairingWaiting(computer: computer)) }

    /// How far an installation is. `amount` holds the megabytes, such as "84 of 231 MB".
    enum Stage: Equatable {
        case starting, amount(String), checking
    }

    static func stage(received: UInt64?, total: UInt64?) -> Stage {
        let received = received ?? 0
        guard received > 0 else { return .starting }
        guard let total, total > 0 else { return .amount(String(localized: .Programs.sizeMb(count: String(received / 1_000_000)))) }
        if received >= total { return .checking }
        return .amount(String(localized: .Programs.programProgress(received: String(received / 1_000_000), total: String(megabytes(total: total)))))
    }

    /// The same in words under a bar, and as a share for it. Without a total the share isn't known.
    static func progress(received: UInt64?, total: UInt64?) -> (words: String, share: Double?) {
        switch stage(received: received, total: total) {
        case .starting: (starting, 0)
        case .checking: (checking, 1)
        case .amount(let words): (words, total.flatMap { $0 > 0 ? Double(received ?? 0) / Double($0) : nil })
        }
    }

    /// Whole megabytes, rounded up, so a size never reads as 0.
    private static func megabytes(total bytes: UInt64) -> UInt64 { bytes / 1_000_000 + (bytes % 1_000_000 == 0 ? 0 : 1) }

    // MARK: How it ended

    static func isReady(_ program: HarnessProgram, on computer: String) -> String { String(localized: .Programs.programReady(program: name(program), computer: computer)) }

    static func nowPossible(_ program: HarnessProgram) -> String {
        switch program {
        case .claudeCode: String(localized: .Programs.programNowClaude)
        case .antigravity: String(localized: .Programs.programNowGoogle)
        case .openCode, .pi: String(localized: .Programs.programNowChats)
        }
    }

    static func couldnt(_ program: HarnessProgram, on computer: String) -> String {
        program == .pi ? String(localized: .Programs.programNotSetUpTitle(program: name(program), computer: computer))
            : String(localized: .Programs.programNotInstalledTitle(program: name(program), computer: computer))
    }

    static func failure(_ row: ProgramRow, on computer: String) -> String {
        switch row.failure {
        case .downloadFailed where row.connection != nil: noConnection(row.connection!, on: computer)
        case .downloadFailed: String(localized: .Programs.programFailedDownload(computer: computer))
        case .checksumMismatch: String(localized: .Programs.programFailedWrongFile)
        case .diskFull: String(localized: .Programs.programFailedDiskFull(computer: computer))
        // Nothing is downloaded for a copy of the person's own. The computer's own words, shown below, say what is wrong with it.
        case .doesntStart where row.source == "person", .unnamed where row.source == "person": String(localized: .Programs.programFailedOwnCopy(program: name(row.program), computer: computer))
        case .doesntStart: String(localized: .Programs.programFailedDoesntStart(computer: computer))
        case .tookTooLong: String(localized: .Programs.programFailedTooSlow(program: name(row.program), computer: computer))
        case .unsafePath: recordDamaged(computer)
        case .other, .unnamed: wentWrong(computer)
        }
    }

    /// Something stood between the computer and the publisher. What helps differs for each.
    private static func noConnection(_ trouble: ProgramRow.ConnectionTrouble, on computer: String) -> String {
        switch trouble {
        case .proxyUnreachable: String(localized: .Programs.programProxyUnreachable(computer: computer))
        case .proxyRefused: String(localized: .Programs.programProxyRefused(computer: computer))
        case .proxyWantsSignIn: String(localized: .Programs.programProxySignIn(computer: computer))
        case .untrusted: String(localized: .Programs.programConnectionUntrusted(computer: computer))
        case .expired: String(localized: .Programs.programConnectionExpired(computer: computer))
        case .wrongHost: String(localized: .Programs.programConnectionWrongHost(computer: computer))
        }
    }

    static func isOff(_ program: HarnessProgram, on computer: String) -> String { String(localized: .Programs.programsSwitchedOff(program: name(program), computer: computer)) }
    static func switchOn(_ computer: String) -> String {
        String(localized: .Programs.programsSwitchOn(computer: computer))
    }

    static func wentWrong(_ computer: String) -> String { String(localized: .Programs.programWentWrong(computer: computer)) }
    static func recordDamaged(_ computer: String) -> String {
        String(localized: .Programs.programRecordDamaged(computer: computer))
    }

    // MARK: When it couldn't start

    static func installThere(_ computer: String) -> String { String(localized: .Programs.programInstallThere(computer: computer)) }
    static func notReached(_ computer: String) -> String { String(localized: .Programs.programNotReached(computer: computer)) }
    static func nothingStarted(_ computer: String) -> String { String(localized: .Programs.programNothingStarted(computer: computer)) }
    static func mayRun(_ program: HarnessProgram, on computer: String) -> String {
        String(localized: .Programs.programMayRun(computer: computer, program: name(program)))
    }
    static let notVerified = "\(String(localized: .Programs.programNothingInstalled)) \(VerificationWords.incomplete)"
    static func cantReach(_ computer: String) -> String { String(localized: .Programs.programCantReachTitle(computer: computer)) }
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
        case .refused(let code, let message, let causes)?:
            self = Self.refused(program, computer, code: code, message: message, causes: causes)
            return
        case .asksAlready?:
            self = Self.stopped(program, computer, String(localized: .Programs.programAsksAlready(computer: computer)))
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
                self = ProgramPage(kind: .waits, title: String(localized: .Programs.programWaitsTitle(program: ProgramWords.name(program), computer: computer)), buttons: [Self.close])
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
                               paragraphs: [ProgramWords.settingsCopyFails(program, reason: row.reason, causes: row.causes, on: computer)],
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
        let why = isBroken ? ProgramWords.doesntWork(row, on: computer) : ProgramWords.why(program, on: computer)
        guard row.canInstall else {
            return ProgramPage(
                kind: .cantStart,
                title: isBroken ? ProgramWords.copyFails(program, on: computer) : ProgramWords.isMissing(program, on: computer),
                paragraphs: [why, ProgramWords.cantInstall(row, on: computer)], buttons: [close])
        }
        // CortexKit replaces its own copy and leaves anybody else's alone.
        let staysAsItIs = isBroken && row.source != "thalamus" ? " \(String(localized: .Programs.programYoursStays))" : ""
        return ProgramPage(
            kind: .asks,
            title: isBroken ? ProgramWords.asksForOneThatWorks(program, on: computer) : ProgramWords.asks(program, on: computer),
            paragraphs: [why, ProgramWords.downloads(computer, bytes: row.downloadBytes) + staysAsItIs],
            terms: ProgramWords.terms(program), notice: notice,
            buttons: [Button(title: ProgramWords.install, action: .install, isMain: true),
                      Button(title: ProgramWords.notNow, action: .close)])
    }

    private static func failed(_ row: ProgramRow, _ computer: String) -> ProgramPage {
        let canHelp = row.canInstall && row.failure != .unsafePath, cause = ProgramWords.Cause(row.causes, on: computer)
        var why = [ProgramWords.failure(row, on: computer)]
        if let cause {
            switch row.failure {
            // The sentence about the person's own copy leaves what is wrong with it to the reason below it.
            case .doesntStart where row.source == "person", .unnamed where row.source == "person": why.append(cause.says)
            case .other, .unnamed: why = cause.sentences
            // The app's own sentence says the same as the cause.
            default: break
            }
        }
        return ProgramPage(
            kind: .failed, title: ProgramWords.couldnt(row.program, on: computer),
            paragraphs: why + (row.canInstall ? [] : [ProgramWords.cantInstall(row, on: computer)]),
            served: cause == nil ? ProgramWords.served(row.reason, limit: 300) : nil, buttons: canHelp ? [again, close] : [close])
    }

    private static func stopped(_ program: HarnessProgram, _ computer: String, _ sentences: String..., served: String? = nil,
                                canHelp: Bool = true) -> ProgramPage {
        stopped(program, computer, sentences, served: served, canHelp: canHelp)
    }

    private static func stopped(_ program: HarnessProgram, _ computer: String, _ sentences: [String], served: String? = nil,
                                canHelp: Bool = true) -> ProgramPage {
        ProgramPage(kind: .cantStart, title: ProgramWords.couldnt(program, on: computer), paragraphs: sentences,
                    served: served, buttons: canHelp ? [again, close] : [close])
    }

    /// Nothing is offered here, so the sheet says where it is done.
    private static func elsewhere(_ program: HarnessProgram, _ computer: String) -> ProgramPage {
        stopped(program, computer, ProgramWords.installThere(computer), canHelp: false)
    }

    /// The computer's refusal, told apart by its code alone.
    private static func refused(_ program: HarnessProgram, _ computer: String, code: String, message: String?,
                                causes: FedJSONValue?) -> ProgramPage {
        let name = ProgramWords.name(program), cause = ProgramWords.Cause(causes, on: computer)
        return switch code {
        case "no_list", "not_listed":
            stopped(program, computer, String(localized: .Programs.programListMissing(computer: computer)))
        // Why the list is no good, with the date, is in the cause, or in the computer's own sentence.
        case "list_expired", "clock_wrong":
            stopped(program, computer, cause?.sentences ?? [ProgramWords.served(message, limit: 300) ?? ProgramWords.wentWrong(computer)])
        case "busy":
            stopped(program, computer, String(localized: .Programs.programInUse(program: name)))
        case "update_required":
            stopped(program, computer, String(localized: .Programs.programNeedsNewer(computer: computer)), canHelp: false)
        case "unsupported_platform":
            stopped(program, computer, String(localized: .Programs.programNoPlatform(program: name)), canHelp: false)
        case "unsupported_harness":
            stopped(program, computer, String(localized: .Programs.programNotYet), canHelp: false)
        case "harness_broken":
            stopped(program, computer, ProgramWords.settingsCopyFails(program, reason: message, causes: causes, on: computer), canHelp: false)
        case "list_damaged", "install_state_damaged", "unsafe_path":
            stopped(program, computer, ProgramWords.recordDamaged(computer), canHelp: false)
        case "caller_forbidden":
            elsewhere(program, computer)
        default:
            stopped(program, computer, cause?.sentences ?? [ProgramWords.wentWrong(computer)],
                    served: cause == nil ? ProgramWords.served(message, limit: 300) : nil)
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
            words = "\(String(localized: .Programs.programLineSwitchedOff(program: name, computer: computer))) \(ProgramWords.switchOn(computer))"
            return
        }
        if row.settingsCopyFails {
            words = String(localized: .Programs.programLineSettingsCopy(program: name, computer: computer))
            return
        }
        let withoutList = { (words: String) in row.canInstall ? words : "\(words) \(ProgramWords.cantInstall(row, on: computer))" }
        let offers = { (title: String) in row.isInstallable ? title : nil }
        switch row.state {
        case .ready, .installing, .unknown:
            return nil
        case .notInstalled where row.isOwnUnused:
            words = String(localized: .Programs.programsNeedsSetup(name: name, computer: computer))
            button = offers(ProgramWords.setUpMore)
        case .notInstalled:
            words = withoutList(String(localized: .Programs.programLineMissing(program: name, computer: computer)))
            button = offers(ProgramWords.installMore)
        case .needsUpdate:
            words = withoutList(String(localized: .Programs.programLineCopyFails(program: name, computer: computer)))
            button = offers(ProgramWords.installMore)
        case .failed:
            let place = namesComputer ? computer : nil
            words = withoutList(program == .pi ? String(localized: .Programs.programLineNotSetUp(program: name, computer: place))
                : String(localized: .Programs.programLineNotInstalled(program: name, computer: place)))
            button = offers(ProgramWords.tryAgainMore)
        }
    }

    /// "Installing Claude Code, 84 of 231 MB"
    static func installing(_ program: HarnessProgram, on computer: String?, received: UInt64?, total: UInt64?,
                           setsUp: Bool) -> String {
        installing(program, on: computer, ProgramWords.stage(received: received, total: total), setsUp: setsUp)
    }

    static func installing(_ program: HarnessProgram, on computer: String?, _ stage: ProgramWords.Stage, setsUp: Bool) -> String {
        let name = ProgramWords.name(program)
        return switch (stage, setsUp) {
        case (.starting, false): String(localized: .Programs.programInstalling(program: name, computer: computer))
        case (.starting, true): String(localized: .Programs.programSettingUp(program: name, computer: computer))
        case (.checking, false): String(localized: .Programs.programInstallingChecks(program: name, computer: computer))
        case (.checking, true): String(localized: .Programs.programSettingUpChecks(program: name, computer: computer))
        case let (.amount(amount), false): String(localized: .Programs.programInstallingAmount(program: name, computer: computer, amount: amount))
        case let (.amount(amount), true): String(localized: .Programs.programSettingUpAmount(program: name, computer: computer, amount: amount))
        }
    }
}
