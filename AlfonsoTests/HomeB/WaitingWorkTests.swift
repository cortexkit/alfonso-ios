import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Work that a Fonso has given out and that hasn't started. Played with prefrontal's recordings: a coding worker whose only model needs a yes
/// for a pay-per-use key, and the same worker after its start.
@MainActor
struct WaitingWorkTests {
    /// Fifteen minutes before the next try that the recording names.
    private static let now = Date(timeIntervalSince1970: 1_700_000_099)

    private static func texts(_ page: AgentDetailsPageController) -> [String] {
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        return views(page.view).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UILabel)?.attributedText?.string }
    }

    @Test func aWaitingWorkerStandsInItsOwnGroupUntilItStarts() async throws {
        let client = WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("waiting-launch"), try WorkTreeTestsHelpers.agentReply("waiting-launch-started")])
        let source = try await AgentDetailsTestPage.source(client: client, computer: "Studio")
        #expect(source.details.waiting.map(\.id) == ["wi_bg_c_queued"])
        let sections = AgentHistoryPresentation.workSections(loaded: source.details.work, running: source.details.running, paused: source.details.paused,
                                                             waiting: source.details.waiting, kind: AgentHistoryPreferences.allKinds)
        #expect(sections.waiting.map(\.id) == ["wi_bg_c_queued"])
        #expect(!(sections.running + sections.finished).contains { $0.id == "wi_bg_c_queued" }, "it stands on the page once")
        #expect(source.details.entry(id: "wi_bg_c_queued")?.wait != nil, "its card says why it waits, too")

        await source.details.refresh()
        #expect(source.details.waiting.isEmpty)
        #expect(source.details.running?.contains { $0.id == "wi_bg_c_queued" } == true)
    }

    /// It counts as work: on the tab and beside its kind. The group Running has only what runs.
    @Test func itCountsAsWorkAndNotAsRunning() async throws {
        let source = try await AgentDetailsTestPage.source(client: WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("waiting-launch")]), computer: "Studio")
        let waiting = source.details.waiting, kind = try #require(waiting.first?.kind)
        #expect(AgentHistoryPresentation.current(["mason": 1, "sidekick": 2], waiting: waiting)?[kind] == (["mason": 1, "sidekick": 2][kind] ?? 0) + 1)
        #expect(AgentHistoryPresentation.current([:], waiting: waiting) == [kind: 1])
        #expect(AgentHistoryPresentation.current(nil, waiting: waiting) == nil)
        let (preferences, forget) = AgentDetailsTestPage.preferences()
        defer { forget() }
        let page = AgentDetailsPageController(source: source, preferences: preferences, now: { Self.now })
        let window = try await AgentDetailsTestPage.show(page, height: 1_300, style: .light)
        defer { window.isHidden = true; window.rootViewController = nil }
        let running = AgentHistoryPresentation.runningTotal(counts: source.details.runningCounts, loaded: source.details.work)
        let texts = Self.texts(page), tab = try #require(texts.firstIndex(of: "Work"))
        #expect(texts.dropFirst(tab + 1).first == "\(running + 1)", "\(texts.prefix(24))")
    }

    /// The recorded reply as computers send it after Agent Coordination 0.1.13: it also says what is missing.
    private static func namingWhatIsMissing() throws -> Data {
        let recorded = String(decoding: try WorkTreeTestsHelpers.agentReply("waiting-launch"), as: UTF8.self)
        let reason = #""reason":"paid_choice""#
        try #require(recorded.contains(reason))
        return Data(recorded.replacingOccurrences(of: reason, with: #"\#(reason),"waits_for":"paid_choice""#).utf8)
    }

    /// A computer that doesn't say what is missing sends only the word it has stored, and nobody is asked for a decision because of that.
    @Test func withoutTheMissingThingItSaysOnlyThatItWaits() async throws {
        let client = WorkTreeSampleClient([try WorkTreeTestsHelpers.agentReply("waiting-launch")])
        let entry = try #require(try await AgentDetailsTestPage.source(client: client).details.waiting.first)
        let said = try #require(AgentHistoryPresentation.waitReason(entry, on: "Studio", now: Self.now, languages: ["en"]))
        #expect(said.hasPrefix("Waits for a model. Next try: "), "\(said)")
    }

    @Test func itSaysWhyItWaitsAndWhenItIsTriedAgain() async throws {
        let client = WorkTreeSampleClient([try Self.namingWhatIsMissing()])
        let entry = try #require(try await AgentDetailsTestPage.source(client: client).details.waiting.first)
        let said = try #require(AgentHistoryPresentation.waitReason(entry, on: "Studio", now: Self.now, languages: ["en"]))
        #expect(said.hasPrefix("Waits for your decision about a pay-per-use key. Next try: "), "\(said)")
        let later = try #require(AgentHistoryPresentation.waitReason(entry, on: "Studio", now: Self.now.addingTimeInterval(901), languages: ["en"]))
        #expect(later == "Waits for your decision about a pay-per-use key.", "a time that has passed says nothing")
        let turkish = try #require(AgentHistoryPresentation.waitReason(entry, on: "Studio", now: Self.now, languages: ["tr"]))
        #expect(!turkish.contains("Waits") && !turkish.contains("Next try"), "\(turkish)")
    }

    @Test func pictures() async throws {
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let source = try await AgentDetailsTestPage.source(client: WorkTreeSampleClient([try Self.namingWhatIsMissing()]), computer: "Studio")
            let (preferences, forget) = AgentDetailsTestPage.preferences()
            defer { forget() }
            let page = AgentDetailsPageController(source: source, preferences: preferences, now: { Self.now })
            let window = try await AgentDetailsTestPage.show(page, height: 1_300, style: style)
            defer { window.isHidden = true; window.rootViewController = nil }
            #expect(Self.texts(page).contains { $0.hasPrefix("Waits for your decision") })
            if let folder = try TestRenders.folder("waiting-work") {
                let image = UIGraphicsImageRenderer(bounds: page.view.bounds).image { _ in page.view.drawHierarchy(in: page.view.bounds, afterScreenUpdates: true) }
                try #require(image.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }
}
