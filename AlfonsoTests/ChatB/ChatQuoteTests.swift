import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ChatQuoteTextTests {
    @Test func trimsAndPrefixesEveryLineIncludingBlankLines() {
        #expect(ChatQuotes.message(parts: [.quote(" \nFirst line\n\nLast line \n"), .text("  My reply \n")])
                == "> First line\n>\n> Last line\n\n  My reply")
        #expect(ChatQuotes.message(parts: [.quote("one"), .quote("two\nthree"), .text("reply")])
                == "> one\n\n> two\n> three\n\nreply")
        #expect(ChatQuotes.message(parts: [.quote(" passage "), .text(" \n")]) == "> passage")
        #expect(ChatQuotes.message(parts: [.text(" reply ")]) == "reply")
        #expect(ChatQuotes.message(parts: [.quote("one\r\n \t\r\ntwo")]) == "> one\n>\n> two")
        #expect(ChatQuotes.message(parts: [.text("Before"), .quote("one"), .text("First\n\ncomment"), .quote("two"), .text(""), .quote("three"), .text("Last")])
                == "Before\n\n> one\n\nFirst\n\ncomment\n\n> two\n\n> three\n\nLast")
    }

    @Test func cutsEachQuoteAtTwoThousandCharactersWithoutSplittingAGrapheme() {
        let grapheme = "👨‍👩‍👧‍👦"
        let quote = String(repeating: grapheme, count: 2_001)
        let expected = "> " + String(repeating: grapheme, count: 2_000) + "…"
        #expect(ChatQuotes.message(parts: [.quote(quote), .quote(quote)]) == expected + "\n\n" + expected)
        #expect(ChatQuotes.normalized(String(repeating: "a", count: 2_000)).count == 2_000)
    }
}

@MainActor
@Suite(.serialized)
struct ChatQuoteTests {
actor Sender: AlfonChatSender {
        private(set) var messages: [String] = []
        private(set) var ids: [String] = []
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            messages.append(message)
            ids.append(clientMessageID)
            return .delivered
        }
    }

@MainActor
    struct Screen {
        let session: String
        let controller: AlfonChatViewController
        let sender: Sender
        let outbox: MessageOutbox
        let window: UIWindow
        let directory: URL
        var bar: ScreenComposerContainer { ChatQuoteTestsHelpers.views(ScreenComposerContainer.self, in: controller.view)[0] }
        var field: ComposerTextField { ChatQuoteTestsHelpers.views(ComposerTextField.self, in: bar)[0] }
        var cards: [ComposerQuoteCard] { ChatQuoteTestsHelpers.views(ComposerQuoteCard.self, in: bar) }
        func finish() {
            outbox.stop()
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
            ChatCompositionCache.shared.removeComposition(for: session)
            try? FileManager.default.removeItem(at: directory)
        }
    }

func screen(session: String = UUID().uuidString, readOnly: Bool = false) throws -> Screen {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("quotes-\(UUID().uuidString)")
        let sender = Sender()
        let outbox = MessageOutbox(retryInterval: .seconds(3_600))
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: session, sender: sender,
            client: InstantSendTestsHelpers.Client(rows: 0), harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: directory.appendingPathComponent("sent")),
            outbox: outbox,
            copies: ChatListCopies(directory: directory.appendingPathComponent("conversation")),
            isForeground: { true }, readOnly: readOnly)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewDidAppear(false)
        window.layoutIfNeeded()
        return Screen(session: session, controller: controller, sender: sender, outbox: outbox, window: window, directory: directory)
    }

func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await predicate()
    }

func actions(in menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { element in
            if let action = element as? UIAction { return [action] }
            return (element as? UIMenu).map { actions(in: $0) } ?? []
        }
    }

func tap(_ action: UIAction) {
        let button = UIButton()
        button.addAction(action, for: .touchUpInside)
        button.sendActions(for: .touchUpInside)
    }

@Test func quoteMenuExpandsSelectedMentionChip() throws {
        let text = SelectableMarkdownTextView()
        MentionDisplay.$snapshot.withValue(MentionDisplayTestsHelpers.snapshot) {
            text.setMarkdown("👩🏽‍💻 Ask **@ALE**, then [read the notes](https://example.com).", pointSize: 16, lineSpacing: 0, blockSpacing: 6)
        }
        var quoted = ""
        text.onQuote = { quoted = $0 }
        let range = (text.attributedText.string as NSString).range(of: "Ask \u{FFFC}, then read the notes")
        try #require(range.location != NSNotFound)
        let menu = try #require(text.delegate?.textView?(
            text, editMenuForTextInRanges: [NSValue(range: range)], suggestedActions: []))
        tap(try #require(actions(in: menu).first { $0.title == "Quote" }))
        #expect(quoted == "Ask @ALE, then read the notes")
    }

