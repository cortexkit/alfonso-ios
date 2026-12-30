import Foundation
import Testing
import SubcFed
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct RunAwaitsTests {
    typealias Sample = ChatListSample

    private static let now = Date(timeIntervalSince1970: 1_790_000_000)
    private static let locale = Locale(identifier: "en_GB")
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private static var reportingContext: TranscriptRunOutcomeView.ReportingContext {
        .init(now: now, calendar: calendar, locale: locale, retryNow: { now })
    }
    private static let samples: [(String, String?)] = [
        ("01-details-account-limit-floor-passed", "Paused: the account's usage limit was reached."),
        ("02-details-account-limit", "Paused: the account's usage limit was reached. Next try: 14:13."),
        ("03-details-host-retry", "Retrying in 2 s. Attempt 2."),
        ("04-details-held-tool", nil),
        ("05-details-auth-required", "Waiting for you to sign in to “work account”."),
        ("06-details-terminal-account-wait", "The reply stopped because of an error."),
        ("07-details-terminal-retryable", "The reply stopped because of an error."),
        ("08-details-terminal-final", "The reply stopped because of an error."),
        ("09-details-completed", nil),
        ("10-details-unknown-party-action", "Waiting."),
    ]

    private static func fixture(_ name: String) throws -> Data {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-run-awaits-v3")
        return try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    private static func body(_ name: String) throws -> Data {
        return try FedManagementClient.decodeReply(
            body: fixture(name), method: "session.details")
    }

    /// The chat's last run as the sample writes it.
    private static func rawRun(_ name: String) throws -> [String: Any] {
        let object = try #require(JSONSerialization.jsonObject(with: body(name)) as? [String: Any])
        return try #require(object["lastRun"] as? [String: Any])
    }

    private static func run(_ name: String) throws -> TranscriptLastRun {
        try #require(AgentTranscriptDecoder.lastRun(from: rawRun(name)))
    }

    /// The state of a chat whose last run is `run`.
    private static func waiting(_ run: [String: Any]) -> Sample { .chat(isWorking: true, ["lastRun": run]) }

    private static func line(_ run: TranscriptLastRun) -> String? {
        run.reportingText(now: now, calendar: calendar, locale: locale)
    }

    @Test func pausedCapacityWaitShowsOnlyAFutureRetryTime() throws {
        let now = Date(timeIntervalSince1970: 1_795_342_185)
        let later = now.addingTimeInterval(10)
        let sentence = "Waiting for the Fonso's account, which is busy with other replies."
        let samples = [
            ("01-paused.json", now, sentence + " Trying again at 10:09."),
            ("01-paused.json", later, sentence),
            ("02-paused-past-reset.json", later, sentence),
        ]
        for (sample, time, expected) in samples {
            let data = try CapacityWaitSamples.data(sample)
            let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
            #expect(run.reportingText(now: time, calendar: Self.calendar, locale: Self.locale) == expected, "sample: \(sample)")
        }
    }

    @Test func allTenProducerSamplesWordTheWaitWithoutChangingTerminalLines() throws {
        for (name, expected) in Self.samples {
            let run = try Self.run(name)
            #expect(Self.line(run) == expected, "sample: \(name)")
            #expect(run.isWorthReporting == (expected != nil))
            if run.state != "active" && run.state != "paused" {
                var legacy = run
                legacy.awaits = nil
                #expect(Self.line(run) == Self.line(legacy))
            }
        }
        let retry = try #require(Self.run("03-details-host-retry").awaits)
        #expect(retry.party == "runner" && retry.reason == "provider_retry")
        #expect(retry.sinceMs == 1_790_000_000_000)
        #expect(retry.nextMs == 1_790_000_002_000)
        #expect(retry.deadlineMs == 1_790_000_060_000 && retry.attempt == 2)
    }

    /// The line and `waits` are decided in two places, so each run is asked for both.
    @Test func aRunWaitsExactlyWhenItsLineSaysSo() throws {
        var runs = try Self.samples.map { try Self.run($0.0) }
        for state in ["active", "paused"] {
            for reason in ["account_limit", "concurrency_full", "spend_limit", "restart", "no_network", "tool_held", "newer"] {
                runs.append(.init(runID: "r1", state: state, reason: reason, awaits: .init(party: "runner", reason: reason)))
            }
            for party in ["person", "caller", "newer"] {
                runs.append(.init(runID: "r1", state: state, reason: "auth_required", awaits: .init(party: party, reason: "auth_required")))
            }
        }
        for reason in ["account_limit", "auth_required", "restart", "spend_limit", "newer"] {
            runs.append(.init(runID: "r1", state: "paused", reason: reason))
        }
        for run in runs {
            let isOpen = run.state == "active" || run.state == "paused"
            #expect(run.waits == (isOpen && run.retryWait == nil && Self.line(run) != nil), "\(run)")
        }
        // Both say what is being done, so the work goes on.
        #expect(try !Self.run("03-details-host-retry").waits)
        for reason in ["compaction_wait", "context_ceiling_wait"] {
            let run = TranscriptLastRun(runID: "r1", state: "active", reason: reason, awaits: .init(party: "runner", reason: reason))
            #expect(!run.waits && Self.line(run) != nil)
        }
    }

    @Test func nothingSaysWorkingWhileTheReplyIsPaused() async throws {
        let paused = try Self.waiting(Self.rawRun("02-details-account-limit"))
        let computer = ChatListComputer([.person("Please go on.", message: 1), paused])
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        func saysWorking() -> Bool { chat.drawnRows.contains { if case .fold(let line) = $0 { line.style == .now && !line.title.isEmpty } else { false } } }
        func saysWhy() -> Bool { chat.drawnRows.contains { if case .runOutcome = $0 { true } else { false } } }
        #expect(await ChatScreenSupport.eventually { saysWhy() })
        #expect(!saysWorking())
        #expect(chat.isWorking, "Stop and the message field still go by the open run")
        try computer.put(Self.waiting(Self.rawRun("03-details-host-retry")))
        #expect(await ChatScreenSupport.eventually { saysWorking() })
    }

    @Test func aRetryCountsDownInWholeSeconds() throws {
        let names: [(String, String?)] = [
            ("11-details-rate-limited", "rate_limited"),
            ("13-details-server-busy", "server_busy"),
            ("15-details-provider-retry", "provider_retry"),
            ("17-details-short-wait", "provider_retry"),
            ("19-details-retry-past-next", "provider_retry"),
            ("21-details-retry-cleared", nil),
        ]
        for (index, (details, reason)) in names.enumerated() {
            var run = try Self.run(details)
            #expect(run.awaits?.reason == reason)
            run.retryWaitReceivedAt = Self.now
            let expected: [String?] = switch index {
            case 0...2: ["Retrying in 4 s. Attempt 2.", "Retrying in 4 s. Attempt 2.",
                         "Retrying in 3 s. Attempt 2.", "Retrying in 1 s. Attempt 2.", "Retrying now…"]
            case 4: Array(repeating: "Retrying now…", count: 5)
            default: Array(repeating: nil, count: 5)
            }
            for (ms, text) in zip([0, 999, 1_000, 3_999, 4_000], expected) {
                #expect(run.reportingText(now: Self.now.addingTimeInterval(Double(ms) / 1_000)) == text,
                        "\(details), elapsed \(ms) ms")
                #expect(run.isWorthReporting == (text != nil))
            }
            if index < 3 { #expect(run.waitingMessage?.from == "provider") }
        }
    }

    @Test func retryWordsRespectTheFloorMinutesAndMissingHostTimes() throws {
        var run = try Self.run("03-details-host-retry")
        run.retryWaitReceivedAt = Self.now
        let since = try #require(run.awaits?.sinceMs)
        run.awaits?.attempt = 1
        for (length, expected) in [(1_999, nil), (2_000, "Retrying in 2 s."), (59_000, "Retrying in 59 s."),
                                   (59_001, "Retrying in 1 min."), (60_000, "Retrying in 1 min."),
                                   (65_000, "Retrying in 1 min 5 s.")] {
            run.awaits?.nextMs = since + Int64(length)
            #expect(Self.line(run) == expected)
        }
        run.awaits?.nextMs = since + 2_000
        run.awaits?.sinceMs = nil
        // The sample's runner names a deadline still ahead; the countdown
        // never reads it, but the wait's own line says when it gives up.
        #expect(Self.line(run) == "Waiting to try again at 14:13. It gives up at 14:14.")
        run.awaits?.nextMs = nil
        run.awaits?.attempt = 9
        #expect(Self.line(run) == "Retrying now…")
        run.state = "cancelled"
        #expect(Self.line(run) == "The reply was stopped before it finished.")
    }

    /// The two clocks can differ by weeks, so a countdown goes by the
    /// computer's: the answer that tells of the wait says what time it is
    /// there. The countdown goes on when a message comes, and when the chat is
    /// left and opened again. The next attempt begins a new countdown.
    @Test func aCountdownGoesByTheComputersClock() async throws {
        var run = try Self.rawRun("11-details-rate-limited")
        var wait = try #require(run["awaits"] as? [String: Any])
        let since = try #require(wait["sinceMs"] as? Int64)
        // When the chat is opened, the wait has gone on for a second.
        let start = Date.now
        let behind = Int64(start.timeIntervalSince1970 * 1_000) - since - 1_000
        let computer = ChatListComputer([.person("Go.", message: 1), Self.waiting(run)])
        computer.setClock { Int64(Date().timeIntervalSince1970 * 1_000) - behind }
        let session = UUID().uuidString, copies = ChatListCopies.scratch
        func open() throws -> ChatScreenSupport.Screen {
            try ChatScreenSupport.makeScreen(client: computer, session: session, copies: copies)
        }
        func close(_ screen: ChatScreenSupport.Screen) {
            screen.controller.invalidateSessionRoute()
            screen.window.isHidden = true
        }
        /// When the wait began, by the phone's clock, once `messages` are there.
        func beginning(of attempt: Int, on screen: ChatScreenSupport.Screen, messages: Int) async throws -> TimeInterval {
            func shown() -> TranscriptLastRun? {
                let drawing = screen.controller.list.drawing
                guard drawing.entries.count == messages,
                      let run = drawing.state?.lastRun, run.awaits?.attempt == attempt else { return nil }
                return run
            }
            #expect(await ChatScreenSupport.eventually { shown()?.retryWaitReceivedAt != nil })
            return try #require(shown()?.retryWaitReceivedAt).timeIntervalSince(start)
        }
        let first = try open()
        defer { close(first) }
        #expect(abs(try await beginning(of: 2, on: first, messages: 1) + 1) < 0.5)
        try await Task.sleep(for: .seconds(1))
        computer.put(.person("Are you there?", message: 2))
        #expect(abs(try await beginning(of: 2, on: first, messages: 2) + 1) < 0.5)

        close(first)
        let second = try open()
        defer { close(second) }
        #expect(abs(try await beginning(of: 2, on: second, messages: 2) + 1) < 0.5)

        let next = Date.now
        wait.merge(["attempt": 3, "sinceMs": Int64(next.timeIntervalSince1970 * 1_000) - behind]) { $1 }
        run["awaits"] = wait
        computer.put(Self.waiting(run))
        #expect(abs(try await beginning(of: 3, on: second, messages: 2) - next.timeIntervalSince(start)) < 0.5)
    }

    @Test func hostRetryReportsInsteadOfDisappearing() throws {
        let run = try Self.run("03-details-host-retry")
        #expect(Self.line(run) == "Retrying in 2 s. Attempt 2.")
        let message = try #require(run.waitingMessage)
        #expect(message.text == "Retrying in 2 seconds.")
        let note = TranscriptRunOutcomeView(outcome: run)
        var selected: TranscriptLastRun.Awaits.Message?
        note.onOpenMessage = { message, _ in selected = message }
        #expect(note.accessibilityActivate())
        let sheet = ReplyErrorDetailViewController(waitingMessage: try #require(selected), title: try #require(Self.line(run)))
        sheet.loadViewIfNeeded()
        let labels = descendants(sheet.view).compactMap { ($0 as? UILabel)?.text }
        #expect(labels.contains("The Fonso's host program said"))
        #expect(descendants(sheet.view).compactMap { $0 as? UITextView }.first?.text == "Retrying in 2 seconds.")
    }

    /// Derived from the sign-in sample: the account label is optional.
    @Test func signInWithAndWithoutAnAccountOmitsTheComputer() throws {
        var run = try Self.run("05-details-auth-required")
        #expect(Self.line(run) == "Waiting for you to sign in to “work account”.")
        run.awaits?.person?.on = nil
        #expect(Self.line(run) == "Waiting for you to sign in to the model's provider.")
        run.awaits?.person?.on = "  "
        #expect(Self.line(run) == "Waiting for you to sign in to the model's provider.")
        run.awaits?.person?.action = "approve"
        #expect(Self.line(run) == "Waiting for your approval.")
        run.awaits?.person?.action = "answer"
        #expect(Self.line(run) == "Waiting for your answer.")
        run.awaits?.person?.action = "future_action"
        #expect(Self.line(run) == "Waiting for you.")
    }

    /// Derived from host retry and unknown-party samples: clocks and codes can advance independently.
    @Test func pastTimesAndOpenVocabulariesStayPlainWaits() throws {
        var run = try Self.run("03-details-host-retry")
        run.awaits?.sinceMs = nil
        run.awaits?.nextMs = 1_789_999_999_000
        // The sample's deadline is still ahead, so a runner's wait that goes
        // on says when it gives up; other parties name no such end.
        let givesUp = " It gives up at 14:14."
        #expect(Self.line(run) == "Waiting to try again." + givesUp)
        for party in ["runner", "caller", "nobody", "future_party"] {
            run.awaits?.party = party
            let end = party == "runner" ? givesUp : ""
            for reason in ["provider_retry", "server_busy", "rate_limited"] {
                run.awaits?.reason = reason
                #expect(Self.line(run) == "Waiting to try again." + end)
            }
            for reason in ["account_free", "quota_reading", "routing_hold"] {
                run.awaits?.reason = reason
                #expect(Self.line(run) == "Waiting for one of the Fonso's accounts…")
            }
            run.awaits?.reason = "no_network"
            #expect(Self.line(run)?.hasPrefix("The Fonso's computer has no internet right now. It continues by itself.") == true)
            run.awaits?.reason = "future_reason"
            #expect(Self.line(run) == (party == "runner"
                ? "The Fonso is waiting and continues by itself." + end : "Waiting."))
            run.awaits?.nextMs = 1_790_000_002_000
            #expect(Self.line(run) == (party == "runner"
                ? "The Fonso is waiting and continues by itself at 14:13." + end : "Waiting until 14:13."))
            run.awaits?.nextMs = nil
        }
        for (reason, expected) in [("compaction_wait", "Making room in the Fonso's context…"),
                                   ("context_ceiling_wait", "Waiting for room in the Fonso's context…"),
                                   ("restart", "Waiting for the Fonso's runner to restart."),
                                   ("auth_required", "Waiting for you to sign in to the model's provider.")] {
            run.awaits?.reason = reason
            #expect(Self.line(run) == expected)
        }
        for state in ["active", "paused"] {
            run.state = state
            run.awaits?.reason = "tool_held"
            #expect(!run.isWorthReporting && Self.line(run) == nil)
        }
        // A runner's wait names when it gives up, while that is still ahead;
        // a search for an account doesn't.
        run.state = "active"
        run.awaits = .init(party: "runner", reason: "restart", deadlineMs: 1_790_000_002_000)
        #expect(Self.line(run) == "Waiting for the Fonso's runner to restart. It gives up at 14:13.")
        run.awaits?.reason = "account_free"
        #expect(Self.line(run) == "Waiting for one of the Fonso's accounts\u{2026}")
        run.awaits = .init(party: "runner", reason: "restart", deadlineMs: 1_000)
        #expect(Self.line(run) == "Waiting for the Fonso's runner to restart.")
    }

    /// Starts from the `03-details-host-retry` sample. Thalamus's wait for routing
    /// to give an account retries on a short backoff, so its moving next time is
    /// never shown.
    @Test func accountSelectionWaitShowsTheAccountLineWithoutATime() throws {
        var run = try Self.run("03-details-host-retry")
        run.awaits?.party = "runner"
        run.awaits?.reason = "account_selection_unavailable"
        run.awaits?.sinceMs = nil
        run.awaits?.nextMs = 1_790_000_002_000
        #expect(Self.line(run) == "Waiting for one of the Fonso's accounts…")
        run.awaits?.nextMs = nil
        #expect(Self.line(run) == "Waiting for one of the Fonso's accounts…")
    }

    /// Derived from host retry: an unreadable optional wait cannot poison the run.
    @Test func malformedAwaitsDropsWhileTheRunDecodes() throws {
        for malformed: Any in ["not an object", ["party": 7], ["nextMs": "later"], ["person": ["action": 1]]] {
            let run = try #require(AgentTranscriptDecoder.lastRun(from: [
                "runId": "r2", "state": "active", "reason": "provider_retry", "awaits": malformed,
            ]))
            #expect(run.runID == "r2" && run.state == "active" && run.reason == "provider_retry")
            #expect(run.awaits == nil)
        }
    }

    /// Derived from sign-in: quoted messages are separate from the sentence and use known attributions only.
    @Test func waitingMessagesOpenTheExistingSheetAtTheirMeasuredHeight() throws {
        var run = try Self.run("05-details-auth-required")
        let scope = ChatLinkScope(client: ChatListComputer())
        for (from, label) in [("plugin", "The sign-in plugin said"), ("runner", "The Fonso's runner said"),
                              ("provider", "The model's provider said"), ("host", "The Fonso's host program said")] {
            run.awaits?.message = .init(text: "Open the sign-in page to reconnect the work account.", from: from)
            var selected: TranscriptLastRun.Awaits.Message?
            scope.openWaitingMessage = { message, _ in selected = message }
            for width in [CGFloat(280), 390] {
                let height = TranscriptRowView.height(entry: .runOutcome(run), width: width)
                let row = TranscriptRowView()
                row.render(entry: .runOutcome(run), linkScope: scope, onSelectCall: { _ in })
                row.frame = CGRect(x: 0, y: 0, width: width, height: height)
                row.layoutIfNeeded()
                #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
                let note = try #require(descendants(row).compactMap { $0 as? TranscriptRunOutcomeView }.first)
                #expect(note.accessibilityLabel == "Waiting for you to sign in to “work account”.")
                #expect(note.attributedText?.string == "Waiting for you to sign in to “work account”. \u{FFFC}")
                #expect(note.accessibilityTraits.contains(.button))
                #expect(note.gestureRecognizers?.count == 1)
                #expect(note.accessibilityActivate())
                #expect(selected == run.waitingMessage)
            }
            let sheet = ReplyErrorDetailViewController(waitingMessage: try #require(selected), title: try #require(Self.line(run)))
            sheet.loadViewIfNeeded()
            let labels = descendants(sheet.view).compactMap { ($0 as? UILabel)?.text }
            #expect(labels.contains(label))
            let quote = try #require(descendants(sheet.view).compactMap { $0 as? UITextView }.first)
            #expect(quote.text == run.awaits?.message?.text)
            #expect(quote.isSelectable && !quote.isEditable && !quote.isScrollEnabled)
        }
        run.awaits?.message = .init(text: "Untrusted attribution", from: "future_source")
        #expect(run.waitingMessage == nil)
        let note = TranscriptRunOutcomeView(outcome: run)
        #expect(!note.isUserInteractionEnabled && !note.accessibilityTraits.contains(.button))
        #expect(note.attributedText?.string == note.accessibilityLabel)
        #expect(!note.accessibilityActivate())
        for state in ["completed", "error", "cancelled"] {
            run.state = state
            run.awaits?.message?.from = "runner"
            #expect(run.waitingMessage == nil)
        }
    }

    @Test func quoteGlyphForcesWrappingAndTheRowMeasuresTheAttributedLineItDraws() throws {
        let run = try Self.run("03-details-host-retry")
        var plain = run
        plain.awaits?.message = nil
        let context = Self.reportingContext
        let withGlyph = TranscriptRunOutcomeView(outcome: run, context: context)
        let withoutGlyph = TranscriptRunOutcomeView(outcome: plain, context: context)
        let attributed = try #require(withGlyph.attributedText)
        let attachment = try #require(attributed.attribute(.attachment, at: attributed.length - 1,
            effectiveRange: nil) as? NSTextAttachment)
        #expect(attachment.image != nil)
        #expect(attachment.bounds.height == withGlyph.font.capHeight)
        #expect(withGlyph.accessibilityLabel == "Retrying in 2 s. Attempt 2.")
        #expect(!withGlyph.accessibilityLabel!.contains("\u{FFFC}"))
        #expect(withGlyph.accessibilityHint == "Shows the message about the wait")
        #expect(withoutGlyph.attributedText?.string == withoutGlyph.accessibilityLabel)

        let contentWidth = try #require((120...300).map(CGFloat.init).first { width in
            withGlyph.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
                > withoutGlyph.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        })
        let width = contentWidth + 2 * TranscriptRowView.horizontalPadding
        let scope = ChatLinkScope(client: ChatListComputer())
        scope.runOutcomeContext = context
        let height = TranscriptRowView.height(entry: .runOutcome(run), width: width, runOutcomeContext: context)
        let plainHeight = TranscriptRowView.height(entry: .runOutcome(plain), width: width, runOutcomeContext: context)
        #expect(height > plainHeight)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: .runOutcome(run), linkScope: scope, onSelectCall: { _ in })
        row.layoutIfNeeded()
        let drawn = try #require(descendants(row).compactMap { $0 as? TranscriptRunOutcomeView }.first)
        #expect(drawn.attributedText?.string == attributed.string)
        let drawnAttachment = try #require(drawn.attributedText?.attribute(.attachment,
            at: attributed.length - 1, effectiveRange: nil) as? NSTextAttachment)
        #expect(drawnAttachment.bounds == attachment.bounds)
        #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
        #expect(ceil(drawn.bounds.height) == height - 2 * TranscriptRowView.verticalPadding)
    }

    @Test func minuteCountdownReservesHeightForALaterTallerPhrase() throws {
        var run = try Self.run("11-details-rate-limited")
        let since = try #require(run.awaits?.sinceMs)
        run.awaits?.nextMs = since + 120_000
        run.retryWaitReceivedAt = Self.now
        let clock = RetryTestClock(Self.now)
        var context = Self.reportingContext
        context.retryNow = { clock.now }
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        let first = TranscriptRunOutcomeView(outcome: run, context: context, sizeCategory: category)
        clock.advance(1)
        let later = TranscriptRunOutcomeView(outcome: run, context: context, sizeCategory: category)
        #expect(first.accessibilityLabel == "Retrying in 2 min. Attempt 2.")
        #expect(later.accessibilityLabel == "Retrying in 1 min 59 s. Attempt 2.")
        let contentWidth = try #require((140...320).map(CGFloat.init).first { width in
            let size = CGSize(width: width, height: .greatestFiniteMagnitude)
            return later.sizeThatFits(size).height > first.sizeThatFits(size).height
        })
        let width = contentWidth + 2 * TranscriptRowView.horizontalPadding
        let height = TranscriptRowView.height(entry: .runOutcome(run), width: width,
            runOutcomeContext: context, runOutcomeSize: category)
        let scope = ChatLinkScope(client: ChatListComputer())
        scope.runOutcomeContext = context
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        for seconds in [0, 1, 60, 61, 110, 119, 120] {
            clock.now = Self.now.addingTimeInterval(Double(seconds))
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            host.view.addSubview(row)
            defer { row.removeFromSuperview() }
            row.render(entry: .runOutcome(run), linkScope: scope, onSelectCall: { _ in })
            window.layoutIfNeeded()
            let note = try #require(descendants(row).compactMap { $0 as? TranscriptRunOutcomeView }.first)
            #expect(note.font.pointSize > 12)
            let fitting = note.sizeThatFits(CGSize(width: contentWidth, height: .greatestFiniteMagnitude)).height
            #expect(ceil(fitting) <= note.bounds.height)
            #expect(note.bounds.height == height - 2 * TranscriptRowView.verticalPadding)
            #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
        }
    }

    @Test func retryCountdownAtLargestTextTicksOnlyWhileVisibleAndKeepsItsHeight() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let clock = RetryTestClock(.now)
            let raw = try Self.rawRun("11-details-rate-limited")
            let computer = ChatListComputer((1...35).map { .passage("Working on the reply.", message: $0) } + [Self.waiting(raw)])
            // Each wait begins as the phone hears of it.
            let since = try #require((raw["awaits"] as? [String: Any])?["sinceMs"] as? Int64)
            computer.setClock { since }
            let screen = try ChatScreenSupport.makeScreen(client: computer, width: 393, height: 852)
            let (window, controller) = (screen.window, screen.controller)
            defer { controller.invalidateSessionRoute(); window.isHidden = true; window.rootViewController = nil }
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            var context = Self.reportingContext
            context.retryNow = { clock.now }
            controller.linkScope.runOutcomeContext = context
            let list = try #require(controller.collectionView)
            func visibleNote() -> TranscriptRunOutcomeView? {
                list.visibleCells.flatMap(descendants).compactMap { $0 as? TranscriptRunOutcomeView }.first
            }
            try #require(await ChatScreenSupport.eventually { visibleNote()?.isRetryTicking == true })
            let note = try #require(visibleNote())
            let cell = try #require(list.visibleCells.first { note.isDescendant(of: $0) })
            let path = try #require(list.indexPath(for: cell))
            window.layoutIfNeeded()
            let height = try #require(list.layoutAttributesForItem(at: path)?.size.height)
            let lineHeight = height - 2 * TranscriptRowView.verticalPadding
            #expect(note.font.pointSize > 12)
            #expect(note.bounds.height == lineHeight)
            #expect(note.accessibilityLabel == "Retrying in 4 s. Attempt 2.")
            try capture(window, name: "retry-start-largest", style: style)

            let heard = try #require(controller.list.drawing.state?.lastRun?.retryWaitReceivedAt)
            clock.now = heard.addingTimeInterval(2)
            try #require(await ChatScreenSupport.eventually { note.accessibilityLabel == "Retrying in 2 s. Attempt 2." })
            window.layoutIfNeeded()
            #expect(note.bounds.height == lineHeight && cell.bounds.height == height)
            try capture(window, name: "retry-mid-largest", style: style)

            controller.isInView = false
            #expect(!note.isRetryTicking)
            clock.advance(1)
            #expect(note.accessibilityLabel == "Retrying in 2 s. Attempt 2.")
            controller.isInView = true
            #expect(note.isRetryTicking)
            #expect(note.accessibilityLabel == "Retrying in 1 s. Attempt 2.")

            let newest = list.contentOffset
            controller.collectionController.scrollViewWillBeginDragging(list)
            list.setContentOffset(CGPoint(x: newest.x, y: -list.adjustedContentInset.top), animated: false)
            list.layoutIfNeeded()
            try #require(await ChatScreenSupport.eventually { visibleNote() == nil && !note.isRetryTicking })
            list.setContentOffset(newest, animated: false)
            list.layoutIfNeeded()
            controller.collectionController.scrollViewDidEndDragging(list, willDecelerate: false)
            try #require(await ChatScreenSupport.eventually { visibleNote()?.isRetryTicking == true })
            clock.advance(1)
            try #require(await ChatScreenSupport.eventually { visibleNote()?.accessibilityLabel == "Retrying now…" })
            window.layoutIfNeeded()
            let expired = try #require(visibleNote())
            #expect(!expired.isRetryTicking)
            #expect(expired.bounds.height == lineHeight)
            // Its place in the list can be another one by now: scrolling up draws more rows above it.
            #expect(list.visibleCells.first { expired.isDescendant(of: $0) }?.bounds.height == height)
            try capture(window, name: "retry-now-largest", style: style)

            // Open a new wait before clearing it to check cancellation while a tick is still scheduled.
            clock.now = .now
            var third = raw
            third["awaits"] = try #require(raw["awaits"] as? [String: Any]).merging(["attempt": 3]) { $1 }
            computer.put(Self.waiting(third))
            try #require(await ChatScreenSupport.eventually { visibleNote()?.isRetryTicking == true })
            let counting = try #require(visibleNote())
            #expect(counting.accessibilityLabel == "Retrying in 4 s. Attempt 3.")
            computer.put(Self.waiting(try Self.rawRun("21-details-retry-cleared")))
            try #require(await ChatScreenSupport.eventually { visibleNote() == nil && !counting.isRetryTicking })
        }
    }

    @Test func waitingChatAndMessageSheetRenderInLightAndDark() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for (name, stem) in [("03-details-host-retry", "host-retry"),
                                 ("05-details-auth-required", "sign-in"),
                                 ("10-details-unknown-party-action", "unknown")] {
                var run = try Self.rawRun(name)
                if stem == "sign-in" {
                    // Derived from the sign-in sample, whose optional message is absent.
                    run["awaits"] = try #require(run["awaits"] as? [String: Any]).merging(
                        ["message": ["text": "Open the sign-in page to reconnect the work account.", "from": "plugin"]]) { $1 }
                }
                let computer = ChatListComputer([.passage("Working on the reply.", message: 1), Self.waiting(run)])
                let details = try Self.body(name)
                computer.answer(.sessionDetails) { _ in details }
                let screen = try ChatScreenSupport.makeScreen(client: computer, width: 393, height: 852)
                let (window, controller) = (screen.window, screen.controller)
                defer { controller.invalidateSessionRoute(); window.isHidden = true; window.rootViewController = nil }
                window.overrideUserInterfaceStyle = style
                var context = Self.reportingContext
                // The countdown stands at its beginning.
                context.retryNow = { .distantPast }
                controller.linkScope.runOutcomeContext = context
                #expect(await ChatScreenSupport.eventually {
                    descendants(controller.view).contains { $0 is TranscriptRunOutcomeView }
                })
                window.layoutIfNeeded()
                let note = try #require(descendants(controller.view).compactMap { $0 as? TranscriptRunOutcomeView }.first)
                if stem == "host-retry" {
                    #expect(note.accessibilityLabel == "Retrying in 2 s. Attempt 2.")
                    #expect(note.attributedText?.string == "Retrying in 2 s. Attempt 2. \u{FFFC}")
                } else if stem == "sign-in" {
                    #expect(note.accessibilityLabel == "Waiting for you to sign in to “work account”.")
                }
                try capture(window, name: stem, style: style)
                if stem == "host-retry" {
                    #expect(await ChatScreenSupport.eventually {
                        descendants(controller.view).compactMap { $0 as? UIButton }
                            .first { $0.accessibilityIdentifier == "message-composer-send" }?.accessibilityLabel == "Stop"
                    })
                }
                if stem == "sign-in" || stem == "host-retry" {
                    let note = try #require(descendants(controller.view).compactMap { $0 as? TranscriptRunOutcomeView }.first)
                    #expect(note.accessibilityActivate())
                    #expect(await ChatScreenSupport.eventually { controller.presentedViewController is ReplyErrorDetailViewController })
                    try await Task.sleep(for: .milliseconds(400))
                    window.layoutIfNeeded()
                    try capture(window, name: stem == "host-retry" ? "message-sheet" : "sign-in-message-sheet", style: style)
                    controller.dismiss(animated: false)
                }
            }
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func capture(_ window: UIWindow, name: String, style: UIUserInterfaceStyle) throws {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { window.layer.render(in: $0.cgContext) }
        let data = try #require(image.pngData())
        if let directory = try TestRenders.folder("awaits-renders") {
            try data.write(to: directory.appendingPathComponent("\(name)-\(style == .light ? "light" : "dark").png"))
        }
    }
}

@MainActor private final class RetryTestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(_ seconds: TimeInterval) { now += seconds }
}
