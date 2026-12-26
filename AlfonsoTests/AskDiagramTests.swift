import Foundation
import MermaidKit
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// Asks draw Mermaid diagrams the way chat does: only a closed fence tagged
/// `mermaid` becomes a diagram, laid out off the main thread before the
/// passage is measured, and copying it returns its exact source. Rooms keep
/// drawing the same Markdown as code.
@MainActor
@Suite(.serialized)
struct AskDiagramTests {
    static let flow = "flowchart TD\n  A[\"Draft\"] --> B[\"Ship\"]"
    static let sideways = "flowchart LR\n  C[\"Review\"] --> D[\"Merge\"]"
    static let sequence = "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hello again"
    static let unsupported = "unsupportedDiagram\n  A --> B"

    static func fence(_ source: String, tag: String = "mermaid") -> String {
        "```\(tag)\n\(source)\n```"
    }

    static func ask(_ fields: [String: Any]) throws -> AskRequest {
        var object = fields
        object["requestID"] = "ask_diagrams"
        object["question"] = "Which rollout should we use?"
        object["askedAt"] = 100
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func descendants<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        let own = (view as? V).map { [$0] } ?? []
        return own + view.subviews.flatMap { descendants(type, in: $0) }
    }

    /// The production page in a window of its own, returned once UIKit has
    /// finished making it appear. Call the returned closure to take the
    /// window down. Hiding the window or detaching its root while the page is
    /// still appearing makes UIKit log unbalanced appearance calls, so the
    /// root stays attached while the window hides.
    static func show(_ ask: AskRequest) async throws -> (page: AskDetailView, window: UIWindow, close: () -> Void) {
        let page = AskDetailView(model: AskListViewModel(client: LiveUpdateTestClient()), ask: ask,
                                 sceneState: .foregroundInactive)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let close = { window.isHidden = true; prior?.makeKey() }
        do {
            try await AppearanceProbe().show(page, in: window)
        } catch {
            close()
            throw error
        }
        return (page, window, close)
    }

    /// The text of every code block drawn under `view`: a horizontal scroller
    /// holding the code's text view directly.
    static func codeTexts(in view: UIView) -> [String] {
        descendants(UIScrollView.self, in: view).filter { !($0 is UITextView) }.flatMap { scroll in
            scroll.subviews.compactMap { ($0 as? SelectableMarkdownTextView)?.textStorage.string }
        }
    }