/// "Report…" stands last, below what iOS and the app offer, and takes the marked words. A chat that can't quote still offers it.
@Test func aFonsosMarkedWordsCanBeReported() throws {
        let text = SelectableMarkdownTextView()
        text.setMarkdown("The upper path. It stays dry.", pointSize: 16, lineSpacing: 0, blockSpacing: 6)
        let range = [NSValue(range: (text.attributedText.string as NSString).range(of: "It stays dry."))]
        let copy = UIAction(title: "Copy") { _ in }
        var reported = ""
        for quote in [{ _ in }, nil] as [((String) -> Void)?] {
            let menu = ChatQuoteMenu.menu(textView: text, ranges: range, suggestedActions: [copy], quote: quote, report: { reported = $0 })
            #expect(actions(in: menu).map(\.title) == ["Copy"] + (quote == nil ? [] : ["Quote"]) + ["Report…"])
            tap(try #require(actions(in: menu).last))
            #expect(reported == "It stays dry.")
            reported = ""
        }
        #expect(actions(in: ChatQuoteMenu.menu(textView: text, ranges: range, suggestedActions: [copy], quote: nil)).map(\.title) == ["Copy"])
    }

@Test func quoteMenuExpandsSelectedRichInlineChips() async throws {
        let prepared = try await RichProseResilienceTestsHelpers.prepare(
            "Before <Badge>healthy</Badge> and <Badge>release notes</Badge> after.")
        let body = RichReplyBodyView(prepared: prepared, width: 361)
        var quoted = ""
        body.onQuote = { quoted = $0 }
        let text = try #require(ChatQuoteTestsHelpers.views(SelectableMarkdownTextView.self, in: body).first)
        #expect(text.attributedText.string == "Before \u{FFFC} and \u{FFFC} after.")
        let range = NSRange(location: 7, length: text.attributedText.length - 7 - 7)
        let menu = try #require(text.delegate?.textView?(
            text, editMenuForTextInRanges: [NSValue(range: range)], suggestedActions: []))
        tap(try #require(actions(in: menu).first { $0.title == "Quote" }))
        #expect(quoted == "[healthy] and [release notes]")
    }

@Test func quoteMenuUsesDisplayedBulletCharactersAndExactMidwordSelection() throws {
        let source = "- **Wording:** the voice said it would \"pass that along to the main system\". It should speak as me, in the first person. That needs one line added to the prompt, and since it changes what the voice says, I'm leaving it for your call."
        let text = SelectableMarkdownTextView()
        text.setMarkdown(source, pointSize: 16, lineSpacing: 0, blockSpacing: 6)
        var quoted = ""
        text.onQuote = { quoted = $0 }
        let full = text.attributedText.string as NSString
        let start = full.range(of: "Wording:").location
        let end = NSMaxRange(full.range(of: "That needs o"))
        let menu = try #require(text.delegate?.textView?(
            text, editMenuForTextInRanges: [NSValue(range: NSRange(location: start, length: end - start))], suggestedActions: []))
        tap(try #require(actions(in: menu).first { $0.title == "Quote" }))
        #expect(quoted == "Wording: the voice said it would \"pass that along to the main system\". It should speak as me, in the first person. That needs o")
        let whole = try self.menu(for: text, length: full.length, suggestions: [])
        tap(try #require(actions(in: whole).first { $0.title == "Quote" }))
        #expect(quoted == full as String)
        #expect(quoted.hasSuffix("I'm leaving it for your call."))
    }

func menu(for text: UITextView, length: Int, suggestions: [UIMenuElement]) throws -> UIMenu {
        try #require(text.delegate?.textView?(
            text, editMenuForTextInRanges: [NSValue(range: NSRange(location: 0, length: length))],
            suggestedActions: suggestions))
    }

