import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct RunEndingPresentationTests {
    private static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }
    private static let locale = Locale(identifier: "en_GB")
    private static let now = Date(timeIntervalSince1970: 1_793_707_200) // 3 November 2026, noon UTC.

    /// The lines about its last run that a chat draws.
    private static func outcomes(_ run: Any?) async -> [AlfonChatEntry] {
        await ChatListSample.drawing([
            .passage("Working on it.", message: 1), .chat(isWorking: false, ["lastRun": run ?? NSNull()]),
        ]).rows.filter { if case .runOutcome = $0 { true } else { false } }
    }

    private static let samples: [(String, String?)] = [
        ("01-completed", nil),
        ("02-max-steps", "The Fonso reached its step limit, so the reply ended here."),
        ("03-error-provider", "The reply stopped because of an error."),
        ("04-error-compaction-unavailable", "The Fonso couldn't make room in its context, so the reply never started."),
        ("05-completed-tool-not-offered", nil),
        ("06-cancelled", "The reply was stopped before it finished."),
        ("07-interrupted", "The Fonso's runner restarted during this reply, so it didn't finish."),
        ("S1-active-compaction-wait", "Making room in the Fonso's context…"),
        ("S2-active-context-ceiling-wait", "Waiting for room in the Fonso's context…"),
        ("S3-paused-auth-required", "Waiting for you to sign in to the model's provider."),
        ("S4-paused-restart", "Waiting for the Fonso's runner to restart."),
        ("S5-context-ceiling", "The Fonso's context is full, so the reply ended here."),
        ("S6-error-transient", "A temporary error stopped the reply."),
        ("S7-error-auth-required", "The model's provider needs you to sign in again."),
        ("S8-error-provider-unavailable", "The model's provider isn't available until tomorrow at 00:00."),
        ("S9-error-context-overflow", "The reply didn't fit in the Fonso's context."),
    ]

    @Test func everyTaggedDetailsAndPageDecodesAndExplainsOnlyItsOutcome() async throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: RunEndingSamplesTestsHelpers.fixtures.path)
            .filter { $0.hasSuffix(".json") && !$0.hasSuffix(".request.json") }.sorted()
        #expect(files.count == 23)
        var detailsCount = 0, pageCount = 0
        for file in files {
            let stem = String(file.dropLast(5))
            let sample = try #require(Self.samples.first { stem.hasPrefix($0.0 + "-") })
            let raw = try RunEndingSamplesTestsHelpers.result(stem)
            let run: TranscriptLastRun
            if stem.contains("-details") {
                let data = try JSONSerialization.data(withJSONObject: raw)
                let details = try JSONDecoder().decode(SessionStop.Details.self, from: data)
                run = try #require(details.lastRun?.transcript)
                #expect(run == AgentTranscriptDecoder.lastRun(from: raw["lastRun"]), "\(file)")
                detailsCount += 1
            } else {
                run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
                pageCount += 1
            }
            #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale) == sample.1, "\(file)")
            #expect(run.isWorthReporting == (sample.1 != nil), "\(file)")
            #expect(await Self.outcomes(raw["lastRun"]) == (sample.1 == nil ? [] : [.runOutcome(run)]), "\(file)")
        }
        #expect(detailsCount == 16)
        #expect(pageCount == 7)
    }

    @Test func unknownCodesStayPlainAndQuietStatesStayQuiet() {
        for run in [TranscriptLastRun(), TranscriptLastRun(state: ""), TranscriptLastRun(state: "completed"),
                    TranscriptLastRun(state: "idle"), TranscriptLastRun(state: "active"),
                    TranscriptLastRun(state: "paused"), TranscriptLastRun(state: "paused", reason: "future")] {
            #expect(run.reportingText == nil)
        }
        #expect(TranscriptLastRun(state: "future_state").reportingText == "The reply ended before it finished.")
        for reason in [nil, "future_reason"] {
            #expect(TranscriptLastRun(state: "interrupted", reason: reason).reportingText == "The reply was interrupted before it finished.")
        }
        // Older turns in a chat end with these three. A turn that stops for the same reason today ends with the error `scope_ended`.
        for reason in ["scope_ended", "scope_not_live", "scope_parent_ended"] {
            #expect(TranscriptLastRun(state: "interrupted", reason: reason).reportingText
                == "The reply stopped because this chat's connection to CortexKit ended. Send a message to go on.")
        }
        for kind in [nil, "future_class"] {
            let error = kind.map { TranscriptLastRun.RunError(class: $0) }
            #expect(TranscriptLastRun(state: "error", error: error).reportingText == "The reply stopped because of an error.")
        }
        #expect(TranscriptLastRun(state: "error", error: .init(class: "provider_unavailable")).reportingText
                == "The model's provider isn't available right now.")
    }

    /// A message can be sent to end at a full limit instead of waiting for room. Whether anything ran decides how the line begins.
    @Test(arguments: [
        ("limit_reached", "Not sent: a spending limit was reached.", "The reply stopped: a spending limit was reached."),
        (nil, "Not sent: a spending limit was reached.", "The reply stopped: a spending limit was reached."),
        ("totals_unsynced", "Not sent: what your other computers have spent can't be checked right now.",
         "The reply stopped: what your other computers have spent can't be checked right now."),
        ("declined", "You didn't allow what this message costs, so it wasn't sent.", "You didn't allow the next step's cost, so it stopped here."),
        ("future_reason", "The reply stopped because of an error.", "The reply stopped because of an error."),
    ]) func aMessageThatEndedAtASpendingLimitSaysWhy(_ reason: String?, notSent: String, stopped: String) throws {
        for (nothingRan, words) in [(true, notSent), (false, stopped)] {
            var limit: [String: Any] = ["scope": "overall", "period": "day", "limitNanos": 20, "spentNanos": 21]
            limit["reason"] = reason
            var error: [String: Any] = ["class": "permanent", "providerCode": "spend_limit_reached", "detail": ["limit": limit]]
            if nothingRan { error["nothingRan"] = true }
            let run = try #require(AgentTranscriptDecoder.lastRun(from: ["runId": "example-run", "state": "error", "error": error]))
            #expect(run.reportingText == words)
            // A kept chat says the same after a restart of the app.
            #expect(try JSONDecoder().decode(TranscriptLastRun.self, from: JSONEncoder().encode(run)).reportingText == words)
        }
    }

    @Test func providerResetUsesTheLocalDayAndTimeAcrossMidnightAndDates() {
        let run = TranscriptLastRun(state: "error", error: .init(class: "provider_unavailable", resetsAtMs: 1_793_750_400_000))
        func line(_ now: Double, calendar: Calendar = Self.calendar) -> String? {
            run.reportingText(now: Date(timeIntervalSince1970: now), calendar: calendar, locale: Self.locale)
        }
        #expect(line(1_793_750_000) == "The model's provider isn't available until tomorrow at 00:00.")
        #expect(line(1_793_750_400) == "The model's provider isn't available right now.")
        #expect(line(1_793_750_401) == "The model's provider isn't available right now.")
        #expect(line(1_793_491_200) == "The model's provider isn't available until 4 Nov 2026 at 00:00.")
        var local = Self.calendar
        local.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        #expect(line(1_793_750_000, calendar: local) == "The model's provider isn't available until 03:00.")
        let laterToday = Int64(Self.now.addingTimeInterval(65 * 60).timeIntervalSince1970 * 1000)
        let sameDayRun = TranscriptLastRun(state: "error", error: .init(class: "provider_unavailable", resetsAtMs: laterToday))
        #expect(sameDayRun.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "The model's provider isn't available until 13:05.")
    }

    @Test func authLinesOmitTheComputerAndMeasureWhatTheyDraw() async throws {
        let runs = [TranscriptLastRun(state: "paused", reason: "auth_required"),
                    TranscriptLastRun(state: "error", error: .init(class: "auth_required"))]
        #expect(runs[0].reportingText == "Waiting for you to sign in to the model's provider.")
        #expect(runs[1].reportingText == "The model's provider needs you to sign in again.")
        for (stem, _) in Self.samples {
            let file = stem + (stem.hasPrefix("S") ? "-details-synthetic" : "-details")
            let run = try #require(AgentTranscriptDecoder.lastRun(from: RunEndingSamplesTestsHelpers.result(file)["lastRun"]))
            guard run.isWorthReporting else { continue }
            for width: CGFloat in [280, 390] {
                let entry = AlfonChatEntry.runOutcome(run)
                let height = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView()
                row.render(entry: entry, onSelectCall: { _ in })
                row.frame = CGRect(x: 0, y: 0, width: width, height: height)
                let hide = try await host(row, width: width, height: height, style: .light)
                defer { hide() }
                let label = try #require(descendants(row).compactMap { $0 as? TranscriptRunOutcomeView }.first)
                #expect(label.text == run.reportingText)
                #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
            }
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @Test func unansweredRecordedCallsKeepTheirOutcomeThroughTheFold() async throws {
        for (file, id, reason, note, spoken) in [
            ("02-max-steps-newest-page", "call_probe", "not_executed", "Not executed", "didn't run: the step limit was reached"),
            ("05-completed-tool-not-offered-newest-page", "call_absent", "denied", "Denied",
                "didn't run: this tool isn't available to the Fonso"),
        ] {
            let page = AgentTranscriptDecoder.decode(try RunEndingSamplesTestsHelpers.result(file))
            let call = try #require(page.messages.flatMap(\.toolCalls).first { $0.callID == id })
            #expect(call.isError)
            #expect(call.unanswered == reason)
            let title = ToolChipPresentation.text(name: call.name, call: call)
            let chip = ToolChipView(name: call.name, call: call)
            #expect(chip.name == title + " · didn't run")
            #expect(chip.accessibilityLabel == title + ", " + spoken)
            let icon = try #require(chip.subviews.compactMap { $0 as? UIImageView }.first)
            #expect(icon.tintColor == .secondaryLabel)
            #expect(icon.image == UIImage(systemName: "minus.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)))
            let folded = await ChatListSample.drawing([
                .call(call.name, message: 1, state: "failed", ["callId": id, "isError": true, "unanswered": reason]),
            ]).rows
            #expect(ChatTranscriptFixture.calls(in: folded).map(\.unanswered) == [reason])
            #expect(folded.contains { if case .fold(let line) = $0 { line.trailing == .note(note, failed: false) }
                else { false } })
            for entry in page.messages.map(AlfonChatEntry.turn) {
                let width: CGFloat = 390
                let height = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView()
                row.render(entry: entry, onSelectCall: { _ in })
                let hide = try await host(row, width: width, height: height, style: .light)
                defer { hide() }
                let matching = descendants(row).compactMap { $0 as? ToolChipView }.filter { $0.call?.callID == id }
                let expectedCount = entry.replyTurn?.toolCalls.contains { $0.callID == id } == true ? 1 : 0
                #expect(matching.count == expectedCount)
                #expect(matching.allSatisfy { $0.accessibilityLabel == title + ", " + spoken })
                #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
            }
            var unknown = call
            unknown.unanswered = "future_reason"
            #expect(ToolChipView(name: call.name, call: unknown).accessibilityLabel == title + ", didn't run")
        }
    }

    @Test func coreGuessSaysOnlyThatCompletionWasNeverRecorded() async throws {
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", text: "A partial answer",
            blockSummaries: [], createdAtMs: 1, completion: .incomplete)
        #expect(message.isAbandoned())
        let entry = AlfonChatEntry.turn(message)
        let width: CGFloat = 390
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView()
        row.render(entry: entry, onSelectCall: { _ in })
        let hide = try await host(row, width: width, height: height, style: .light)
        defer { hide() }
        #expect(descendants(row).compactMap { $0 as? UILabel }.contains { $0.text?.contains("This reply never finished.") == true })
        #expect(ceil(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height) == height)
    }

    @Test func exportsRunEndingLinesAndNeutralChipInBothThemes() async throws {
        let raw = try RunEndingSamplesTestsHelpers.result("02-max-steps-newest-page")
        let page = AgentTranscriptDecoder.decode(raw)
        let paused = try #require(AgentTranscriptDecoder.lastRun(from: RunEndingSamplesTestsHelpers.result("S3-paused-auth-required-details-synthetic")["lastRun"]))
        let unavailable = try #require(AgentTranscriptDecoder.lastRun(from: RunEndingSamplesTestsHelpers.result("S8-error-provider-unavailable-details-synthetic")["lastRun"]))
        let maxSteps = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        let entries = await ChatListSample.drawing(ChatListSample.entries(page.messages)).rows
            + [.runOutcome(maxSteps), .runOutcome(paused), .runOutcome(unavailable)]
        for (style, name): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
            let canvas = UIView()
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let width: CGFloat = 390
            var y: CGFloat = 20
            for entry in entries {
                let height = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView()
                row.render(entry: entry, onSelectCall: { _ in })
                row.frame = CGRect(x: 0, y: y, width: width, height: height)
                canvas.addSubview(row)
                y += height + 20
            }
            let hide = try await host(canvas, width: width, height: y, style: style)
            defer { hide() }
            var drawn = false
            let png = UIGraphicsImageRenderer(bounds: canvas.bounds).pngData { _ in
                drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
            #expect(drawn)
            if let destination = try TestRenders.folder("run-ending-renders") {
                try png.write(to: destination.appendingPathComponent("\(name).png"))
                print("run ending render: \(destination.appendingPathComponent("\(name).png").path)")
            }
        }
    }

    private func host(_ view: UIView, width: CGFloat, height: CGFloat,
                      style: UIUserInterfaceStyle) async throws -> @MainActor () -> Void {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(600, height))
        window.overrideUserInterfaceStyle = style
        let controller = UIViewController()
        controller.view.addSubview(view)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let hide: @MainActor () -> Void = {
            window.isHidden = true
            previous?.makeKey()
        }
        do {
            try await AppearanceProbe().show(controller, in: window)
        } catch {
            hide()
            throw error
        }
        view.layoutIfNeeded()
        return hide
    }
}

