import Foundation
import Testing
@testable import Alfonso

/// The `summarizer` section samples of Magic Context's pinned app-read set.
enum SummarizerSamples {
    static let directory = MagicContextV10Samples.folder
    static let reference = MagicContextReads.SessionReference(runner: "thalamus-harness", harness: "opencode2", session: "s")

    private static func sample(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        let sample = try sample("summarizer-" + name)
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
            method: FedOperation.sessionDataRead.rawValue)
    }

    static func watchNotice() throws -> Data {
        let sample = try sample("watch-summarizer-change")
        return try JSONSerialization.data(withJSONObject: #require(sample["response"]))
    }

    static func wireState(_ fields: [String: Any]) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": ["row": ["summarizer": fields]]]),
            method: FedOperation.sessionDataRead.rawValue)
    }

    static func presentation(_ data: Data) throws -> SummarizerPresentation {
        let value = try #require(try MagicContextReads.summarizer(data))
        return .init(value: value, formatTime: { ms in
            switch ms {
            case 1799999960000, 1799999920000: "13:08"
            case 1799999990000: "13:10"
            case 1800000030000: "13:14"
            case 1800000060000: "14:30"
            default: "\(ms)"
            }
        })
    }
}

@Suite
struct SummarizerProgressTests {
    /// Each published sample's state, and whether it carries a wrap-up.
    private static let published: [String: (state: String, wrapup: Bool)] = [
        "idle": ("idle", false), "idle-counts-unknown": ("idle", false), "running": ("running", false),
        "paused": ("paused", true), "paused-no-timer": ("paused", false),
        "waiting-account": ("waiting", false), "waiting-account-stopped-wrapup": ("waiting", true),
        "waiting-capacity": ("waiting", false), "waiting-person": ("waiting", false),
        "waiting-person-after-retry-floor": ("waiting", false), "waiting-person-stopped-wrapup": ("waiting", true),
        "wrapup-finished": ("idle", true), "wrapup-paused-after-retry-time": ("paused", true),
        "wrapup-paused-after-retry-window": ("paused", true), "wrapup-recovered": ("paused", true),
        "wrapup-running": ("running", true), "wrapup-stopped": ("idle", true),
        "wrapup-stopped-summarizer-off": ("idle", true),
    ]