@Test func quoteMenuKeepsSuggestionsAndNeedsBothSelectionAndMessageBar() throws {
        let screen = try screen()
        defer { screen.finish() }
        let scope = screen.controller.linkScope
        let copy = UIAction(title: "Copy") { _ in }
        let lookup = UIAction(title: "Look Up") { _ in }
        let suggestions = [UIMenu(options: .displayInline, children: [copy, lookup])]
        let message = AgentTranscriptMessage(ordinal: 1, role: "assistant", text: "Selected passage", blockSummaries: [], reasoning: ["Visible reasoning"])
        let row = TranscriptRowView()
        row.render(entry: .turn(message), linkScope: scope, onSelectCall: { _ in })
        let texts = ChatQuoteTestsHelpers.views(SelectableMarkdownTextView.self, in: row)
        #expect(texts.count == 2)
        for text in texts {
            let offered = try menu(for: text, length: 8, suggestions: suggestions)
            #expect(actions(in: offered).map(\.title) == ["Copy", "Quote", "Look Up", "Report…"])
            #expect(actions(in: offered)[0] === copy)
            #expect(actions(in: offered)[2] === lookup)
            #expect(!actions(in: try menu(for: text, length: 0, suggestions: suggestions)).contains { $0.title == "Quote" })
        }
        let quote = try #require(actions(in: menu(for: texts[0], length: 8, suggestions: suggestions)).first { $0.title == "Quote" })
        tap(quote)
        #expect(screen.field.quoteParts == [.quote("Visible ")])
        #expect(screen.field.isFirstResponder)
        let systemCopy = UICommand(title: "Copier", action: #selector(UIResponderStandardEditActions.copy(_:)))
        let systemMenu = try menu(for: texts[0], length: 8, suggestions: [systemCopy, lookup])
        #expect(systemMenu.children[0] === systemCopy)
        #expect((systemMenu.children[1] as? UIAction)?.title == "Quote")
        #expect(systemMenu.children[2] === lookup)

        let readOnly = try self.screen(readOnly: true)
        defer { readOnly.finish() }
        row.render(entry: .turn(message), linkScope: readOnly.controller.linkScope, onSelectCall: { _ in })
        for text in ChatQuoteTestsHelpers.views(SelectableMarkdownTextView.self, in: row) {
            #expect(!actions(in: try menu(for: text, length: 8, suggestions: suggestions)).contains { $0.title == "Quote" })
        }
        let outside = SelectableMarkdownTextView()
        outside.setLinkedText(NSAttributedString(string: "Not a transcript"))
        #expect(!actions(in: try menu(for: outside, length: 8, suggestions: suggestions)).contains { $0.title == "Quote" })
    }

@Test func userAndRichProseOfferQuoteThroughTheirDelegates() throws {
        var selections: [String] = []
        let bubble = UserMessageBubbleView()
        bubble.onQuote = { selections.append($0) }
        bubble.render(text: "User passage")
        let userText = try #require(ChatQuoteTestsHelpers.views(UITextView.self, in: bubble).first)
        let copy = UIAction(title: "Copy") { _ in }
        let userMenu = try menu(for: userText, length: 4, suggestions: [copy])
        #expect(actions(in: userMenu).map(\.title) == ["Copy", "Quote"])
        tap(try #require(actions(in: userMenu).last))
        #expect(selections == ["User"])

        let string = MarkdownAttributedText.make(from: "> Rich passage", pointSize: 16, lineSpacing: 0)
        let text = RichProseSection.RichProseText(blocks: [], attachments: [], tones: [], string: string, height: 25)
        let prepared = RichReplyPrepared(entryID: "rich", sourceText: "> Rich passage", width: 390, cacheKey: "quote-test",
                                         segments: [.prose(.init(parts: [.text(text)], height: 25))], height: 25)
        let body = RichReplyBodyView(prepared: prepared, width: 358)
        body.onQuote = { selections.append($0) }
        let richText = try #require(ChatQuoteTestsHelpers.views(SelectableMarkdownTextView.self, in: body).first)
        #expect(richText.isSelectable)
        tap(try #require(actions(in: menu(for: richText, length: 4, suggestions: [copy])).last))
        #expect(selections == ["User", "Rich"])
        body.onQuote = nil
        #expect(actions(in: try menu(for: richText, length: 4, suggestions: [copy])).map(\.title) == ["Copy"])
    }

@Test func appendsAfterTextAndIgnoresExactDuplicates() throws {
        let screen = try screen()
        defer { screen.finish() }
        screen.field.text = "Before"
        screen.controller.textViewDidChange(screen.field)
        screen.controller.appendQuote("First passage")
        #expect(screen.field.selectedRange == NSRange(location: screen.field.textStorage.length, length: 0))
        #expect(screen.field.text.hasSuffix("\n"))
        screen.field.insertText("First comment")
        screen.controller.appendQuote("Second passage")
        screen.field.insertText("Second comment")
        let before = screen.field.attributedText.copy() as! NSAttributedString
        screen.controller.appendQuote("First passage")
        #expect(screen.field.attributedText.isEqual(to: before))
        #expect(screen.field.quoteParts == [.text("Before"), .quote("First passage"), .text("First comment"), .quote("Second passage"), .text("Second comment")])
        #expect(screen.field.isFirstResponder)
    }

@Test func atomicBlocksRefuseTypingAndBoundaryBackspaceAndRemoveOnlyTheirOwnQuote() async throws {
        let screen = try screen()
        defer { screen.finish() }
        screen.controller.appendQuote("First passage")
        screen.field.insertText("First comment")
        screen.controller.appendQuote("Second passage")
        screen.field.insertText("Second comment")
        let before = screen.field.quoteParts
        screen.field.selectedRange = NSRange(location: 0, length: 1)
        screen.field.insertText("cannot replace a block")
        #expect(screen.field.quoteParts == before)
        #expect(!screen.controller.textView(screen.field, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "inside"))
        screen.field.selectedRange = NSRange(location: 2, length: 0)
        screen.field.deleteBackward()
        #expect(screen.field.quoteParts == before, "backspace must not merge the comment into the block")
        #expect(await eventually { screen.window.layoutIfNeeded(); return screen.cards.count == 2 })
        let card = try #require(screen.cards.first { $0.label.text == "First passage" })
        #expect(card.bounds.height == ComposerMetrics.quoteCardHeight)
        #expect(card.label.accessibilityLabel == "Quote: First passage")
        #expect(card.removeButton.accessibilityLabel == "Remove quote: First passage")
        let accessible = try #require(screen.field.accessibilityElements)
        #expect(accessible.compactMap { ($0 as? NSObject)?.accessibilityLabel }
                == ["Quote: First passage", "Remove quote: First passage", "First comment", "Quote: Second passage", "Remove quote: Second passage", "Second comment"])
        #expect((accessible[2] as? UIAccessibilityElement)?.accessibilityActivate() == true)
        let point = card.removeButton.convert(CGPoint(x: 18, y: 18), to: screen.bar)
        #expect(screen.bar.hitTest(point, with: nil) === card.removeButton)
        card.removeButton.sendActions(for: .touchUpInside)
        #expect(screen.field.quoteParts == [.text("First comment"), .quote("Second passage"), .text("Second comment")])
        #expect(ChatCompositionCache.shared.composition(for: screen.session).quoteDocument == screen.field.quoteParts)
    }

@Test func quoteDraftSurvivesReopeningTheConversation() throws {
        let first = try screen()
        first.controller.appendQuote("Kept passage")
        first.field.insertText("Kept reply\n\nSecond paragraph")
        first.controller.appendQuote("Another passage")
        first.field.insertText("Another reply")
        let next = try screen(session: first.session)
        defer { first.finish(); next.finish() }
        #expect(next.field.quoteParts == [.quote("Kept passage"), .text("Kept reply\n\nSecond paragraph"), .quote("Another passage"), .text("Another reply")])
    }

@Test func sendHandsOneCombinedTextToTheOutboxAndClearsQuotes() async throws {
        for draft in ["  My reply  ", ""] {
            let screen = try screen()
            defer { screen.finish() }
            #expect(await eventually { screen.controller.isReadyForSubmitTesting })
            screen.controller.appendQuote("First\n\nlast")
            if !draft.isEmpty { screen.field.insertText(draft) }
            screen.controller.appendQuote("Second")
            let submitted = try #require(screen.controller.submitForTesting())
            #expect(screen.field.quoteParts.isEmpty)
            #expect(ChatCompositionCache.shared.composition(for: screen.session).quoteDocument == nil)
            await submitted.value
            #expect(await eventually { await screen.sender.messages.count == 1 })
            let expected = "> First\n>\n> last" + (draft.isEmpty ? "" : "\n\n  My reply  ") + "\n\n> Second"
            #expect(await screen.sender.messages == [expected])
            let records = await screen.controller.sentStoreForTesting.messages(forSession: screen.session)
            #expect(records.map(\.text) == [expected])
            #expect(await screen.sender.ids == records.map(\.id))
        }
    }
}