@MainActor
extension RunEndingPresentationTests {
    @Test func capacityWaitRunEndUsesTheResetIfServed() throws {
        let data = try CapacityWaitSamples.data("03-run-end.json")
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        let details = try JSONDecoder().decode(SessionStop.Details.self, from: data)
        #expect(details.lastRun?.transcript == run)
        #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "No answer: the Fonso's account was busy with other replies. It's checked again at 22 Nov 2026 at 10:09.")
        run.error?.resetsAtMs = nil
        #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "No answer: the Fonso's account was busy with other replies.")
    }

    @Test func accountWaitRunEndSamplesUseProviderCodesAndPreserveMeasuredHeight() async throws {
        let samples = [
            ("09-run-end-limit.json", "No answer: the Fonso's account is at its usage limit. It resets in \(26_721.formatted()) days, on Fri at 00:00."),
            ("10-run-end-selection.json", "No answer yet: no account could take this turn."),
            ("11-run-end-no-timing.json", "No answer: the Fonso's account is at its usage limit."),
            ("12-run-end-final.json", "No answer: none of the Fonso's accounts can take this turn."),
        ]
        for (sample, sentence) in samples {
            let data = try AccountWaitSamples.data(sample)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let run = try #require(AgentTranscriptDecoder.lastRun(from: object["lastRun"]))
            let details = try JSONDecoder().decode(SessionStop.Details.self, from: data)
            #expect(details.lastRun?.transcript == run)
            #expect(run.error?.providerCode != nil)
            #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale) == sentence)
            try await expectOutcomeHeight(run, widths: [180, 320])
            #expect(await Self.outcomes(object["lastRun"]) == [.runOutcome(run)])
        }
    }

