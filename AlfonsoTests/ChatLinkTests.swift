import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Links in agent messages: where each leads, which ones open, how they look,
/// and what a tap does. A link opens only where it leads somewhere the phone
/// can show: a web page; an ask (a question an agent put to the phone's user)
/// that still waits for an answer; or a file or artifact that the
/// conversation's checks on its computer confirmed (`ChatDocumentLinkTests`).
/// Every other link reads as plain text, so a tap never ends at nothing.
@MainActor
struct ChatLinkTests {
    // MARK: Where a link leads

    @Test func eachLinkIsSortedByWhereItLeads() throws {
        func target(_ string: String) throws -> ChatLinkTarget {
            ChatLinkTarget(try #require(URL(string: string), "\(string) isn't a URL"))
        }
        let page = try #require(URL(string: "https://example.com/a"))
        #expect(try target("https://example.com/a") == .web(page))
        #expect(try target("ask_1c9bc216") == .ask(requestID: "ask_1c9bc216"))
        #expect(try target("ask_520d77cf068facba") == .ask(requestID: "ask_520d77cf068facba"))
        #expect(try target("art_12ab34cd") == .artifact(id: "art_12ab34cd"))
        #expect(try target("/Users/me/File.swift:12") == .file(path: "/Users/me/File.swift", line: 12))
        #expect(try target("/Users/me/File.swift:12:4") == .file(path: "/Users/me/File.swift", line: 12))
        #expect(try target("/Users/me/File.swift") == .file(path: "/Users/me/File.swift", line: nil))
        #expect(try target("/Users/me/My%20Notes.md") == .file(path: "/Users/me/My Notes.md", line: nil))
        #expect(try target("/Users/me/a:b.txt") == .file(path: "/Users/me/a:b.txt", line: nil))
        #expect(try target("/Users/me/File.swift:0") == .file(path: "/Users/me/File.swift", line: nil))
        for other in [
            "ask_12", "ask_XYZ12345", "art_12", "art_XYZ12345", "wi_43c49510", "File.swift:12", "/",
            "mailto:me@example.com", "file:///etc/hosts", "javascript:alert(1)", "tel:123",
        ] {
            #expect(try target(other) == .other, "\(other) was given somewhere to open")
        }
    }

    // MARK: Building the text

    /// Prose keeps each link's target, so the chat can open it. A table cell
    /// is a label, which can't open one, so it keeps the words and drops the
    /// target, and nothing in it looks tappable.
    @Test func proseKeepsLinkTargetsAndCellsDont() throws {
        let prose = MarkdownAttributedText.make(
            from: "See [the question](ask_1c9bc216) and [the docs](https://example.com).",
            pointSize: 16, lineSpacing: 4)
        #expect(Self.links(in: prose).map(\.words) == ["the question", "the docs"])
        #expect(Self.links(in: prose).map(\.target) == ["ask_1c9bc216", "https://example.com"])

        let cell = MarkdownAttributedText.inline(
            "[the docs](https://example.com)", font: .systemFont(ofSize: 14), lineSpacing: 0)
        #expect(cell.string == "the docs")
        #expect(Self.links(in: cell).isEmpty, "a table cell showed a link it can't open")
    }

    // MARK: How links look

    /// A web link keeps the text's colour and is underlined, an ask waiting on
    /// the reader becomes a chip, and an answered ask or a file reads as plain
    /// text. Fonts never change, so the shown text lays out as the measured
    /// text did.
    @Test func onlyLinksThatOpenAreDrawnAsLinks() {
        let links = ChatLinks()
        links.openAsk = { _ in }
        links.setWaitingAsks(["ask_1c9bc216"])
        let text = MarkdownAttributedText.make(
            from: "[waiting](ask_1c9bc216), [answered](ask_9999aaaa), [page](https://example.com), [file](/tmp/A.swift:3)",
            pointSize: 16, lineSpacing: 4)

        let shown = links.shown(text)
        #expect(shown.text.string == text.string)
        #expect(Self.links(in: shown.text).map(\.words) == ["waiting", "page"])
        #expect(shown.chips.map { (shown.text.string as NSString).substring(with: $0) } == ["waiting"])
        let page = (shown.text.string as NSString).range(of: "page")
        let pageColor = shown.text.attribute(.foregroundColor, at: page.location, effectiveRange: nil) as? UIColor
        let wordsColor = text.attribute(.foregroundColor, at: page.location, effectiveRange: nil) as? UIColor
        #expect(pageColor == wordsColor, "a web link took a colour of its own")
        #expect(shown.text.attribute(.underlineStyle, at: page.location, effectiveRange: nil) as? Int
                == NSUnderlineStyle.single.rawValue, "a web link isn't underlined")
        #expect(Self.fonts(in: shown.text) == Self.fonts(in: text), "showing links changed a font")
    }