    @Test func everyPublishedSummarizerSampleIsChecked() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: SummarizerSamples.directory.path)
            .filter { $0.hasPrefix("summarizer-") && $0.hasSuffix(".json") }
            .map { String($0.dropFirst("summarizer-".count).dropLast(".json".count)) }
        #expect(Set(names) == Set(Self.published.keys))
    }

    @Test(arguments: published.keys.sorted())
    func publishedReadsUseTheProductionDecoder(_ sample: String) throws {
        let value = try #require(try MagicContextReads.summarizer(SummarizerSamples.reply(sample)))
        let expected = try #require(Self.published[sample])
        #expect(value.state == expected.state)
        #expect(value.unsummarizedMessages == (sample == "idle-counts-unknown" ? nil : 30))
        #expect(value.unsummarizedTokens == (sample == "idle-counts-unknown" ? nil : 3200))
        #expect((value.wrapup != nil) == expected.wrapup)
    }

    @Test func publishedPausesAndStoppedWrapupWaitsUseTheSameWords() throws {
        let timed = try SummarizerSamples.presentation(SummarizerSamples.reply("paused"))
        #expect(timed.progress(in: .card)?.detail == "Context and Memory Manager tries again at 13:14.")
        #expect(timed.progress(in: .card)?.count == "40 of 70")
        #expect(timed.progress(in: .details)?.detail == "Tries again at 13:14")
        let untimed = try SummarizerSamples.presentation(SummarizerSamples.reply("paused-no-timer"))
        #expect(untimed.progress(in: .details)?.detail == "It carries on with the next message.")
        #expect(untimed.progress(in: .details)?.count == "30 waiting")
        for sample in ["wrapup-paused-after-retry-time", "wrapup-paused-after-retry-window"] {
            let ended = try SummarizerSamples.presentation(SummarizerSamples.reply(sample))
            #expect(ended.progress(in: .card)?.title == "Summarizing is paused.")
            #expect(ended.progress(in: .card)?.count == "40 of 70")
        }
        let recovered = try SummarizerSamples.presentation(SummarizerSamples.reply("wrapup-recovered"))
        #expect(recovered.progress(in: .card)?.count == "0 of 30")
        #expect(recovered.progress(in: .card)?.fraction == 0)
        #expect(recovered.progress(in: .card)?.tone == .waiting)
        #expect(recovered.progress(in: .details)?.count == "0 of 30")

        let person = try SummarizerSamples.presentation(SummarizerSamples.reply("waiting-person-stopped-wrapup"))
        #expect(person.progress(in: .card)?.title == "Waiting for an account to be signed in again.")
        #expect(person.progress(in: .details)?.count == "40 of 70")
        let account = try SummarizerSamples.presentation(SummarizerSamples.reply("waiting-account-stopped-wrapup"))
        #expect(account.progress(in: .details)?.title == "Summarizing history waits until 14:30")
        #expect(account.progress(in: .details)?.count == "40 of 70")
        let floor = try SummarizerSamples.presentation(SummarizerSamples.reply("waiting-person-after-retry-floor"))
        #expect(floor.progress(in: .details)?.title == "Summarizing history · waits for an account sign-in")

        let off = try SummarizerSamples.presentation(SummarizerSamples.reply("wrapup-stopped-summarizer-off"))
        #expect(off.progress(in: .card)?.title == "Summarizing stopped at 13:10")
        #expect(off.progress(in: .card)?.count == "40 of 70")
        #expect(off.progress(in: .card)?.detail == nil)
    }

    /// Magic Context's own recordings of a chat whose summaries no model may write.
    @Test func aMissingModelIsNamedInPlaceOfAPauseOrAWait() throws {
        let folder = MagicContextV10Samples.folder.deletingLastPathComponent().appendingPathComponent("mc-app-read-summarizer-cause-v2-pretag")
        func presentation(_ name: String) throws -> SummarizerPresentation {
            let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name + ".session-data.reply.json"))) as? [String: Any])
            let reply = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: #require(sample["response"])),
                                                            method: FedOperation.sessionDataRead.rawValue)
            return .init(value: try #require(try MagicContextReads.summarizer(reply)), formatTime: { _ in "14:05" })
        }
        let reason = "The pay-per-use key for \"example-provider\" could take this job, but it is used only when a model is named; "
            + "this can be allowed in the AI Model Routing settings."
        for (name, count) in [("paused", "0 of 30"), ("waiting", "36 waiting")] {
            let shown = try #require(try presentation(name).progress(in: .details))
            #expect(shown.title == "Summarizing history is paused." && shown.detail == reason + "\nTries again at 14:05", "\(name)")
            #expect(shown.tone == .needsPerson && shown.isActive && shown.count == count, "\(name)")
        }
        #expect(try presentation("waiting").joinNotice?.title == "Summarizing is paused.")
        #expect(try presentation("cleared").progress(in: .details) == nil)

        // A pause that passes by itself says why, and that nothing failed.
        let spending = try #require(try presentation("spending-placement-changed").progress(in: .details))
        #expect(spending.title == "Summarizing history is paused." && spending.tone == .waiting && spending.count == "36 waiting")
        #expect(spending.detail == "The spending approval no longer covers this summary. The next one asks for the current cost.\nIt goes on after 14:05.")
        // A cause that comes later brings its own sentence.
        let newer = try SummarizerSamples.presentation(SummarizerSamples.wireState(
            ["state": "paused", "cause": ["code": "something_new", "message": "The model list is being read."]]))
        #expect(newer.progress(in: .card)?.detail == "The model list is being read.")

        // Without a sentence the settings are named, and a cause that isn't known changes nothing.
        let silent = try SummarizerSamples.presentation(SummarizerSamples.wireState(["state": "waiting", "on": "capacity", "cause": ["code": "no_model"]]))
        #expect(silent.progress(in: .card)?.detail == "Choose a model for summaries in the settings of AI Model Routing.")
        for cause in [["code": "something_new"], "no_model"] as [Any] {
            let other = try SummarizerSamples.presentation(SummarizerSamples.wireState(["state": "waiting", "on": "capacity", "cause": cause]))
            #expect(other.progress(in: .card)?.title == "Waiting for a model to be free.")
        }
    }

    @Test func runningAndFinishedWrapupUseEachPlacesWords() throws {
        let running = try SummarizerSamples.presentation(SummarizerSamples.reply("wrapup-running"))
        let card = try #require(running.progress(in: .card))
        #expect(card.title == "Summarizing 70 messages")
        #expect(card.count == "40 of 70")
        #expect(card.detail == "Run 3. Context and Memory Manager writes the summaries over several model runs, a few minutes in all.")
        #expect(card.fraction == 40.0 / 70)
        #expect(card.isActive)
        #expect(running.progress(in: .details)?.title == "Summarizing history")
        #expect(running.progress(in: .details)?.count == "40 of 70")
        #expect(running.progress(in: .details)?.detail == "Started 13:08 · run 3")

        let complete = try SummarizerSamples.presentation(SummarizerSamples.reply("wrapup-finished"))
        #expect(complete.progress(in: .card)?.title == "History summarized: 70 messages")
        #expect(complete.progress(in: .card)?.count == "2 runs")
        #expect(complete.progress(in: .card)?.detail == "13:08 to 13:10. The summaries replace those messages at the Fonso's next request.")
        #expect(complete.progress(in: .card)?.isActive == false)
        #expect(complete.progress(in: .details)?.title == "History summarized at 13:10")
        #expect(complete.progress(in: .details)?.count == "70 messages")
        #expect(complete.progress(in: .details)?.detail == "The summaries replace them at the next request.")
    }

    @Test func finishedCountsMessagesSummarizedAndUsesSingularWhenOne() throws {
        let complete = try SummarizerSamples.presentation(SummarizerSamples.wireState([
            "state": "idle", "wrapup": ["ended": "finished", "total_messages": 70,
                                         "done_messages": 1, "runs_done": 1, "ended_ms": 1799999990000],
        ]))
        #expect(complete.progress(in: .card)?.title == "History summarized: 1 message")
        #expect(complete.progress(in: .card)?.count == "1 run")
        #expect(complete.progress(in: .details)?.title == "History summarized at 13:10")
        #expect(complete.progress(in: .details)?.count == "1 message")
    }

    @Test func stoppedHasTheWarnToneAndOnlyTheKnownReason() throws {
        let stopped = try SummarizerSamples.presentation(SummarizerSamples.reply("wrapup-stopped"))
        #expect(stopped.progress(in: .card)?.title == "Summarizing stopped at 13:10")
        #expect(stopped.progress(in: .details)?.title == "Summarizing history stopped at 13:10")
        for place in [SummarizerPresentation.Place.card, .details] {
            let progress = try #require(stopped.progress(in: place))
            #expect(progress.tone == .stopped)
            #expect(progress.count == "40 of 70")
            #expect(progress.detail == "The chat's history changed while it ran.")
            #expect(progress.fraction == 40.0 / 70)
            #expect(!progress.isActive)
        }
        for ended in ["stopped", "new-end"] {
            let unknown = try SummarizerSamples.presentation(SummarizerSamples.wireState([
                "state": "idle", "wrapup": ["ended": ended, "ended_ms": 1799999990000, "reason": "new-reason"],
            ]))
            #expect(unknown.progress(in: .card)?.tone == .stopped)
            #expect(unknown.progress(in: .details)?.detail == nil)
        }
    }

    @Test(arguments: ["waiting-person", "waiting-capacity", "waiting-account", "account-without-time", "unknown"])
    func waitsUseKnownWordsWithoutGuessingTimes(_ name: String) throws {
        let data: Data
        let titles: (String, String)
        switch name {
        case "waiting-person":
            data = try SummarizerSamples.reply(name)
            titles = ("Waiting for an account to be signed in again.", "Summarizing history · waits for an account sign-in")
        case "waiting-capacity":
            data = try SummarizerSamples.reply(name)
            titles = ("Waiting for a model to be free.", "Summarizing history · waits for a model to be free")
        case "waiting-account":
            data = try SummarizerSamples.reply(name)
            titles = ("Waiting for the account until 14:30", "Summarizing history waits until 14:30")
        case "account-without-time":
            data = try SummarizerSamples.wireState(["state": "waiting", "on": "account"])
            titles = ("Waiting for an account's limit to reset.", "Summarizing history · waits for an account's limit")
        default:
            data = try SummarizerSamples.wireState(["state": "waiting", "on": "new-reason", "until_ms": 1800000060000])
            titles = ("Summarizing history · waiting", "Summarizing history · waiting")
        }
        let wait = try SummarizerSamples.presentation(data)
        #expect(wait.progress(in: .card)?.title == titles.0)
        #expect(wait.progress(in: .details)?.title == titles.1)
        let expectedDetail = name == "waiting-account" ? "Summarizing goes on then by itself." : nil
        #expect(wait.progress(in: .card)?.detail == expectedDetail)
        #expect(wait.progress(in: .details)?.fraction == nil)
    }

    @Test func waitCountsStaySeparateFromTheTitle() throws {
        let wrapup = ["total_messages": 70, "done_messages": 40]
        let waiting = try SummarizerSamples.presentation(SummarizerSamples.wireState([
            "state": "waiting", "on": "account", "until_ms": 1800000060000, "wrapup": wrapup,
        ]))
        #expect(waiting.progress(in: .details)?.title == "Summarizing history waits until 14:30")
        #expect(waiting.progress(in: .details)?.count == "40 of 70")
        #expect(waiting.progress(in: .card)?.count == "40 of 70")
        let capacity = try SummarizerSamples.presentation(SummarizerSamples.wireState([
            "state": "waiting", "on": "capacity", "until_ms": 1800000060000, "wrapup": wrapup,
        ]))
        #expect(capacity.progress(in: .details)?.count == "40 of 70")
        #expect(capacity.progress(in: .details)?.title == "Summarizing history · waits for a model to be free")
        #expect(capacity.progress(in: .card)?.count == "40 of 70")
        let own = try SummarizerSamples.presentation(SummarizerSamples.reply("waiting-person"))
        #expect(own.progress(in: .details)?.count == "30 waiting")
        #expect(own.progress(in: .card)?.count == nil)
    }

    @Test func aTimedPauseFollowsAFailedRun() throws {
        var wire: [String: Any] = ["state": "paused", "unsummarized_messages": 30, "reason": "private failure cause",
                                   "until_ms": 1800000030000]
        let own = try SummarizerSamples.presentation(SummarizerSamples.wireState(wire))
        wire["wrapup"] = ["total_messages": 70, "done_messages": 40, "runs_done": 2]
        let wrapup = try SummarizerSamples.presentation(SummarizerSamples.wireState(wire))
        let card = try #require(wrapup.progress(in: .card))
        #expect(card.tone == .paused)
        #expect(card.title == "A summary run failed")
        #expect(card.detail == "Context and Memory Manager tries again at 13:14.")
        #expect(card.count == "40 of 70")
        #expect(card.fraction == 40.0 / 70)
        for presentation in [own, wrapup] {
            #expect(presentation.progress(in: .details)?.title == "Summarizing history paused after a failed run")
            #expect(presentation.progress(in: .details)?.detail == "Tries again at 13:14")
        }
        #expect(own.progress(in: .details)?.count == "30 waiting")
        #expect(wrapup.progress(in: .details)?.count == "40 of 70")
        #expect(wrapup.progress(in: .details)?.fraction == 40.0 / 70)
    }

    /// Without a retry time nothing failed: Magic Context goes on with the
    /// chat's next message, so the words and the look are the quiet ones.
    @Test func anUntimedPauseIsNotAFailure() throws {
        var wire: [String: Any] = ["state": "paused", "unsummarized_messages": 30]
        let own = try SummarizerSamples.presentation(SummarizerSamples.wireState(wire))
        wire["wrapup"] = ["total_messages": 70, "done_messages": 40, "runs_done": 2]
        let wrapup = try SummarizerSamples.presentation(SummarizerSamples.wireState(wire))
        for presentation in [own, wrapup] {
            for place in [SummarizerPresentation.Place.card, .details] {
                #expect(presentation.progress(in: place)?.tone == .waiting)
                #expect(presentation.progress(in: place)?.isActive == true)
            }
            #expect(presentation.progress(in: .card)?.title == "Summarizing is paused.")
            #expect(presentation.progress(in: .card)?.detail == "It carries on with the next message.")
            #expect(presentation.progress(in: .details)?.title == "Summarizing history is paused.")
            #expect(presentation.progress(in: .details)?.detail == "It carries on with the next message.")
        }
        #expect(own.progress(in: .card)?.count == nil)
        #expect(own.progress(in: .details)?.count == "30 waiting")
        #expect(wrapup.progress(in: .card)?.count == "40 of 70")
        #expect(wrapup.progress(in: .details)?.count == "40 of 70")
    }

    @Test func noWrapupOrCountsDoesNotInventProgress() throws {
        let own = try SummarizerSamples.presentation(SummarizerSamples.reply("running"))
        #expect(own.progress(in: .card)?.title == "Summarizing history")
        #expect(own.progress(in: .card)?.detail == "Context and Memory Manager writes the summaries over several model runs, a few minutes in all.")
        #expect(own.progress(in: .details)?.title == "Summarizing history")
        #expect(own.progress(in: .details)?.count == "30 waiting")
        let noCounts = try SummarizerSamples.presentation(SummarizerSamples.wireState(["state": "running"]))
        #expect(noCounts.progress(in: .details)?.title == "Summarizing history")
        #expect(noCounts.progress(in: .card)?.fraction == nil)
        let unknown = try SummarizerSamples.presentation(SummarizerSamples.wireState(["state": "future", "on": "new-reason"]))
        let idle = try SummarizerSamples.presentation(SummarizerSamples.reply("idle-counts-unknown"))
        for place in [SummarizerPresentation.Place.card, .details] {
            #expect(unknown.progress(in: place) == nil)
            #expect(idle.progress(in: place) == nil)
        }
    }

    @Test(arguments: [true, false])
    func retryTimeIncludesTheDayOnlyWhenNotToday(_ today: Bool) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
        let retry = try #require(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: today ? 4 : 3, hour: 13, minute: 14)))
        let data = try SummarizerSamples.wireState(["state": "paused", "until_ms": Int64(retry.timeIntervalSince1970 * 1_000)])
        let value = try #require(try MagicContextReads.summarizer(data))
        let presentation = SummarizerPresentation(value: value, now: now, calendar: calendar)
        let stamp = today ? "13:14" : "3 Dec 13:14"
        #expect(presentation.progress(in: .details)?.detail == "Tries again at \(stamp)")
        #expect(presentation.progress(in: .card)?.detail == "Context and Memory Manager tries again at \(stamp).")
    }

    @Test func aReportedZeroTotalStillHasCountWords() throws {
        let running = try SummarizerSamples.presentation(SummarizerSamples.wireState([
            "state": "running", "wrapup": ["total_messages": 0, "done_messages": 0, "runs_done": 0],
        ]))
        #expect(running.progress(in: .details)?.count == "0 of 0")
        #expect(running.progress(in: .details)?.fraction == nil)
        #expect(running.progress(in: .card)?.count == "0 of 0")
    }

    @Test(arguments: ["running", "waiting", "paused", "idle", "future"], ["none", "in-progress", "finished", "stopped"])
    func joinNoticeUsesBackgroundActivityWordsOnly(_ state: String, _ wrapup: String) throws {
        var wire: [String: Any] = ["state": state]
        if wrapup != "none" {
            var run: [String: Any] = ["total_messages": 70, "done_messages": 40]
            if wrapup != "in-progress" { run["ended"] = wrapup }
            wire["wrapup"] = run
        }
        let presentation = try SummarizerSamples.presentation(SummarizerSamples.wireState(wire))
        if ["running", "waiting", "paused"].contains(state), wrapup != "in-progress" {
            let notice = try #require(presentation.joinNotice)
            #expect(notice.title == "Context and Memory Manager is already summarizing this chat")
            #expect(notice.detail == "A run you start now joins the one in progress.")
            #expect(notice.count == nil)
            #expect(notice.fraction == nil)
        } else {
            #expect(presentation.joinNotice == nil)
        }
    }
}