    @Test func aTurnWhoseSpendingApprovalNoLongerFitsAsksForANewMessage() throws {
        func words(_ cause: String?) throws -> String? {
            var error: [String: Any] = ["class": "permanent", "providerCode": "account_selection_final"]
            error["cause"] = cause
            let run = try #require(AgentTranscriptDecoder.lastRun(from: ["state": "error", "runId": "run-1", "error": error]))
            return run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
        }
        #expect(try words("spending_placement_changed")
            == "No answer: the spending check was for a different key or cost. Send a new message to check the current cost.")
        #expect(try words("something_new") == "No answer: none of the Fonso's accounts can take this turn.")
    }

    /// The message had arrived, so the line under the reply doesn't say that it wasn't sent.
    @Test func aTurnWhoseMessageCouldNotBeCheckedSaysSo() throws {
        let run = try #require(AgentTranscriptDecoder.lastRun(from: [
            "state": "error", "runId": "run-1", "error": ["class": "permanent", "providerCode": "pre_user_unavailable"]]))
        #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "No answer: a part of CortexKit couldn't check your message.")
    }

    @Test func taggedRunEndLimitsKeepTheirWindowAndExplainWhenItResets() throws {
        let fixtures = TestFolders.fixtures
            .appendingPathComponent("phone-reader-limit-window-v3")
        let hourAndMinutes = Date(timeIntervalSince1970: 1_799_992_800) // 15 January 2027, 06:00 UTC.
        let minutes = Date(timeIntervalSince1970: 4_102_443_300) // 31 December 2099, 23:35 UTC.
        let samples: [(String, String?, Date, String)] = [
            ("01-last-run-five-hour.json", "five_hour", hourAndMinutes,
             "No answer: the Fonso's account is at its 5-hour limit. It resets in 2 h 14 min, at 08:14."),
            ("02-last-run-seven-day.json", "seven_day", hourAndMinutes,
             "No answer: the Fonso's account is at its weekly limit. It resets in 2 h 14 min, at 08:14."),
            ("03-last-run-window-unknown.json", nil, hourAndMinutes,
             "No answer: the Fonso's account is at its usage limit. It resets in 2 h 14 min, at 08:14."),
            // A retry delay isn't a reset time. Only the second Thalamus
            // recording includes the actual reset, so only it counts down.
            ("04-last-run-seven-day-thalamus.json", "seven_day", minutes,
             "No answer: the Fonso's account is at its weekly limit."),
            ("05-last-run-chatgpt-usage-limit-thalamus.json", "seven_day", Date(timeIntervalSince1970: 1_797_649_200),
             "No answer: the Fonso's account is at its weekly limit. It resets in 1 h 5 min, at 04:05."),
        ]
        for (file, window, now, sentence) in samples {
            let data = try Data(contentsOf: fixtures.appendingPathComponent(file))
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let run = try #require(AgentTranscriptDecoder.lastRun(from: object["lastRun"]))
            let details = try JSONDecoder().decode(SessionStop.Details.self, from: data)
            #expect(details.lastRun?.error == run.error, Comment(rawValue: file))
            #expect(run.error?.limitWindow == window, Comment(rawValue: file))
            #expect(run.reportingText(now: now, calendar: Self.calendar, locale: Self.locale) == sentence,
                    Comment(rawValue: file))
        }
    }

    @Test func otherRunEndLimitWindowsKeepTheirValueWithoutInventingAReset() throws {
        for (window, sentence) in [
            ("monthly", "No answer: the Fonso's account is at its monthly limit."),
            ("credit", "No answer: the Fonso's account is out of credit."),
            ("future_window", "No answer: the Fonso's account is at its usage limit."),
        ] {
            let run = try #require(AgentTranscriptDecoder.lastRun(from: [
                "state": "error", "error": ["class": "transient",
                "providerCode": "account_limit_exhausted", "limitWindow": window],
            ]))
            #expect(run.error?.limitWindow == window)
            #expect(run.reportingText == sentence)
        }
    }

    @Test func accountRunEndCountdownChangesWordingWithTheTimeRemaining() throws {
        let reset = Date(timeIntervalSince1970: 1_794_061_800) // 7 November 2026, 14:30 UTC.
        let run = try #require(AgentTranscriptDecoder.lastRun(from: [
            "state": "error", "error": ["class": "transient", "providerCode": "account_limit_exhausted",
            "resetsAtMs": Int64(reset.timeIntervalSince1970 * 1000)],
        ]))
        let bands: [(TimeInterval, String)] = [
            (59, "It resets in under a minute."),
            (1_500, "It resets in 25 min."),
            (8_040, "It resets in 2 h 14 min, at 14:30."),
            (259_200, "It resets in 3 days, on Sat at 14:30."),
            (-60, "It reset at 14:30."),
        ]
        for (remaining, suffix) in bands {
            let now = reset.addingTimeInterval(-remaining)
            #expect(run.reportingText(now: now, calendar: Self.calendar, locale: Self.locale)
                == "No answer: the Fonso's account is at its usage limit. \(suffix)")
        }
        #expect(run.reportingText(now: reset.addingTimeInterval(-259_200), calendar: Self.calendar, locale: Locale(identifier: "en_US"))
            == "No answer: the Fonso's account is at its usage limit. It resets in 3 days, on Sat at 2:30\u{202F}PM.")
    }

    @Test func accountRunEndCountdownTicksOnTheMinuteWithoutChangingHeight() async throws {
        let reset = Date(timeIntervalSince1970: 1_794_061_815) // 7 November 2026, 14:30:15 UTC.
        let clock = ResetCountdownClock(now: reset.addingTimeInterval(-86_413))
        let run = TranscriptLastRun(state: "error", error: .init(class: "transient",
            resetsAtMs: Int64(reset.timeIntervalSince1970 * 1000), providerCode: "account_limit_exhausted"))
        let context = TranscriptRunOutcomeView.ReportingContext(now: clock.now, calendar: Self.calendar,
            locale: Self.locale, retryNow: { clock.now }, countdownSleep: { await clock.sleep(for: $0) })
        let width: CGFloat = 135
        let height = TranscriptRunOutcomeView.height(for: run, width: width, context: context)
        let note = TranscriptRunOutcomeView(outcome: run, context: context)
        note.reserveCountdownHeight(width: width)
        let hide = try await host(note, width: width, height: height, style: .light)
        defer { note.setDisplaying(false); clock.wake(at: clock.now); hide() }
        func checkHeight() {
            #expect(ceil(note.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height) <= height)
            #expect(note.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height == height)
        }

        note.setDisplaying(true)
        try #require(await ChatScreenSupport.eventually { clock.delays == [.seconds(58)] })
        #expect(note.accessibilityLabel == "No answer: the Fonso's account is at its usage limit. It resets in 1 day, on Sat at 14:30.")
        checkHeight()

        clock.wake(at: clock.now.addingTimeInterval(58))
        try #require(await ChatScreenSupport.eventually { clock.delays == [.seconds(58), .seconds(60)] })
        #expect(note.accessibilityLabel == "No answer: the Fonso's account is at its usage limit. It resets in 23 h 59 min, at 14:30.")
        checkHeight()

        clock.wake(at: reset.addingTimeInterval(45))
        try #require(await ChatScreenSupport.eventually {
            note.accessibilityLabel == "No answer: the Fonso's account is at its usage limit. It reset at 14:30."
        })
        #expect(clock.delays.count == 2)
        checkHeight()
    }

    @MainActor
    private final class ResetCountdownClock {
        var now: Date
        private(set) var delays: [Duration] = []
        private var sleeper: CheckedContinuation<Void, Never>?

        init(now: Date) { self.now = now }

        func sleep(for delay: Duration) async {
            delays.append(delay)
            await withCheckedContinuation { sleeper = $0 }
        }

        func wake(at date: Date) {
            now = date
            sleeper?.resume()
            sleeper = nil
        }
    }

    @Test func accountRunEndTimesUseTheResetAndUnknownCodesKeepExistingLines() throws {
        let raw: [String: Any] = ["state": "error", "error": ["class": "transient",
            "providerCode": "account_limit_exhausted", "retryAfterSecs": 120.0,
            "resetsAtMs": Int64(Self.now.addingTimeInterval(90).timeIntervalSince1970 * 1000)]]
        let run = try #require(AgentTranscriptDecoder.lastRun(from: raw))
        #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "No answer: the Fonso's account is at its usage limit. It resets in 1 min.")
        var withoutReset = run
        withoutReset.error?.resetsAtMs = nil
        // Relative timing alone has no served run-end timestamp to anchor it to.
        #expect(withoutReset.reportingText == "No answer: the Fonso's account is at its usage limit.")
        var unknown = run
        unknown.error?.providerCode = "future_account_code"
        #expect(unknown.reportingText == "A temporary error stopped the reply.")
        unknown.error?.providerCode = nil
        #expect(unknown.reportingText == "A temporary error stopped the reply.")
    }
}

