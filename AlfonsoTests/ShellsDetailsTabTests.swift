import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Shells belongs to the details page, and only to computers that offer it.
@MainActor
struct ShellsDetailsTabTests {
    @Test func shellsFollowsTimelineOnlyWhenOffered() {
        #expect(AgentHistoryTab.allCases == [.work, .asks, .timeline, .shells])
        #expect(AgentHistoryTab.shown(shellsOffered: true) == [.work, .asks, .timeline, .shells])
        #expect(AgentHistoryTab.shown(shellsOffered: false) == [.work, .asks, .timeline])
        #expect(AgentHistoryTab.shells.title == "Shells")
    }

    @Test func aSavedShellsChoiceDrawsWorkWithoutLosingTheChoice() throws {
        let suite = "shells-details-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // The stored value is literal, so this also checks the persisted spelling.
        defaults.set("shells", forKey: "agentDetails.tab")
        let preferences = AgentHistoryPreferences(defaults: defaults)
        #expect(preferences.tab == .shells)
        #expect(AgentHistoryTab.drawn(chosen: preferences.tab,
                                    shown: AgentHistoryTab.shown(shellsOffered: false)) == .work)
        let relaunched = AgentHistoryPreferences(defaults: defaults)
        #expect(relaunched.tab == .shells)
        #expect(AgentHistoryTab.drawn(chosen: relaunched.tab,
                                    shown: AgentHistoryTab.shown(shellsOffered: true)) == .shells)
        preferences.tab = .timeline
        #expect(defaults.string(forKey: "agentDetails.tab") == "timeline")
    }

    @Test func theShellsOfferFollowsTheCatalog() async {
        let offering = ShellsCatalogClient(available: [FedOperation.shellsList.rawValue])
        let model = ShellsTabModel(agentID: "agent-alf", client: offering)
        #expect(model.offer == .unknown)
        await model.checkOffered()
        #expect(model.offer == .offered)
        let withoutAFT = ShellsTabModel(agentID: "agent-alf", client: ShellsCatalogClient(available: []))
        await withoutAFT.checkOffered()
        #expect(withoutAFT.offer == .notOffered)
        #expect(!AgentHistoryTab.shown(shellsOffered: withoutAFT.offer == .offered).contains(.shells))
        model.setClient(ShellsCatalogClient(available: []))
        #expect(model.offer == .unknown)
        await model.checkOffered()
        #expect(model.offer == .notOffered)
    }

    @Test func theListShowsTheStopResultButNeverTheHold() async throws {
        let rows = Data(#"""
            {"rows":[
                {"task_id":"running","revision":1,"holder":{"kind":"agent","agent_id":"fixture"},
                 "command":"swift test","cwd":"/work","kind":"foreground","state":"running",
                 "started_at_ms":1000,"output_bytes":{"stdout":0,"stderr":0}},
                {"task_id":"stopped","revision":2,"holder":{"kind":"agent","agent_id":"fixture"},
                 "command":"swift build","cwd":"/work","kind":"foreground","state":"ended",
                 "started_at_ms":1000,"ended_at_ms":2000,"end_reason":"killed","stopped_by":"person",
                 "output_bytes":{"stdout":0,"stderr":0}}
            ]}
            """#.utf8)
        let details = Data(#"{"runningCounts":{"mason":3},"timeline":{"events":[]}}"#.utf8)
        let source = try await AgentDetailsTestPage.source(client: ShellsStubClient(listReplies: [rows], detailsReply: details))
        await source.shells.checkOffered()
        await source.shells.stop.checkOffered()
        await source.shells.refresh()
        let (preferences, cleanup) = AgentDetailsTestPage.preferences()
        defer { cleanup() }
        preferences.tab = .shells
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = AgentDetailsPageController(source: source, preferences: preferences)
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            try #require(await WatchTestSupport.eventually { page.preparedRow(.shell("running")) != nil })
            let stopped = try #require(page.preparedRow(.shell("stopped")))
            #expect(stopped.pieces.contains { piece in
                if case let .shellMark(mark) = piece.content { return mark.text == "Stopped by you" }
                return false
            })
            #expect(!WindowAccessibilityTree.contains(label: "Hold to stop", in: window))
        }
    }

    /// Pin the visibility wiring because the pager keeps its neighbours mounted.
    @Test func onlyTheVisibleDetailsTabMountsTheLiveList() throws {
        let page = try Self.source("Alfonso/Home/AgentBoardPageController.swift")
        let details = try Self.source("Alfonso/Home/AgentDetailsPageController.swift")
        let rows = try UserFacingCopyTests.sourceWithCatalogCopy(
            at: UserFacingCopyTests.repositoryRoot.appendingPathComponent("Alfonso/Home/AgentDetailsRows.swift"))
        #expect(!page.contains("source.shells"))
        #expect(details.contains("if reads, shells.offer == .unknown"))
        #expect(details.contains("await shells.checkOffered()"))
        #expect(details.contains("let shells = source.shells"))
        #expect(details.contains("source.linkScope.computerName ?? source.computerName"))
        #expect(details.contains("let filter = reads && history.phase == .read && tab == .shells ? shells.filter : nil"))
        #expect(details.contains("shellsOffered: shellOffer == .offered"))
        #expect(details.contains("shellFollow?.cancel()"))
        #expect(details.contains("await shells.follow()"))
        #expect(rows.contains(".transcript(link), hint: \"Opens the worker\""))
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path), encoding: .utf8)
    }
}