    /// No ask link opens until a screen that can show an ask says how.
    @Test func noAskOpensWithoutAWayToShowIt() {
        let links = ChatLinks()
        links.setWaitingAsks(["ask_1c9bc216"])
        #expect(!links.opens(.ask(requestID: "ask_1c9bc216")))
        links.openAsk = { _ in }
        #expect(links.opens(.ask(requestID: "ask_1c9bc216")))
    }

    // MARK: Opening

    @Test func aTapOpensOnlyWhereTheLinkLeads() throws {
        let links = ChatLinks()
        var opened: [String] = []
        links.openAsk = { opened.append("ask:\($0)") }
        links.openWeb = { opened.append("web:\($0.absoluteString)") }
        links.setWaitingAsks(["ask_1c9bc216"])

        links.open(.ask(requestID: "ask_1c9bc216"))
        links.open(.ask(requestID: "ask_9999aaaa"))
        links.open(.web(try #require(URL(string: "https://example.com"))))
        links.open(.other)
        #expect(opened == ["ask:ask_1c9bc216", "web:https://example.com"])
    }

    // MARK: The text view

    /// A chat's links follow the waiting asks: an ask link becomes a chip when
    /// its ask starts waiting, and plain text again once it is answered.
    @Test func aViewRestylesItsLinksWhenTheWaitingAsksChange() {
        let links = ChatLinks()
        links.openAsk = { _ in }
        let view = SelectableMarkdownTextView(links: links)
        view.setMarkdown("Answer [this one](ask_1c9bc216).", pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        #expect(view.chipRanges.isEmpty)
        #expect(Self.links(in: view.attributedText).isEmpty)

        links.setWaitingAsks(["ask_1c9bc216"])
        #expect(view.chipRanges.map { (view.attributedText.string as NSString).substring(with: $0) } == ["this one"])
        #expect(Self.links(in: view.attributedText).map(\.words) == ["this one"])

        links.setWaitingAsks([])
        #expect(view.chipRanges.isEmpty)
        #expect(Self.links(in: view.attributedText).isEmpty, "an answered ask still opened")
    }

    /// A chip is drawn in place: its layer never animates, so it doesn't slide
    /// or fade when its text changes, its row is reused, or the appearance
    /// switches between light and dark.
    @Test func chipsDrawInPlace() async throws {
        let links = ChatLinks()
        links.openAsk = { _ in }
        let view = SelectableMarkdownTextView(links: links)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
        view.setMarkdown("Answer [this one](ask_1c9bc216).", pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        view.layoutIfNeeded()

        links.setWaitingAsks(["ask_1c9bc216"])
        view.layoutIfNeeded()
        #expect(view.chipLayer.path != nil, "no chip was drawn")
        // A layer animates a change only once it has been committed to the
        // screen, so the chip is drawn and committed before anything changes.
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(50))

        window.overrideUserInterfaceStyle = .dark
        view.setNeedsLayout()
        view.layoutIfNeeded()
        #expect(view.chipLayer.animationKeys() == nil,
                "the chip faded to dark: \(view.chipLayer.animationKeys() ?? [])")

        view.setMarkdown(
            "Please would you answer [this one](ask_1c9bc216).", pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        view.layoutIfNeeded()
        #expect(view.chipLayer.animationKeys() == nil,
                "the chip slid to its new place: \(view.chipLayer.animationKeys() ?? [])")
    }

    /// The drawn text measures the same as the text its row was sized from,
    /// chips and link colours included, so rows keep the height they were
    /// given before insertion.
    @Test func linkedTextMeasuresAsItWasSized() {
        let links = ChatLinks()
        links.openAsk = { _ in }
        links.setWaitingAsks(["ask_1c9bc216"])
        let markdown = "A line long enough to wrap, with [a waiting ask](ask_1c9bc216), "
            + "[a page](https://example.com) and more words after them to wrap again."
        let view = SelectableMarkdownTextView(links: links)
        view.setMarkdown(markdown, pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        #expect(!view.chipRanges.isEmpty)
        let width: CGFloat = 220
        let measured = AgentProseCache.size(
            markdown: markdown, width: width, pointSize: 16, lineSpacing: 4, blockSpacing: 8)
        let drawn = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        #expect(ceil(drawn.height) == measured.height)
    }

    // MARK: Wiring

    /// Checks two pieces of wiring by reading their source, because no test
    /// can run them: UIKit calls the text view's tap delegate with a
    /// `UITextItem`, which a test can't create, and the home screen's poll
    /// runs only against a paired computer's live agents.
    ///
    /// The tap delegate (`primaryActionFor`) must refuse a link that
    /// `ChatLinks.opens` rejects for the view's conversation, and open the
    /// rest within that conversation. The home screen's coordinator must set
    /// `openAsk`, which pushes an ask's page when its link is tapped, and must
    /// call `setWaitingAsks` on every poll with the asks still waiting for an
    /// answer, since only those ask links open.
    ///
    /// Before reading the source, each check runs on a sample holding every
    /// piece, which must pass, and on one missing a piece, which must fail, so
    /// a check that matches nothing can't pass.
    @Test func tapsAndTheHomeScreenAreWired() throws {
        func viewWired(_ source: String) -> Bool {
            source.contains("primaryActionFor textItem: UITextItem")
                && source.contains("guard links.opens(target, scope: linkScope) else { return nil }")
                && source.contains("return UIAction { _ in links.open(target, scope: scope, source: source) }")
                && source.contains("linkTextAttributes = [:]")
                && source.contains("delegate = self")
        }
        func homeWired(_ source: String) -> Bool {
            source.contains("chatLinks.openAsk = { push(AskRoute(requestID: $0)) }")
                && source.contains("chatLinks.setWaitingAsks(Set(waiting.asks.map(\\.requestID)))")
        }
        let goodView = """
            primaryActionFor textItem: UITextItem
            guard links.opens(target, scope: linkScope) else { return nil }
            return UIAction { _ in links.open(target, scope: scope, source: source) }
            linkTextAttributes = [:]
            delegate = self
            """
        #expect(viewWired(goodView))
        #expect(!viewWired(goodView.replacingOccurrences(
            of: "guard links.opens(target, scope: linkScope) else { return nil }", with: "")),
                "the check passes a delegate that opens every link")
        let goodHome = """
            chatLinks.openAsk = { push(AskRoute(requestID: $0)) }
            chatLinks.setWaitingAsks(Set(waiting.asks.map(\\.requestID)))
            """
        #expect(homeWired(goodHome))
        #expect(!homeWired("chatLinks.openAsk = { push(AskRoute(requestID: $0)) }"),
                "the check passes a home screen that never says which asks wait")

        #expect(viewWired(try Self.source("Alfonso/Chat/AgentTurnBodyView.swift")))
        #expect(homeWired(try Self.source("Alfonso/Home/HomeShellLiveHost.swift")))
    }

    // MARK: Helpers

    private struct Link: Equatable {
        let words: String
        let target: String
    }

    private static func links(in text: NSAttributedString) -> [Link] {
        var found: [Link] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let url = value as? URL else { return }
            found.append(Link(
                words: (text.string as NSString).substring(with: range), target: url.relativeString))
        }
        return found
    }

    /// The text's font runs, each as "location+length:font". Two texts with
    /// equal lists have the same fonts over the same ranges, and so lay out
    /// the same.
    private static func fonts(in text: NSAttributedString) -> [String] {
        var runs: [String] = []
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            runs.append("\(range.location)+\(range.length):\((value as? UIFont)?.description ?? "none")")
        }
        return runs
    }

    private static func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }
}
