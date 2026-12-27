import Foundation
import Testing
@testable import Alfonso

/// The Threads and Artifacts tabs on an agent's page: which tabs show, which
/// rows open, how a tapped row opens, and how the page is wired to the
/// Artifacts model. `LinkComputer` stands in for the agent's computer.
@MainActor
@Suite(.serialized)
struct AgentPageTabsTests {
    private static func row(_ opening: AgentArtifactOpening?) -> AgentArtifact {
        AgentArtifact(id: "row", title: "plan.md", kind: .markdown, detail: "1 open note",
                      activity: Date(timeIntervalSince1970: 0), hasNewReply: false, reviewID: nil, opening: opening)
    }

    // MARK: Which tabs show

    /// A computer that doesn't serve the Artifacts lists gets no tab bar, so
    /// the page reads as it did before the tabs. Until a read says so, both
    /// tabs show, so the bar doesn't appear only after a read.
    @Test func artifactsShowsUnlessTheComputerDoesntServeIt() {
        #expect(AgentPageTab.shown(artifactsPhase: .unsupported) == [.board])
        #expect(AgentPageTab.shown(artifactsPhase: .unread) == [.board, .artifacts])
        #expect(AgentPageTab.shown(artifactsPhase: .read) == [.board, .artifacts])
    }

    /// The reader's choice is drawn where it shows, and Threads where it
    /// doesn't, without the choice being lost for the next agent.
    @Test func aChoiceNotShownDrawsThreads() {
        #expect(AgentPageTab.drawn(chosen: .artifacts, shown: [.board, .artifacts]) == .artifacts)
        #expect(AgentPageTab.drawn(chosen: .artifacts, shown: [.board]) == .board)
        #expect(AgentPageTab.drawn(chosen: .board, shown: [.board, .artifacts]) == .board)
    }

    // MARK: Which rows open

