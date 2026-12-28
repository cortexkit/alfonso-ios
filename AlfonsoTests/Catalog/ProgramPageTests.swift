import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the sheet and the line under a sign-in say, for every state and refusal the computer has recorded.
@Suite struct ProgramPageTests {
    private let samples = HarnessInstallSamples.desktop

    private func page(_ sample: String, _ program: HarnessProgram = .claudeCode, trouble: ComputerPrograms.Trouble? = nil) throws -> ProgramPage {
        ProgramPage(program, on: "studio", .init(row: try samples.row(sample, program), trouble: trouble))
    }

    private func row(_ state: String, _ more: [String: Any] = [:]) throws -> ProgramRow {
        let object = (["harness": "claude-code", "state": state, "can_install": true] as [String: Any]).merging(more) { $1 }
        return try JSONDecoder().decode(ProgramRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: The pages

    @Test func itAsksWithTheSizeAndWhoseTermsApply() throws {
        let page = ProgramPage(.claudeCode, on: "studio", .init(row: try row("not_installed", ["download_bytes": 230_400_000])))
        #expect(page.kind == .asks && page.title == "Install Claude Code on studio?")
        #expect(page.paragraphs == [
            "Your Claude subscription works only through Claude Code, Anthropic’s own program. It isn’t on studio yet.",
            "studio downloads a version that CortexKit has tested, 231 MB. Only CortexKit uses it.",
        ])
        #expect(page.terms?.name == "Anthropic’s terms")
        #expect(page.terms?.url.absoluteString == "https://code.claude.com/docs/en/legal-and-compliance")
        #expect(page.buttons == [.init(title: "Install", action: .install, isMain: true), .init(title: "Not now", action: .close)])
        #expect(page.notice == nil && page.served == nil)

        let google = try self.page("status-not-installed", .antigravity)
        #expect(google.paragraphs == [
            "Your Google sign-in works only through Antigravity, Google’s own program. It isn’t on studio yet.",
            "studio downloads a version that CortexKit has tested. Only CortexKit uses it.",
        ], "without a size the sentence leaves it out")
        #expect(google.terms?.url.absoluteString == "https://antigravity.google/terms")

        let openCode = try self.page("opencode-before", .openCode)
        #expect(openCode.paragraphs.first == "Some chats run only in OpenCode 2. It isn’t on studio yet.")
        #expect(openCode.paragraphs.last?.contains("tested, 145 MB. ") == true && openCode.terms == nil)
    }

    @Test func aCopyThatDoesntWorkIsNamedAndLeftAlone() throws {
        let theirs = ProgramPage(.claudeCode, on: "studio", .init(row: try row("needs_update", [
            "version": "2.1.9", "source": "person", "reason": "Stalls before the first reply."])))
        #expect(theirs.kind == .asks && theirs.title == "Install a Claude Code that works on studio?")
        #expect(theirs.paragraphs.first == "Your Claude Code 2.1.9 doesn’t work with CortexKit: Stalls before the first reply.")
        #expect(theirs.paragraphs.last?.hasSuffix("Yours stays as it is.") == true)
        let own = ProgramPage(.claudeCode, on: "studio", .init(row: try row("needs_update", ["source": "thalamus"])))
        #expect(own.paragraphs.first == "CortexKit’s Claude Code doesn’t work with CortexKit.")
        #expect(own.paragraphs.last?.contains("stays") == false, "CortexKit replaces its own copy")
    }

    @Test func aCopyTheSettingsNameCantBeRepairedByInstalling() throws {
        for sample in ["explicit-known-broken", "explicit-missing", "explicit-not-a-file", "explicit-probe-failed"] {
            let page = try page(sample)
            #expect(page.kind == .cantStart && page.buttons.map(\.action) == [.close], "\(sample)")
            #expect(page.paragraphs.first?.hasPrefix("The Claude Code named in the settings doesn’t work with CortexKit: ") == true)
            #expect(page.paragraphs.first?.hasSuffix(" Open the settings in Alfonso on studio.") == true)
        }
    }

    /// A copy of the person's own that CortexKit doesn't use yet is on the computer. So nothing says that it's missing, and the
    /// press that takes it into use says what it does.
    @Test(arguments: [("pi", HarnessProgram.pi, "Pi", "Pi 1.11.0"), ("opencode-own", .openCode, "OpenCode 2", "OpenCode 2 2.6.7")])
    func aPersonsOwnProgramIsSetUp(prefix: String, program: HarnessProgram, name: String, theirs: String) throws {
        let own = HarnessInstallSamples.own
        let found = try own.row("\(prefix)-found", program)
        let page = ProgramPage(program, on: "studio", .init(row: found))
        #expect(page.title == "Set up your \(name) on studio for CortexKit?")
        #expect(page.paragraphs == ["\(theirs) is on studio, and CortexKit doesn’t use it yet.",
                                    "studio downloads what CortexKit adds, 16 MB. Only CortexKit uses it. Your \(name) stays as it is."])
        #expect(page.buttons.map(\.title) == ["Set up", "Not now"] && page.terms == nil)
        let needs = try #require(line(found))
        #expect(needs.words == "Needs \(name), and yours on studio isn’t set up for CortexKit yet." && needs.button == "Set up…")

        #expect(ProgramPage(program, on: "studio", .init(row: found, isSending: true)).title == "Setting up \(name) on studio…")
        let running = try own.row(prefix == "pi" ? "pi-in-progress" : "opencode-own-installing", program)
        #expect(ProgramPage(program, on: "studio", .init(row: running)).title == "Setting up \(name) on studio…")
        #expect(line(running)?.words == "Setting up \(name)…")
        let ready = ProgramPage(program, on: "studio", .init(row: try own.row("\(prefix)-ready", program)))
        #expect(ready.title == "\(name) is ready on studio")
    }

    /// CortexKit has no Pi of its own to install.
    @Test func aMissingOrOldPiIsThePersonsToInstall() throws {
        let own = HarnessInstallSamples.own
        let missing = ProgramPage(.pi, on: "studio", .init(row: try own.row("opencode-own-found", .pi)))
        #expect(missing.title == "Pi isn’t on studio" && missing.buttons.map(\.title) == ["Close"])
        #expect(missing.paragraphs == ["Some chats run only in Pi. It isn’t on studio yet.", "CortexKit uses the Pi that you install on studio yourself."])
        let old = ProgramPage(.pi, on: "studio", .init(row: try own.row("pi-too-old", .pi)))
        #expect(old.paragraphs == ["Your Pi 1.5.2 doesn’t work with CortexKit: Pi 1.5.2 is too old for CortexKit. It needs Pi 1.6.0 or newer.",
                                   "Update Pi on studio first."])
        let failed = ProgramPage(.pi, on: "studio", .init(row: try own.row("pi-failed", .pi)))
        #expect(failed.title == "Pi couldn’t be set up on studio" && failed.buttons.map(\.title) == ["Try again", "Close"])
        // An OpenCode 1 gets CortexKit's own OpenCode 2 beside it.
        let one = ProgramPage(.openCode, on: "studio", .init(row: try own.row("opencode-1-only", .openCode)))
        #expect(one.title == "Install an OpenCode 2 that works on studio?")
    }

    @Test func withoutAListNothingIsOffered() throws {
        for (sample, program) in [("status-no-list", HarnessProgram.claudeCode), ("opencode-too-new", .openCode)] {
            let page = try page(sample, program)
            #expect(page.kind == .cantStart && page.buttons.map(\.action) == [.close] && page.terms == nil, "\(sample)")
            #expect(page.paragraphs.last == "studio has no list of tested versions yet.")
            #expect(page.title == "\(ProgramWords.name(program)) isn’t on studio")
        }
        let failed = ProgramPage(.claudeCode, on: "studio", .init(row: try row("failed", ["can_install": false])))
        #expect(failed.buttons.map(\.action) == [.close] && failed.paragraphs.last == "studio has no list of tested versions yet.")
    }

    @Test func itRunsUntilTheComputerSaysOtherwise() throws {
        for sample in ["download-before-headers", "download-in-progress"] {
            let page = try page(sample)
            #expect(page.kind == .runs && page.title == "Installing Claude Code on studio…", "\(sample)")
            #expect(page.paragraphs == ["It goes on when you close this."])
            #expect(page.buttons == [.init(title: "Close", action: .close)])
        }
        let pressed = ProgramPage(.claudeCode, on: "studio", .init(row: try samples.row("status-not-installed"), isSending: true))
        #expect(pressed.kind == .runs, "a press that isn't answered yet can't be pressed again")
        let away = ProgramPage(.claudeCode, on: "studio", .init(row: try samples.row("download-in-progress"), isUnanswered: true))
        #expect(away.kind == .runs && away.paragraphs.first == "studio isn’t answering.")
    }

    @Test func readyOnlyWhereTheComputerJustSaidSo() throws {
        let row = try samples.row("status-ready")
        let page = ProgramPage(.claudeCode, on: "studio", .init(row: row))
        #expect(page.kind == .ready && page.title == "Claude Code is ready on studio")
        #expect(page.paragraphs == ["Your Claude models can be used now."])
        #expect(page.buttons == [.init(title: "Done", action: .close, isMain: true)])
        #expect(ProgramPage(.claudeCode, on: "studio", .init(row: row, isChecked: false)).kind == .waits)
        #expect(ProgramPage(.claudeCode, on: "studio", .init(row: row, isUnanswered: true)).kind == .unreachable)
        // Every byte is there, and the computer still checks them.
        let checking = try self.row("installing", ["received_bytes": 4, "total_bytes": 4])
        #expect(ProgramPage(.claudeCode, on: "studio", .init(row: checking)).kind == .runs)
    }

    @Test(arguments: [
        ("download-failed", "What arrived isn’t the version CortexKit tested, so it wasn’t installed. Try again.", true),
        ("download-failed-poll", "What arrived isn’t the version CortexKit tested, so it wasn’t installed. Try again.", true),
        ("download-too-long", "What arrived isn’t the version CortexKit tested, so it wasn’t installed. Try again.", true),
        ("download-failed-before-transfer", "The download didn’t finish. Check studio’s internet connection, then try again.", true),
        ("failed-disk-full", "studio’s disk is full. Make some room, then try again.", true),
        ("failed-internal", "Something went wrong on studio. Try again.", true),
        ("failed-unsafe-path", "CortexKit can’t read its record of installed programs. Check CortexKit in Alfonso on studio.", false),
    ])
    func eachFailureHasItsSentence(_ sample: String, _ sentence: String, _ canTryAgain: Bool) throws {
        let page = try page(sample)
        #expect(page.kind == .failed && page.title == "Claude Code couldn’t be installed on studio")
        #expect(page.paragraphs == [sentence])
        #expect(page.served == ProgramWords.served(try samples.row(sample).reason, limit: 300) && page.served != nil)
        #expect(page.buttons.map(\.action) == (canTryAgain ? [.install, .close] : [.close]))
    }

    @Test func aProgramThatDoesntStartSaysSo() throws {
        let page = ProgramPage(.claudeCode, on: "studio", .init(row: try row("failed", ["reason_code": "doesnt_start", "source": "thalamus"])))
        #expect(page.paragraphs == ["It was downloaded, but it doesn’t start on studio."] && page.served == nil)
        let own = ProgramPage(.pi, on: "studio", .init(row: try row("failed", [
            "harness": "pi", "reason_code": "doesnt_start", "source": "person", "reason": "Pi was changed while CortexKit copied it.",
        ])))
        #expect(own.paragraphs.first == "The copy of Pi on studio can’t be used."
                && own.served == "Pi was changed while CortexKit copied it.")
    }

    /// Every recorded refusal, by its code. Its own message decides nothing.
    @Test func eachRefusalHasItsSentence() throws {
        let noList = "CortexKit doesn’t have its list of tested versions yet. Check studio’s internet connection, then try again."
        let damaged = "CortexKit can’t read its record of installed programs. Check CortexKit in Alfonso on studio."
        let update = "This needs a newer CortexKit. Open Updates in Alfonso on studio."
        let expected: [String: (sentence: String, canTryAgain: Bool)] = [
            "refusal-busy": ("Claude Code is in use right now. Try again in a moment.", true),
            "refusal-harness-broken": ("The Claude Code named in the settings doesn’t work with CortexKit: Stalls before the first reply. "
                + "Open the settings in Alfonso on studio.", false),
            "refusal-install-state-damaged": (damaged, false), "refusal-list-damaged": (damaged, false), "refusal-unsafe-path": (damaged, false),
            "refusal-invalid-params": ("Something went wrong on studio. Try again.", true),
            "refusal-no-list": (noList, true), "refusal-not-listed": (noList, true),
            "refusal-unsupported-harness": ("CortexKit can’t install it in this version yet.", false),
            "refusal-unsupported-platform": ("There is no Claude Code for this kind of computer.", false),
            "refusal-update-required": (update, false), "opencode-refusal-update-required": (update, false),
        ]
        let recorded = try samples.names().filter { $0.contains("refusal") }
        #expect(Set(recorded) == Set(expected.keys))
        for name in recorded {
            guard case .refusal(.moduleError(let code, let message, _, _)) = try samples.reply(name, to: .harnessInstall) else {
                Issue.record("\(name) isn't a refusal")
                continue
            }
            let page = try page("status-not-installed", trouble: .refused(code: code, message: message))
            let sentence = try #require(expected[name])
            #expect(page.kind == .cantStart && page.title == "Claude Code couldn’t be installed on studio", "\(name)")
            #expect(page.paragraphs == [sentence.sentence], "\(name)")
            #expect(page.buttons.map(\.action) == (sentence.canTryAgain ? [.install, .close] : [.close]), "\(name)")
            #expect((page.served != nil) == (code == "invalid_params"), "\(name)")
        }
        let new = try page("status-not-installed", trouble: .refused(code: "moon_phase", message: "Wait\u{202E} for it\n"))
        #expect(new.paragraphs == ["Something went wrong on studio. Try again."] && new.served == "Wait for it")
        let forbidden = try page("status-not-installed", trouble: .refused(code: "caller_forbidden", message: "no"))
        #expect(forbidden.paragraphs == ["Install it in Alfonso on studio."] && forbidden.buttons.map(\.action) == [.close])
    }

    @Test func aNoReturnsToTheQuestion() throws {
        for sample in ["status-not-installed", "download-failed"] {
            let page = try page(sample, trouble: .notVerified)
            #expect(page.kind == .asks && page.notice == "Not installed. Verifying it’s you didn’t complete.", "\(sample)")
            #expect(page.buttons.map(\.action) == [.install, .close])
        }
    }

    @Test func aPressWithoutAnAnswerSaysWhatIsKnown() throws {
        #expect(try page("status-not-installed", trouble: .notSent).paragraphs == ["Not installed. Couldn’t reach studio."])
        #expect(try page("status-not-installed", trouble: .nothingStarted).paragraphs == ["studio didn’t answer, and nothing was installed."])
        #expect(try page("status-not-installed", trouble: .unknown).paragraphs
                == ["studio didn’t answer, so Claude Code may be installing already. Trying again doesn’t start it twice."])
    }

    @Test func aComputerThatOffersNothingSaysWhereToInstall() {
        let page = ProgramPage(.claudeCode, on: "studio", .init(offersInstalling: false))
        #expect(page.paragraphs == ["Install it in Alfonso on studio."] && page.buttons.map(\.action) == [.close])
        #expect(ProgramPage(.claudeCode, on: "studio", .init(offersInstalling: nil, isChecked: false)).kind == .waits)
        let away = ProgramPage(.claudeCode, on: "studio", .init(offersInstalling: nil, isUnanswered: true))
        #expect(away.kind == .unreachable && away.buttons.map(\.action) == [.readAgain, .close])
    }

    // MARK: Words

    @Test func progressCountsWholeMegabytes() {
        #expect(ProgramWords.progress(received: nil, total: nil) == ("Starting…", 0))
        #expect(ProgramWords.progress(received: 0, total: 231_000_000) == ("Starting…", 0))
        #expect(ProgramWords.progress(received: 84_999_999, total: 230_000_001).words == "84 of 231 MB")
        #expect(ProgramWords.progress(received: 115_000_000, total: 230_000_000).share == 0.5)
        #expect(ProgramWords.progress(received: 84_000_000, total: nil) == ("84 MB", nil))
        #expect(ProgramWords.progress(received: 231, total: 231) == ("Checking…", 1))
        #expect(ProgramWords.progress(received: .max, total: .max) == ("Checking…", 1))
        #expect(ProgramWords.progress(received: 1, total: .max).words == "0 of 18446744073710 MB")
    }

    @Test func theComputersWordsAreShortAndCantTurnTheLine() {
        #expect(ProgramWords.served("a\u{202E}b\u{2066}c\nd\u{0}", limit: 300) == "abcd")
        #expect(ProgramWords.served(String(repeating: "x", count: 900), limit: 300)?.count == 300)
        #expect(ProgramWords.served(" \n ", limit: 300) == nil && ProgramWords.served(nil, limit: 300) == nil)
    }

    // MARK: The line under a sign-in

    private func line(_ row: ProgramRow, isSending: Bool = false, shared: Bool = false) -> ProgramLine? {
        ProgramLine(row, isSending: isSending, on: "studio", namesComputer: shared)
    }

    @Test func theLineSaysWhatTheSignInNeeds() throws {
        let missing = try #require(line(try samples.row("status-not-installed")))
        #expect(missing.words == "Needs Claude Code, which isn’t on studio." && missing.button == "Install…" && !missing.isInstalling)
        let noList = try #require(line(try samples.row("status-no-list")))
        #expect(noList.words == "Needs Claude Code, which isn’t on studio. studio has no list of tested versions yet." && noList.button == nil)
        let failed = try #require(line(try samples.row("download-failed")))
        #expect(failed.words == "Claude Code couldn’t be installed." && failed.button == "Try again…")
        #expect(line(try samples.row("download-failed"), shared: true)?.words == "Claude Code couldn’t be installed on studio.")
        let broken = try #require(line(try row("needs_update", ["source": "person"])))
        #expect(broken.words == "The copy of Claude Code on studio doesn’t work." && broken.button == "Install…")
        #expect(line(try row("needs_update", ["can_install": false]))?.button == nil)
        let settings = try #require(line(try samples.row("explicit-missing")))
        #expect(settings.words == "The Claude Code named in the settings of studio doesn’t work." && settings.button == nil)
        #expect(line(try samples.row("status-ready")) == nil)
    }

    @Test func theLineCountsWhileItRuns() throws {
        let running = try #require(line(try samples.row("download-in-progress")))
        #expect(running.isInstalling && running.button == nil)
        #expect(line(try samples.row("status-not-installed"), isSending: true)?.words == "Installing Claude Code…")
        func words(_ received: UInt64?, on computer: String? = nil) -> String {
            ProgramLine.installing(.claudeCode, on: computer, received: received, total: 231_000_000, setsUp: false)
        }
        #expect(words(nil) == "Installing Claude Code…")
        #expect(words(84_000_000) == "Installing Claude Code, 84 of 231 MB")
        #expect(words(84_000_000, on: "studio") == "Installing Claude Code on studio, 84 of 231 MB")
        #expect(words(231_000_000) == "Installing Claude Code, almost done")
    }
}