extension RunEndingPresentationTests {
    private static let outputLimitLine = "The reply stopped: the model hit its output limit three times in a row."
    private static let toolLoopLine = "The reply stopped: the Fonso kept repeating the same action with the same result."

    @Test func runawayRunSamplesDecodeAndExplainWhyTheReplyStopped() async throws {
        for (sample, code, line) in [
            ("01-last-run-output-limit", "output_limit", Self.outputLimitLine),
            ("02-last-run-tool-loop", "tool_loop", Self.toolLoopLine),
        ] {
            let data = try RunStoppedSamples.data(sample)
            let raw = try RunStoppedSamples.result(data)
            let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
            let details = try JSONDecoder().decode(SessionStop.Details.self, from: data)
            #expect(details.lastRun?.transcript == run)
            #expect(run.state == "error")
            #expect(run.reason == "error")
            #expect(run.error?.class == "permanent")
            #expect(run.error?.providerCode == code)
            #expect(run.reportingText == line)
            #expect(await Self.outcomes(raw["lastRun"]) == [.runOutcome(run)])
            try await expectOutcomeHeight(run, widths: [180, 402], expected: line)
        }
    }

    @Test func permanentErrorLinesCoverEveryRunnerCode() throws {
        let providerStoppedRequest = [
            "provider_error", "cyber_policy", "bio_policy", "misalignment_policy_violation", "content_filter",
            "access_terminated_error", "output_ceiling", "response_deadline", "context_overflow",
        ]
        let stoppedWithoutProviderRefusal = [
            "host_policy_refused", "routing_decision_refused", "account_changed",
        ]
        let ownWords = [
            ("pre_user_unavailable", "No answer: a part of CortexKit couldn't check your message."),
            ("account_limit_exhausted", "No answer: the Fonso's account is at its usage limit."),
            ("account_selection_refused", "No answer yet: no account could take this turn."),
            ("account_selection_final", "No answer: none of the Fonso's accounts can take this turn."),
            ("concurrency_full", "No answer: the Fonso's account was busy with other replies."),
            ("billing_exhausted", "No answer: the Fonso's account is out of credit."),
            ("credential_vault_unavailable", "No answer: the Credential Vault on the computer couldn't be reached in time."),
            ("tls_untrusted", "No answer: the connection to the model's provider isn't trusted. "
                + "A company network or an antivirus program may be inspecting it."),
            ("tls_expired", "No answer: the certificate on the connection to the model's provider has expired. "
                + "Check the date and time of the Fonso's computer."),
            ("tls_wrong_host", "No answer: something else answered in place of the model's provider. "
                + "Check the network of the Fonso's computer, for example for a sign-in page."),
            ("proxy_unreachable", "No answer: the proxy of the Fonso's computer doesn't answer. "
                + "Check the network of that computer, or its proxy settings."),
            ("proxy_refused", "No answer: the proxy of the Fonso's computer doesn't let it reach the model's provider. "
                + "Whoever runs that network can allow it."),
            ("proxy_wants_sign_in", "No answer: the proxy of the Fonso's computer wants a sign-in. "
                + "Add it to the proxy settings of that computer."),
            ("insufficient_quota", "No answer: the Fonso's account is out of credit."),
            ("output_limit", Self.outputLimitLine),
            ("tool_loop", Self.toolLoopLine),
            ("reasoning_deadline", "The reply stopped: the model reached its time limit."),
            ("scope_ended", "The reply stopped because this chat's connection to CortexKit ended. Send a message to go on."),
        ]
        let providerLine = "The model's provider refused the request."
        let plainLine = "The reply stopped because of an error."
        let table = providerStoppedRequest.map { ($0, providerLine) }
            + stoppedWithoutProviderRefusal.map { ($0, plainLine) } + ownWords
        #expect(Set(table.map { $0.0 }).count == 30)

        for state in ["error", "failed"] {
            func line(_ code: String?, class kind: String = "permanent") throws -> String? {
                var error = ["class": kind]
                error["providerCode"] = code
                let run = try #require(AgentTranscriptDecoder.lastRun(from: ["state": state, "error": error]))
                return run.reportingText
            }
            for (code, expected) in table {
                #expect(try line(code) == expected, "\(state): \(code)")
            }
            #expect(try line(nil) == plainLine)
            #expect(try line("future_runner_code") == plainLine)
            #expect(try line("future_runner_code", class: "transient") == "A temporary error stopped the reply.")
        }
    }