    /// Rows naming a file or an artifact can be tapped. A code-change review
    /// can't, since the phone has no reader for a diff, and neither can a row
    /// that names nothing to open.
    @Test func filesAndArtifactsOpenAndCodeChangesDont() {
        #expect(AgentPageTab.opens(Self.row(.file(path: "/w/plan.md"))))
        #expect(AgentPageTab.opens(Self.row(.artifact(id: "art_0000000000000001", askID: nil))))
        #expect(!AgentPageTab.opens(Self.row(.diffReview(reviewID: "rv_1"))))
        #expect(!AgentPageTab.opens(Self.row(nil)))
        #expect(AgentPageTab.target(of: Self.row(.file(path: "/w/plan.md"))) == .file(path: "/w/plan.md", line: nil))
        #expect(AgentPageTab.target(of: Self.row(.artifact(id: "art_0000000000000001", askID: nil)))
            == .artifact(id: "art_0000000000000001"))
        // A review of a question's attachment opens as that question's
        // attachment, so its notes show with it.
        #expect(AgentPageTab.target(of: Self.row(.artifact(id: "art_0000000000000001", askID: "ask_1")))
            == .attachment(id: "art_0000000000000001", ask: "ask_1"))
        #expect(AgentPageTab.target(of: Self.row(.diffReview(reviewID: "rv_1"))) == nil)
    }

    /// VoiceOver reads the tab's name, its count, and what its dot means.
    @Test func aTabReadsItsCountAndDot() {
        #expect(AgentPageButtonStyle.label("Artifacts", count: "14", mark: "new replies")
            == "Artifacts, 14, new replies")
        #expect(AgentPageButtonStyle.label("Board", count: nil, mark: nil) == "Board")
    }

    // MARK: Opening a tapped row

    /// A row is opened only once the computer confirms the file is there, as
    /// a link is, even when no link check ran before the tap.
    @Test func aTappedFileOpensOnceTheComputerConfirmsIt() async {
        let computer = LinkComputer(files: ["/w/plan.md": .exists(size: 3, modifiedAtMs: 0)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }
        #expect(await scope.confirmAndOpen(.file(path: "/w/plan.md", line: nil), from: nil))
        #expect(opened == [.file(path: "/w/plan.md", line: nil, size: 3)])
        #expect(await computer.statusCalls == [["/w/plan.md"]])
    }

    /// A tap asks again even after an earlier "no", since the reader wants it
    /// now, and says when the computer still doesn't confirm it.
    @Test func aTapAsksAgainAfterAnEarlierNo() async {
        let computer = LinkComputer(files: ["/w/plan.md": .missing])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }
        #expect(!(await scope.confirmAndOpen(.file(path: "/w/plan.md", line: nil), from: nil)))
        await computer.set("/w/plan.md", .exists(size: 5, modifiedAtMs: 0))
        #expect(await scope.confirmAndOpen(.file(path: "/w/plan.md", line: nil), from: nil))
        #expect(opened == [.file(path: "/w/plan.md", line: nil, size: 5)])
        #expect(await computer.statusCalls.count == 2)
    }

    /// An artifact that only names a web page opens that page; one the
    /// computer doesn't know opens nothing.
    @Test func aTappedArtifactOpensByWhatItIs() async throws {
        let page = try #require(URL(string: "https://example.com/report"))
        let computer = LinkComputer(artifacts: [
            "art_00000000000000a1": ArtifactSummary(id: "art_00000000000000a1", title: "Report", kind: "link",
                                                    mime: "text/html", byteCount: nil, url: page),
        ])
        let links = ChatLinks()
        var web: [URL] = []
        links.openWeb = { web.append($0) }
        let scope = ChatLinkScope(client: computer, links: links)
        #expect(await scope.confirmAndOpen(.artifact(id: "art_00000000000000a1"), from: nil))
        #expect(web == [page])
        #expect(!(await scope.confirmAndOpen(.artifact(id: "art_00000000000000ff"), from: nil)))
    }

    // MARK: The page's wiring

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path), encoding: .utf8)
    }

    /// The page shows the tab bar only when there are two tabs, drops the
    /// Board heading while the bar names it, keeps one choice for every
    /// agent, and opens rows through the confirming path.
    @Test func thePageDrawsTheTabsAndOpensRowsThroughTheComputer() throws {
        let page = try Self.source("Alfonso/Home/AgentBoardPageController.swift")
        let rows = try UserFacingCopyTests.sourceWithCatalogCopy(
            at: UserFacingCopyTests.repositoryRoot.appendingPathComponent("Alfonso/Home/AgentBoardRows.swift"))
        #expect(page.contains("defaults.string(forKey: AgentPageTab.storageKey)"))
        #expect(page.contains("defaults.set(tab.rawValue, forKey: AgentPageTab.storageKey)"))
        #expect(rows.contains("let tabs = AgentPageTab.shown(artifactsPhase: input.artifactPhase)"))
        #expect(rows.contains("if tabs.count > 1 { rows.append(tabBar("))
        #expect(rows.contains("if tabs.count == 1 {\n                rows.append(heading(\"board\", \"BOARD\""))
        #expect(rows.contains("let marked = tab == .artifacts && !input.newReplies.isEmpty"))
        #expect(page.contains("let opened = await scope.confirmAndOpen(target, from: nil, asPage: artifact.opensAsPage)"))
    }

    /// The Artifacts model reads while the page shows, whichever tab is
    /// chosen, so the count and dot are current, and it leaves out the review
    /// requests the page shows with its asks.
    @Test func thePageFeedsTheArtifactsModel() throws {
        let page = try Self.source("Alfonso/Home/AgentPageSource.swift")
        #expect(page.contains("wantsPolling = active\n        artifacts.setInView(active)"))
        #expect(page.contains("artifacts.setPendingAskIDs(Set((needsYou ?? []).compactMap { item -> String? in"))
        #expect(page.contains("if case let .ask(requestID) = item.source { return requestID }"))
    }
}