    @Test func aTaggedFenceInContextWhyItMattersAndScopeDrawsADiagram() async throws {
        let ask = try Self.ask([
            "context": "Before\n\n" + Self.fence(Self.flow) + "\n\nAfter",
            "whyItMatters": Self.fence(Self.sideways),
            "scope": "Scope\n\n" + Self.fence(Self.sequence),
        ])
        let (page, window, close) = try await Self.show(ask)
        defer { close() }
        try #require(await WatchTestSupport.eventually(seconds: 10) {
            window.layoutIfNeeded()
            return Self.descendants(ChatDiagramView.self, in: page.view).count == 3
        })
        let diagrams = Self.descendants(ChatDiagramView.self, in: page.view)
        #expect(diagrams.map(\.diagram.source) == [Self.flow, Self.sideways, Self.sequence])
        #expect(Self.codeTexts(in: page.view).isEmpty)
        for diagram in diagrams {
            let passage = try #require(diagram.superview as? AskDiagramProseView)
            // These diagrams fit, so their frames have the drawings' natural sizes.
            #expect(diagram.diagram.light.size.width <= passage.diagrams.width)
            #expect(diagram.bounds.size == diagram.diagram.light.size)
            let measured = passage.sizeThatFits(CGSize(width: passage.bounds.width, height: .greatestFiniteMagnitude))
            #expect(measured.height == passage.bounds.height)
            #expect(diagram.frame.maxY <= passage.bounds.height)
        }
    }

    @Test func copyingADiagramReturnsItsExactSource() async throws {
        let source = "flowchart TD\n  A[\"España & 東京\"] --> B[\"İstanbul\"]"
        let (page, window, close) = try await Self.show(Self.ask(["context": Self.fence(source)]))
        defer { close() }
        try #require(await WatchTestSupport.eventually(seconds: 10) {
            window.layoutIfNeeded()
            return !Self.descendants(ChatDiagramView.self, in: page.view).isEmpty
        })
        let diagram = try #require(Self.descendants(ChatDiagramView.self, in: page.view).first)
        #expect(diagram.isAccessibilityElement)
        #expect(diagram.accessibilityCustomActions?.map(\.name) == ["Copy diagram code"])
        #expect(diagram.interactions.contains { $0 is UIContextMenuInteraction })
        let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.ask-diagram.\(UUID().uuidString)")
        let pasteboard = try #require(UIPasteboard(name: name, create: true))
        defer { UIPasteboard.remove(withName: name) }
        diagram.copyDestination = TextCopyDestination(pasteboard: pasteboard)
        #expect(diagram.accessibilityCustomActions?.first?.selector == #selector(ChatDiagramView.copySource))
        #expect(diagram.copySource())
        #expect(pasteboard.string?.utf8.elementsEqual(source.utf8) == true)
    }

    @Test func untaggedOtherLanguageAndUnsupportedFencesStayCode() async throws {
        #expect(await AskProseDiagrams.prepare(Self.fence(Self.flow, tag: ""), width: 320) == nil)
        #expect(await AskProseDiagrams.prepare(Self.fence(Self.flow, tag: "text"), width: 320) == nil)
        #expect(await AskProseDiagrams.prepare(Self.fence(Self.unsupported), width: 320) == nil)
        let mixed = Self.fence(Self.flow, tag: "") + "\n\n" + Self.fence(Self.flow)
        let prepared = try #require(await AskProseDiagrams.prepare(mixed, width: 320))
        #expect(prepared.fences.map { $0?.source } == [nil, Self.flow])

        let ask = try Self.ask([
            "context": mixed,
            "whyItMatters": Self.fence(Self.unsupported),
            "scope": Self.fence(Self.sideways, tag: "text"),
        ])
        let (page, window, close) = try await Self.show(ask)
        defer { close() }
        try #require(await WatchTestSupport.eventually(seconds: 10) {
            window.layoutIfNeeded()
            return !Self.descendants(ChatDiagramView.self, in: page.view).isEmpty
        })
        #expect(Self.descendants(ChatDiagramView.self, in: page.view).map(\.diagram.source) == [Self.flow])
        #expect(Self.codeTexts(in: page.view) == [Self.flow, Self.unsupported, Self.sideways])
    }

    @Test func aClarificationBubbleDrawsItsDiagramAtItsMeasuredHeight() async throws {
        let ask = try Self.ask(["thread": [
            ["who": "user", "text": "Which steps run first?", "atMs": 1_000],
            ["who": "agent", "text": "In this order:\n\n" + Self.fence(Self.flow) + "\n\nThen it ships.", "atMs": 2_000],
        ]])
        let (page, window, close) = try await Self.show(ask)
        defer { close() }
        let thread = try #require(page.clarificationThreadView)
        try #require(await WatchTestSupport.eventually(seconds: 10) { thread.preparedRowCount == 2 })
        page.scroll.setContentOffset(CGPoint(x: 0, y: thread.convert(thread.bounds, to: page.scroll).minY), animated: false)
        try #require(await WatchTestSupport.eventually(seconds: 10) {
            window.layoutIfNeeded()
            return !Self.descendants(ChatDiagramView.self, in: thread).isEmpty
        })
        let diagram = try #require(Self.descendants(ChatDiagramView.self, in: thread).first)
        #expect(diagram.diagram.source == Self.flow)
        let passage = try #require(diagram.superview as? AskDiagramProseView)
        #expect(diagram.bounds.size == diagram.diagram.light.size)
        #expect(diagram.frame.midX == passage.bounds.midX)
        let bubble = try #require(thread.subviews.first { diagram.isDescendant(of: $0) })
        let turn = try #require(thread.frame(of: ask.thread![1], near: 1))
        // The off-main measurement, the frame the thread reserved and the
        // bubble's own fitted height all agree.
        #expect(thread.preparedHeights[1] == turn.height)
        #expect(bubble.frame == turn)
        #expect(bubble.sizeThatFits(CGSize(width: turn.width, height: .greatestFiniteMagnitude)).height == turn.height)
        #expect(Self.codeTexts(in: thread).isEmpty)
    }

    @Test func aRoomPostWithTheSameMarkdownStillDrawsCode() async throws {
        let markdown = "Before\n\n" + Self.fence(Self.flow) + "\n\nAfter"
        let author = RoomAuthor(name: "Cedar", creature: nil, tint: CreatureTint(hue: 0.3, accentSaturation: 0.5), isSelf: false)
        let post = RoomRowInput.Post(author: author, body: markdown, project: nil, mentions: .init(), mine: false,
                                     startsRun: true, time: nil, unfolded: true, quote: nil, verified: [], reactions: [], notes: [])
        let row = RoomRowInput(id: .post(1), content: .post(post))
        let prepared = PreparedRoomRow.prepare([row], width: 390, category: .large, retaining: [:])[0]
        let view = RoomRowView.make(prepared.drawing, traits: UITraitCollection(userInterfaceStyle: .light), perform: { _ in })
        view.layoutIfNeeded()
        #expect(Self.descendants(ChatDiagramView.self, in: view).isEmpty)
        #expect(Self.codeTexts(in: view) == [Self.flow])

        // Even handed diagrams, room prose never draws one.
        let diagrams = try #require(await AskProseDiagrams.prepare(markdown, width: 320))
        let blocks = MarkdownBlock.parse(markdown)
        let pieces = AskProseLayout.pieces(blocks, measuring: blocks, mentions: .init(), width: 320, category: .large,
                                           style: .room, diagrams: diagrams)
        #expect(!pieces.contains { if case .diagram = $0 { true } else { false } })
    }
}