    @Test func exportsStoppedRunChatBottomsAt402PointsInBothThemes() async throws {
        func lastRun(_ sample: String) throws -> [String: Any] {
            try #require(RunStoppedSamples.result(RunStoppedSamples.data(sample))["lastRun"] as? [String: Any])
        }
        let outputLimit = try lastRun("01-last-run-output-limit")
        let toolLoop = try lastRun("02-last-run-tool-loop")
        var hostRefused = outputLimit
        hostRefused["error"] = try #require(outputLimit["error"] as? [String: Any])
            .merging(["providerCode": "host_policy_refused"]) { $1 }
        let raw = try RunStoppedSamples.result(RunStoppedSamples.data("04-unsent-tool-loop"))
        let receipt = try #require((raw["queuedSends"] as? [[String: Any]])?.first)
        let followUp = ChatListSample.waiting("Please send the summary when it's ready.",
                                              id: try #require(receipt["clientMessageId"] as? String), state: "refused", receipt)
        let width: CGFloat = 402
        let destination = TestFolders.repository
            .appendingPathComponent(".cortexkit/internal-docs/investigations/run-stopped-lines")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        for (name, run, hasUnsent) in [
            ("output-limit", outputLimit, false), ("tool-loop", toolLoop, false),
            ("host-policy-refused", hostRefused, false), ("tool-loop-unsent", toolLoop, true),
        ] {
            let computer = ChatListComputer([
                .person("Could you check the release notes?", message: 1),
                .passage("I'll check the notes against the changes.", message: 2),
                .chat(isWorking: false, ChatListSample.sendsAgain.merging(["lastRun": run]) { $1 }),
            ] + (hasUnsent ? [followUp] : []))
            let rig = SendingRig()
            rig.studio.chat = computer
            rig.studio.comes()
            let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", outbox: rig.driver)
            defer { screen.window.isHidden = true }
            func held() -> Bool { screen.controller.drawnRows.contains { if case .heldSend = $0 { true } else { false } } }
            func outcome() -> TranscriptLastRun? {
                screen.controller.drawnRows.lazy.compactMap { if case .runOutcome(let run) = $0 { run } else { nil } }.first
            }
            #expect(await ChatScreenSupport.eventually { outcome() != nil && held() == hasUnsent })
            if hasUnsent {
                #expect(await ChatScreenSupport.eventually { screen.controller.own.buttons(of: followUp.id).contains { $0.command == .sendAgain } })
                screen.controller.refreshScreen()
            }
            let entries = screen.controller.drawnRows
            for (style, theme): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
                let canvas = UIView()
                canvas.backgroundColor = AgentPagePalette.UIColors.paper
                var y: CGFloat = 16
                for entry in entries {
                    let height = TranscriptRowView.height(entry: entry, width: width)
                    let row = TranscriptRowView()
                    row.render(entry: entry, onSelectCall: { _ in })
                    row.frame = CGRect(x: 0, y: y, width: width, height: height)
                    canvas.addSubview(row)
                    y += height
                }
                let hide = try await host(canvas, width: width, height: y + 16, style: style)
                defer { hide() }
                let views = descendants(canvas)
                #expect(views.compactMap { $0 as? TranscriptRunOutcomeView }.first?.text == outcome()?.reportingText)
                let action = views.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "held-send-again" }
                #expect(action?.title(for: .normal) == (hasUnsent ? "Send again" : nil))
                #expect(views.compactMap { $0 as? UILabel }.contains { $0.text == "Didn’t reach the chat" } == hasUnsent)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 3
                var drawn = false
                let png = UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).pngData { _ in
                    drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
                }
                try #require(drawn)
                try png.write(to: destination.appendingPathComponent("\(name)-\(theme).png"))
            }
        }
    }

    private func expectOutcomeHeight(_ run: TranscriptLastRun, widths: [CGFloat], expected: String? = nil) async throws {
        let entry = AlfonChatEntry.runOutcome(run)
        for width in widths {
            let measured = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView()
            row.render(entry: entry, onSelectCall: { _ in })
            let hide = try await host(row, width: width, height: measured, style: .light)
            defer { hide() }
            let label = try #require(descendants(row).compactMap { $0 as? TranscriptRunOutcomeView }.first)
            if let expected { #expect(label.text == expected) }
            let drawn = ceil(label.textRect(forBounds: label.bounds, limitedToNumberOfLines: 0).height)
            let reserved = TranscriptRunOutcomeView.height(for: run, width: label.bounds.width)
            #expect(ceil(label.bounds.height) == reserved, "\(width) pt")
            if run.limitReset(locale: .current) != nil { #expect(drawn <= reserved, "\(width) pt") }
            else { #expect(drawn == reserved, "\(width) pt") }
        }
    }
}

@MainActor
extension RunEndingPresentationTests {
    /// A run paused at a spending limit names the limit and when the run goes
    /// on, from Chat Views' `lastRun.spendLimit`; the finished run says nothing.
    @Test func spendLimitSamplesDecodeAndReport() throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-spend-limit-v1")
        let pausedAt = Date(timeIntervalSince1970: 1_900_000_235) // 65 s before the limit resets.
        let limit = "Paused: the next step could cost more than the project's $0.20 daily spending limit has left. "
            + "$0.19 is spent or held back today."
        let room = "by itself when there is room: after other work has finished, after you raise the limit, or when it resets"
        let samples: [(String, String?, String?)] = [
            ("01-last-run-paused-card-open.json", "example-card",
             "\(limit) It goes on when you approve the card, or \(room) in 1 min."),
            ("02-last-run-paused-no-card.json", nil, "\(limit) It goes on \(room) in 1 min."),
            ("03-last-run-resumed-and-finished.json", nil, nil),
        ]
        for (file, card, sentence) in samples {
            let data = try Data(contentsOf: folder.appendingPathComponent(file))
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let run = try #require(AgentTranscriptDecoder.lastRun(from: object["lastRun"]))
            #expect(run.spendLimit?.cardId == card, Comment(rawValue: file))
            #expect(run.reportingText(now: pausedAt, calendar: Self.calendar, locale: Self.locale) == sentence,
                    Comment(rawValue: file))
        }
    }

    @Test func spendLimitLineNamesWhoseLimitWhatWasSpentAndWhenItGoesOn() {
        func paused(_ limit: TranscriptLastRun.SpendLimit?, awaiting: Bool = true) -> TranscriptLastRun {
            TranscriptLastRun(runID: "run", state: "paused", reason: "spend_limit",
                              awaits: awaiting ? .init(party: "runner", reason: "spend_limit") : nil,
                              spendLimit: limit)
        }
        let resets: Int64 = (1_793_707_200 + 2 * 3_600 + 14 * 60) * 1_000 // 14:14 UTC, 2 h 14 min after noon.
        let goesOn = "It goes on when the limit resets in 2 h 14 min, at 14:14."
        let withRoom = "It goes on by itself when there is room: after other work has finished, after you raise the limit, "
            + "or when it resets in 2 h 14 min, at 14:14."
        let cases: [(TranscriptLastRun, String)] = [
            (paused(.init(scope: "alfonso", id: "agent-a", period: "month", limitNanos: 5_000_000_000,
                          spentNanos: 4_820_000_000, resetsAtMs: resets)),
             "Paused: the Fonso's next step could cost more than its $5.00 monthly spending limit has left. "
                + "$4.82 is spent or held back this month. \(withRoom)"),
            (paused(.init(scope: "alfonso", id: "agent-a", period: "month", limitNanos: 5_000_000_000,
                          spentNanos: 5_120_000_000, resetsAtMs: resets)),
             "Paused: the Fonso reached its $5.00 monthly spending limit. $5.12 spent this month. \(goesOn)"),
            (paused(.init(scope: "overall", period: "day", limitNanos: 5_000_000_000, spentNanos: 5_000_000_000, resetsAtMs: resets)),
             "Paused: your $5.00 daily spending limit is reached. \(goesOn)"),
            (paused(.init(scope: "overall", period: "day", limitNanos: 5_000_000_000, spentNanos: 2_800_000_000, resetsAtMs: resets)),
             "Paused: the next step could cost more than your $5.00 daily spending limit has left. "
                + "$2.80 is spent or held back today. \(withRoom)"),
            (paused(.init(scope: "sign_in", id: "key-1", period: "day", limitNanos: 2_000_000_000,
                          spentNanos: 1_500_000_000, resetsAtMs: resets)),
             "Paused: the next step could cost more than the $2.00 daily spending limit of the Fonso's sign-in has left. "
                + "$1.50 is spent or held back today. \(withRoom)"),
            // Of two keys of one provider, the name says which limit it is. The rest of the id never shows.
            (paused(.init(scope: "sign_in", id: "apikey:example-provider:Second key", period: "day", limitNanos: 1_000_000_000,
                          spentNanos: 1_000_000_000, resetsAtMs: resets)),
             "Paused: the sign-in “Second key” reached its $1.00 daily spending limit. \(goesOn)"),
            (paused(.init(scope: "sign_in", id: "apikey:example-provider:Second key", period: "month", limitNanos: 2_000_000_000,
                          spentNanos: 1_500_000_000, resetsAtMs: resets)),
             "Paused: the next step could cost more than the $2.00 monthly spending limit of the sign-in “Second key” has left. "
                + "$1.50 is spent or held back this month. \(withRoom)"),
            (paused(.init(scope: "sign_in", id: "apikey:example-provider", period: "day", limitNanos: 1_000_000_000,
                          spentNanos: 1_000_000_000, resetsAtMs: resets)),
             "Paused: the Fonso's sign-in reached its $1.00 daily spending limit. \(goesOn)"),
            (paused(.init(scope: "overall", period: "month", limitNanos: 50_000_000_000, resetsAtMs: resets)),
             "Paused: your $50.00 monthly spending limit is reached. \(goesOn)"),
            // A scope added later still names the amount; a period added later doesn't.
            (paused(.init(scope: "team", period: "day", limitNanos: 1_000_000_000, resetsAtMs: resets)),
             "Paused: a $1.00 daily spending limit was reached. \(goesOn)"),
            (paused(.init(scope: "project", period: "week", limitNanos: 1_000_000_000, resetsAtMs: resets)),
             "Paused: a spending limit was reached. \(goesOn)"),
            // No reset time: the line names the limit alone.
            (paused(.init(scope: "project", period: "day", limitNanos: 1_000_000_000)),
             "Paused: the project reached its $1.00 daily spending limit."),
            (paused(nil), "Paused: a spending limit was reached."),
            // An older runner's pause with no wait still shows.
            (paused(.init(scope: "project", period: "day", limitNanos: 1_000_000_000, resetsAtMs: resets),
                    awaiting: false),
             "Paused: the project reached its $1.00 daily spending limit. \(goesOn)"),
        ]
        for (run, sentence) in cases {
            #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale) == sentence)
        }
        let after = Self.now.addingTimeInterval(3 * 3_600)
        #expect(cases[0].0.reportingText(now: after, calendar: Self.calendar, locale: Self.locale)
            == "Paused: the Fonso's next step could cost more than its $5.00 monthly spending limit has left. "
            + "$4.82 is spent or held back this month. The limit reset at 14:14.")
    }

    /// The limit may not be reached at all, and then no words may say so.
    @Test func aPauseForAnotherReasonNeverSaysThatTheLimitIsReached() {
        func words(_ reason: String?, card: String? = nil) -> String? {
            TranscriptLastRun(runID: "run", state: "paused", reason: "spend_limit",
                              awaits: .init(party: "runner", reason: "spend_limit"),
                              spendLimit: .init(scope: "overall", period: "day", limitNanos: 5_000_000_000, spentNanos: 1_200_000_000,
                                                resetsAtMs: 1_793_715_240_000, reason: reason, cardId: card))
                .reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
        }
        let unseen = "Paused: CortexKit can't see what your other computers have spent. "
            + "You chose to stop paid work until they're connected again. It goes on by itself then"
        #expect(words("totals_unsynced") == unseen + ".")
        #expect(words("totals_unsynced", card: "card") == unseen + ", or when you approve the card.")
        #expect(words("a_later_reason") == "Paused: a spending limit holds this work for now. It goes on by itself.")
        #expect(words("limit_reached") == words(nil))
    }

    /// A member of the wrong type drops only that part: the pause still shows,
    /// with what could be read.
    @Test func aMistypedSpendLimitMemberKeepsThePause() throws {
        let data = Data(#"{"lastRun":{"state":"paused","reason":"spend_limit","spendLimit":{"scope":"project","period":"day","limitNanos":"lots","resetsAtMs":1793715240000}}}"#.utf8)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let run = try #require(AgentTranscriptDecoder.lastRun(from: object["lastRun"]))
        #expect(run.spendLimit?.limitNanos == nil && run.spendLimit?.scope == "project")
        #expect(run.reportingText(now: Self.now, calendar: Self.calendar, locale: Self.locale)
            == "Paused: a spending limit was reached. It goes on when the limit resets in 2 h 14 min, at 14:14.")
    }

    /// The row keeps room for the longest countdown, so the minute redraw never moves other rows.
    @Test func aSpendLimitPauseReservesItsCountdownHeight() async throws {
        let resets = Int64(Date().timeIntervalSince1970 * 1_000) + 26 * 3_600_000
        let run = TranscriptLastRun(runID: "run", state: "paused", reason: "spend_limit",
                                    awaits: .init(party: "runner", reason: "spend_limit"),
                                    spendLimit: .init(scope: "project", period: "day", limitNanos: 5_000_000_000,
                                                      spentNanos: 4_900_000_000, resetsAtMs: resets, cardId: "card"))
        #expect(run.limitReset(locale: .current) != nil)
        try await expectOutcomeHeight(run, widths: [280, 402])
    }

    /// The same line while the chat is open and when it's opened later. Without all four names it's the general one.
    @Test func aRefusedEffortNamesTheProgramTheEffortTheModelAndTheProvider() throws {
        let folder = TestFolders.fixtures.appendingPathComponent("chat-list-effort-unavailable-v1")
        for name in ["confirmed", "missing"] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
            let file = try #require(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
            for seen in ["live", "reopened"] {
                let raw = try #require(file[seen]?["lastRun"])
                let read = try #require(AgentTranscriptDecoder.lastRun(from: raw))
                let decoded = try JSONDecoder().decode(TranscriptLastRun.self, from: JSONSerialization.data(withJSONObject: raw))
                for run in [read, decoded] {
                    guard name == "confirmed" else {
                        #expect(run.reportingText == "The reply stopped because of an error.")
                        continue
                    }
                    #expect(run.reportingText
                        == "OpenCode 2 could not use xhigh with Claude Opus 5.6 on Anthropic Platform. Choose another effort.")
                    #expect(run.error?.refusedEffort(languages: ["tr"])
                        == "OpenCode 2, Anthropic Platform üzerinde Claude Opus 5.6 ile xhigh düzeyini kullanamadı. Başka bir düşünme düzeyi seçin.")
                    let chinese = try #require(run.error?.refusedEffort(languages: ["zh-Hans"]))
                    #expect(chinese.hasSuffix("请选择另一个思考强度。") && !chinese.contains("。 "))
                }
            }
        }
    }

    @Test func outOfCreditSamplesDecodeAndReport() throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-out-of-credit-v1")
        func result(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
            let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(envelope["result"] as? [String: Any])
        }
        func details(_ name: String) throws -> TranscriptLastRun {
            let data = try JSONSerialization.data(withJSONObject: result(name))
            return try #require(JSONDecoder().decode(SessionStop.Details.self, from: data).lastRun?.transcript)
        }
        let detail = try details("01-details-out-of-credit")
        for name in ["01-details-out-of-credit", "02-newest-page-out-of-credit"] {
            let run = try #require(AgentTranscriptDecoder.lastRun(from: result(name)["lastRun"]))
            #expect(run.error?.providerCode == "billing_exhausted")
            #expect(run.reportingText == "No answer: the Fonso's account is out of credit.")
        }
        var failed = detail
        failed.state = "failed"
        #expect(failed.reportingText == "No answer: the Fonso's account is out of credit.")
        let noCode = try details("04-details-permanent-no-code")
        #expect(noCode.error?.providerCode == nil)
        #expect(noCode.reportingText == "The reply stopped because of an error.")
    }

    @Test func accountPauseSamplesDecodeAndReport() async throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-account-pause-v1")
        func result(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
            let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(envelope["result"] as? [String: Any])
        }
        let details = try result("01-details-paused")
        let completed = try result("04-details-resumed-and-finished")
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        for name in ["01-details-paused", "02-newest-page-paused"] {
            let raw = try result(name)["lastRun"]
            let run = try #require(AgentTranscriptDecoder.lastRun(from: raw))
            #expect(run.resumeNotBeforeMs == 1_790_000_600_000)
            #expect(run.reportingText(now: now, calendar: Self.calendar, locale: Self.locale)
                    == "Paused: the account's usage limit was reached. Next try: 14:23.")
            #expect(await Self.outcomes(raw) == [.runOutcome(run)])
        }
        #expect(AgentTranscriptDecoder.lastRun(from: completed["lastRun"])?.reportingText == nil)

        // Derived from the paused details sample, with its resume time omitted.
        var withoutTime = try #require(details["lastRun"] as? [String: Any])
        withoutTime.removeValue(forKey: "resumeNotBeforeMs")
        let undated = try #require(AgentTranscriptDecoder.lastRun(from: withoutTime))
        #expect(undated.reportingText == "Paused: the account's usage limit was reached.")
    }

    @Test func exportAccountPauseUnderReplyInBothThemes() async throws {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-account-pause-v1/02-newest-page-paused.json")
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder)) as? [String: Any])
        let result = try #require(envelope["result"] as? [String: Any])
        let page = AgentTranscriptDecoder.decode(result)
        let run = try #require(AgentTranscriptDecoder.lastRun(from: result["lastRun"]))
        let reply = try #require(page.messages.last)
        for (style, name): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
            let canvas = UIView()
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            let width: CGFloat = 390
            var y: CGFloat = 20
            for entry in [AlfonChatEntry.turn(reply), .runOutcome(run)] {
                let height = TranscriptRowView.height(entry: entry, width: width)
                let row = TranscriptRowView()
                row.render(entry: entry, onSelectCall: { _ in })
                row.frame = CGRect(x: 0, y: y, width: width, height: height)
                canvas.addSubview(row)
                y += height + 12
            }
            let hide = try await host(canvas, width: width, height: y + 20, style: style)
            defer { hide() }
            let label = try #require(descendants(canvas).compactMap { $0 as? TranscriptRunOutcomeView }.first)
            #expect(label.textColor == .secondaryLabel)
            var drawn = false
            let png = UIGraphicsImageRenderer(bounds: canvas.bounds).pngData { _ in
                drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
            #expect(drawn)
            if let destination = try TestRenders.folder("account-pause-renders") {
                try png.write(to: destination.appendingPathComponent("\(name).png"))
            }
        }
    }
}

