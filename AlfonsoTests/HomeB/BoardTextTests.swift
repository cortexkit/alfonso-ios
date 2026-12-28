import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Links in a board item's words and in its note. Text holding a markdown
/// link is drawn by the chat's link text view, and its files and artifacts
/// are checked on the computer running the board's agent, through that
/// agent's page (`AgentPageSource.linkScope`). `LinkComputer` stands in for
/// the computer.
@MainActor
@Suite(.serialized)
struct BoardTextTests: AsyncPredicateTestWaits {

    private func row() throws -> AgentFleetRow {
        let identity = try JSONDecoder().decode(AgentFleetIdentityRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "displayName": "Ada", "tag": "ada", "role": "head", "labels": [],
        ]))
        let core = try JSONDecoder().decode(AgentFleetCoreRow.self, from: FleetTestReplies.data([
            "agentId": "ada", "residence": ["harness": "opencode", "state": "active", "session": "ses_ada"],
        ]))
        return AgentFleetRow(identity: identity, core: core)
    }

    private static func views<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { child -> [T] in
            let below = views(of: type, in: child)
            return (child as? T).map { [$0] + below } ?? below
        }
    }

    @Test func onlyRichTextUsesTheSelectableRenderer() {
        func linked(_ text: String) -> Bool {
            AgentBoardRowPreparer.hasRichRuns(AgentBoardRowPreparer.inlineProse(text, font: .item, ink: .normal))
        }
        #expect(!linked("Ship the release notes"))
        #expect(!linked("Check the [draft] tonight"))
        #expect(linked("Read [the plan](/w/plan.md) first"))
    }

    /// The words keep the style of the text they are in, only the link's
    /// words carry its target, and the markdown's brackets are gone.
    @Test func linkedTextKeepsTheLinkAndTheNotesStyle() throws {
        let text = AgentBoardRowPreparer.inlineProse("Read [the plan](/w/plan.md:4) first", font: .note, ink: .soft)
        #expect(text.string == "Read the plan first")
        let range = (text.string as NSString).range(of: "the plan")
        let link = try #require(text.attribute(.link, at: range.location, effectiveRange: nil) as? URL)
        #expect(ChatLinkTarget(link) == .file(path: "/w/plan.md", line: 4))
        #expect(text.attribute(.link, at: 0, effectiveRange: nil) == nil, "words outside the link carry its target")
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(font.pointSize == 13)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.inkSoft)
    }

    @Test func linkedIssueAndPullRequestCanShareARowWithAMentionChip() throws {
        let project = ProjectInformation(id: "releases", repository: .init(host: "github.com", owner: "example", name: "releases"))
        let snapshot = MentionDisplaySnapshot(items: [.init(target: .agent("Ada", detail: "", creature: nil), agentID: "ada")])
        let text = AgentBoardRowPreparer.inlineProse(
            "Review issue #42 and [PR 17](https://github.com/example/releases/pull/17) with @Ada", font: .item, ink: .normal,
                                                    project: project, mentions: snapshot)
        var urls: [URL] = []
        var chips = 0
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, _, _ in
            if let url = attrs[.link] as? URL { urls.append(url) }
            if attrs[.attachment] is MentionChipAttachment { chips += 1 }
        }
        #expect(urls.compactMap(\.host).filter { $0 == "github.com" }.count == 2)
        #expect(urls.contains { $0.path == "/example/releases/issues/42" })
        #expect(urls.contains { $0.path == "/example/releases/pull/17" })
        #expect(urls.contains { $0 == MentionDisplay.agentURL("ada") })
        #expect(chips == 1)
    }

    /// A page's board links are checked on the computer running its agent,
    /// and on the new one once the agent moves.
    @Test func aPagesLinksAreCheckedOnItsAgentsComputer() throws {
        let studio = LinkComputer()
        let vm = LinkComputer()
        let row = try row()
        let source = AgentPageSource(row: row, client: studio)
        // Identity is compared outside `#expect`: the compiler crashes on an
        // actor's identity compared inside the macro.
        let checksOnStudio = (source.linkScope.client as AnyObject) === studio
        #expect(checksOnStudio)
        let before = source.linkScope
        source.update(row: row, needsYou: nil, creature: nil, client: vm)
        let checksOnVM = (source.linkScope.client as AnyObject) === vm
        let madeAgain = source.linkScope !== before
        #expect(checksOnVM, "the links are still checked on the computer the agent left")
        #expect(madeAgain)
    }

    /// A confirmed link opens through the page, with the scope that confirmed
    /// it, before and after a move.
    @Test func aConfirmedLinkOpensThroughThePage() throws {
        let row = try row()
        let source = AgentPageSource(row: row, client: LinkComputer())
        var opened: [(document: ChatDocument, scope: ChatLinkScope)] = []
        source.openDocument = { document, scope, _ in opened.append((document, scope)) }
        let document = ChatDocument.file(path: "/w/plan.md", line: 4, size: 10)
        let first = source.linkScope
        first.openDocument?(document, nil)
        source.update(row: row, needsYou: nil, creature: nil, client: LinkComputer())
        source.linkScope.openDocument?(document, nil)
        #expect(opened.map(\.document) == [document, document])
        let firstScopeKept = opened.first?.scope === first
        let lastScopeKept = opened.last?.scope === source.linkScope
        #expect(firstScopeKept)
        #expect(lastScopeKept, "the reader was given a scope other than the one that confirmed the link")
    }

    /// On a page, board text holding a link is drawn by the chat's link text
    /// view and checked through the page's scope: a confirmed file becomes a
    /// card chip. Text without a link gets no such view.
    @Test func aBoardLinkIsDrawnAndCheckedLikeAChatLink() async throws {
        let computer = LinkComputer(files: ["/w/plan.md": .exists(size: 10, modifiedAtMs: 0)])
        let lane = BoardUITestComputer.lane("plan", updatedAt: Date(), items: [[
            "id": "item", "state": "active",
            "text": "Read [the plan](/w/plan.md) first, then the rest of the steps it lists",
            "followUp": "Nothing to open here",
        ]])
        let source = try await BoardUITestComputer(lanes: [lane], fallback: computer).source()
        source.laneOverrides["plan"] = true
        let host = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
        let window = try await BoardUITestComputer.show(host, width: 390, height: 600)
        defer { window.isHidden = true }

        let linked = Self.views(of: SelectableMarkdownTextView.self, in: host.view)
        #expect(linked.count == 1, "text without a link was drawn by the link view, or text with one wasn't")
        let view = try #require(linked.first)
        #expect(view.attributedText.string == "Read the plan first, then the rest of the steps it lists")
        let hasThePagesScope = view.linkScope === source.linkScope
        #expect(hasThePagesScope)
        let needed = ceil(view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height)
        #expect(view.bounds.height > 0 && abs(view.bounds.height - needed) < 1,
                "the link text is \(view.bounds.height) tall but needs \(needed)")
        #expect(await eventually { !view.documentChipRanges.isEmpty }, "the confirmed file never became a chip")
        #expect(await computer.statusCalls.flatMap { $0 } == ["/w/plan.md"])

        // The item's own tap leaves the link to the link, and takes the words beside it.
        let chip = try #require(view.documentChipRanges.first)
        func middle(of range: NSRange) throws -> CGPoint {
            let start = try #require(view.position(from: view.beginningOfDocument, offset: range.location))
            let end = try #require(view.position(from: start, offset: range.length))
            let rect = view.firstRect(for: try #require(view.textRange(from: start, to: end)))
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        #expect(view.hasLink(at: try middle(of: chip)))
        #expect(!view.hasLink(at: try middle(of: (view.text as NSString).range(of: "Read"))))
    }

    /// A Fonso's note to itself takes no room on the board until somebody taps its item.
    @Test func anItemsNoteShowsOnlyAfterATap() async throws {
        let lane = BoardUITestComputer.lane("plan", updatedAt: Date(), items: [
            ["id": "noted", "state": "active", "text": "The report is sent", "followUp": "Then tell Cedar about [it](/w/plan.md)."],
            ["id": "plain", "state": "active", "text": "The plan is read"],
        ])
        let source = try await BoardUITestComputer(lanes: [lane], fallback: LinkComputer()).source()
        source.laneOverrides["plan"] = true
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
        let window = try await BoardUITestComputer.show(page, width: 390, height: 600)
        defer { window.isHidden = true }
        let id = AgentBoardRow.ID.item(lane: "plan", item: "noted")
        func words() -> [String] {
            (page.preparedRow(id)?.pieces ?? []).compactMap { piece in
                switch piece.content {
                case .text(let text, _, _, _, _, _): text
                case .prose(let text): text.string
                default: nil
                }
            }
        }
        let closed = try #require(page.preparedRow(id))
        #expect(words() == ["The report is sent"])
        #expect(closed.action == .item(id, true))
        #expect(page.preparedRow(.item(lane: "plan", item: "plain"))?.action == nil, "an item without a note took a tap")

        page.perform(try #require(closed.action))
        try #require(await eventually { words() == ["The report is sent", "Then tell Cedar about it."] })
        let open = try #require(page.preparedRow(id))
        #expect(open.bodyHeight > closed.bodyHeight)
        page.perform(try #require(open.action))
        #expect(await eventually { page.preparedRow(id) == closed })
    }

    /// Active items, finished items, and their notes all go through the same
    /// inline renderer; the live host presents confirmed documents over the board.
    @Test func boardTextIsWiredIntoThePage() throws {
        let root = TestFolders.repository
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let rows = try source("Alfonso/Home/AgentBoardRows.swift")
        #expect(rows.contains("prosePiece(item.text, font: .item, ink: finished ? .faint : .normal"))
        #expect(rows.contains("prosePiece(followUp, font: .note, ink: .soft"))
        #expect(!rows.contains("plain(item.text"))
        #expect(!rows.contains("plain(followUp"))
        #expect(try source("Alfonso/Home/AgentBoardPageController.swift").contains("scope: self.source.linkScope"))
        #expect(try source("Alfonso/Home/AgentBoardCell.swift").contains("linked.linkScope = scope"))
        let host = try source("Alfonso/Home/HomeShellLiveHost.swift")
        #expect(host.contains("source.openDocument = { [weak host] document, scope, link in"))
        #expect(host.contains("ChatDocumentReaderController.open(document, scope: scope, from: link, over: host)"))
    }
}