@MainActor
extension RunEndingPresentationTests {
    enum MediaLimitSamples {
        static var folder: URL {
            TestFolders.fixtures
                .appendingPathComponent("phone-reader-media-limit-v1")
        }

        static func data(_ name: String) throws -> Data {
            try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        }

        static func object(_ name: String) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        }
    }

    private static let mediaLimitLine = "The reply stopped: an attachment is more than this model can take."

    @Test func mediaLimitRunEndingShowsAttachmentLine() async throws {
        let raw = try MediaLimitSamples.object("01-last-run-media-limit")
        let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        let details = try JSONDecoder().decode(SessionStop.Details.self, from: MediaLimitSamples.data("01-last-run-media-limit"))
        #expect(details.lastRun?.transcript == run)
        #expect(run.state == "error")
        #expect(run.reason == "error")
        #expect(run.error?.class == "permanent")
        #expect(run.error?.providerCode == "media_limit_exceeded")
        #expect(run.reportingText == Self.mediaLimitLine)
        #expect(await Self.outcomes(raw["lastRun"]) == [.runOutcome(run)])
        try await expectOutcomeHeight(run, widths: [180, 402], expected: Self.mediaLimitLine)
    }

    @Test func mediaLimitProviderCodeOnlyReadsThePlainErrorLine() async throws {
        let raw = try MediaLimitSamples.object("02-last-run-provider-code-only")
        let run = try #require(AgentTranscriptDecoder.lastRun(from: raw["lastRun"]))
        let details = try JSONDecoder().decode(SessionStop.Details.self, from: MediaLimitSamples.data("02-last-run-provider-code-only"))
        #expect(details.lastRun?.transcript == run)
        #expect(run.state == "error")
        #expect(run.error?.class == "permanent")
        #expect(run.error?.providerCode == nil)
        #expect(run.reportingText == "The reply stopped because of an error.")
        #expect(await Self.outcomes(raw["lastRun"]) == [.runOutcome(run)])
        try await expectOutcomeHeight(run, widths: [180, 402], expected: "The reply stopped because of an error.")
    }

    @Test func exportsUnsentMediaLimitRowInBothThemes() async throws {
        let raw = try MediaLimitSamples.object("03-unsent-media-limit")
        let sent = try #require((raw["queuedSends"] as? [[String: Any]])?.first)
        let id = try #require(sent["clientMessageId"] as? String)
        let entries = [ChatListSample.waiting("Please send the summary when it's ready.", id: id, state: "refused", sent),
                       .chat(isWorking: false, ChatListSample.sendsAgain)]
        let rig = SendingRig()
        rig.studio.chat = ChatListComputer(entries)
        rig.studio.comes()
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", outbox: rig.driver)
        defer { screen.window.isHidden = true; screen.window.rootViewController = nil }
        let chat = screen.controller
        try #require(await ChatScreenSupport.eventually { chat.own.buttons(of: id).contains { $0.command == .sendAgain } })
        chat.refreshScreen()
        let entry = try #require(chat.drawnRows.first { if case .heldSend = $0 { true } else { false } })
        guard case let .heldSend(message, presentation) = entry else { Issue.record("expected a refused message row"); return }
        #expect(message.id == id && presentation.canSendAgain && presentation.isStopped)
        let width: CGFloat = 402
        for (style, name): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
            let height = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView()
            row.render(entry: entry, onSelectCall: { _ in })
            row.frame = CGRect(x: 0, y: 0, width: width, height: height)
            let canvas = UIView()
            canvas.backgroundColor = AgentPagePalette.UIColors.paper
            canvas.frame = CGRect(x: 0, y: 0, width: width, height: height + 32)
            canvas.addSubview(row)
            row.frame.origin.y = 16
            let hide = try await host(canvas, width: width, height: height + 32, style: style)
            defer { hide() }
            let views = descendants(canvas)
            let label = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == presentation.text })
            #expect(label.textColor == .systemRed)
            #expect(views.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "held-send-again" }?.title(for: .normal) == "Send again")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            var drawn = false
            let png = UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).pngData { _ in
                drawn = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
            }
            try #require(drawn)
            if let destination = try TestRenders.folder("media-limit-unsent") {
                try png.write(to: destination.appendingPathComponent("unsent-\(name).png"))
            }
        }
    }
}
