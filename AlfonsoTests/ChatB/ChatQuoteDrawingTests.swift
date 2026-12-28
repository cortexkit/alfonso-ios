import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ChatQuoteTests {
    private static let sentQuote = "> Wording: the voice said it would \"pass that along to the main system\". It should speak as me, in the first person. That needs o\n\nYes we need to fix that"

    private func quoteLayout(_ text: NSAttributedString, width: CGFloat) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        return (storage, layout, container)
    }

    private func lineRect(at character: Int, layout: NSLayoutManager) -> CGRect {
        layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: nil)
    }

    @Test func sentQuoteRendersInLightAndDark() throws {
        let entry = AlfonChatEntry.turn(AgentTranscriptMessage(
            ordinal: 1, role: "user", text: Self.sentQuote, blockSummaries: []))
        let width: CGFloat = 393
        let height = TranscriptRowView.height(entry: entry, width: width)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.frame = CGRect(x: 0, y: 0, width: width, height: height + 40)
            let controller = UIViewController()
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            window.rootViewController = controller
            defer { window.isHidden = true; window.rootViewController = nil }
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 20, width: width, height: height))
            controller.view.addSubview(row)
            window.makeKeyAndVisible()
            window.traitCollection.performAsCurrent { row.render(entry: entry) { _ in } }
            controller.view.layoutIfNeeded()
            row.layoutIfNeeded()
            row.layoutIfNeeded()
            let bubble = try #require(ChatQuoteTestsHelpers.views(UserMessageBubbleView.self, in: row).first)
            let text = try #require(ChatQuoteTestsHelpers.views(QuoteTextView.self, in: bubble).first)
            let fitted = text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(abs(bubble.bounds.height - ceil(fitted) - UserMessageBubbleView.padding * 2) <= 0.5)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            if let directory = try TestRenders.folder("quote-bar") {
                let name = "after-\(style == .dark ? "dark" : "light").png"
                try data.write(to: directory.appendingPathComponent(name))
                print("quote render: \(directory.appendingPathComponent(name).path)")
            }
        }
    }

    @Test func sentQuoteRuleStopsBeforeComment() throws {
        let text = UserMessageBubbleView.attributedText(for: Self.sentQuote)
        let rowWidth: CGFloat = 393 - 32
        let width = UserMessageBubbleView.bubbleWidth(for: Self.sentQuote, width: rowWidth) - UserMessageBubbleView.padding * 2
        let (storage, layout, container) = quoteLayout(text, width: width)
        defer { withExtendedLifetime(storage) {} }
        let comment = (text.string as NSString).range(of: "Yes we need to fix that")
        let quoteLastLine = lineRect(at: comment.location - 2, layout: layout)
        let commentLine = lineRect(at: comment.location, layout: layout)
        let rules = QuoteTextView.ruleRects(in: text, layoutManager: layout, inset: .zero)
        let rule = try #require(rules.first)
        #expect(rules.count == 1)
        #expect(abs(rule.maxY - quoteLastLine.maxY) < 0.01)
        #expect(rule.maxY < commentLine.minY)
        #expect(rule.minX == 0 && rule.width == 2)
        #expect(quoteLastLine.minX == 12 && commentLine.minX == 0)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.inkSoft)
        #expect(text.attribute(.foregroundColor, at: comment.location, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.ink)
        #expect(abs(commentLine.minY - quoteLastLine.maxY - UserMessageBubbleView.blockSpacing) < 0.01)
        #expect(UserMessageBubbleView.height(for: Self.sentQuote, width: rowWidth)
                == ceil(layout.usedRect(for: container).height) + UserMessageBubbleView.padding * 2)
    }

    @Test func finalQuoteRuleEndsAtItsLastLine() throws {
        let source = "My comment first.\n\n> A final quote long enough to wrap onto several lines, with its last words still carrying the quote rule."
        let text = UserMessageBubbleView.attributedText(for: source)
        let (storage, layout, _) = quoteLayout(text, width: 297)
        defer { withExtendedLifetime(storage) {} }
        let rules = QuoteTextView.ruleRects(in: text, layoutManager: layout, inset: .zero)
        #expect(rules.count == 1)
        let rule = try #require(rules.first)
        let start = (text.string as NSString).range(of: "A final quote").location
        #expect(rule.minY == lineRect(at: start, layout: layout).minY)
        #expect(rule.maxY == lineRect(at: text.length - 1, layout: layout).maxY)
    }

    @Test func alternatingQuotesKeepSeparateRulesAboveTheirComments() throws {
        let quotes = ["First quoted passage that wraps across the narrow bubble onto another line.",
                      "Second quoted passage with enough words to wrap as well."]
        let comments = ["First comment.", "Second comment."]
        let source = "> \(quotes[0])\n\n\(comments[0])\n\n> \(quotes[1])\n\n\(comments[1])"
        let text = UserMessageBubbleView.attributedText(for: source)
        let (storage, layout, container) = quoteLayout(text, width: 297)
        defer { withExtendedLifetime(storage) {} }
        let rules = QuoteTextView.ruleRects(in: text, layoutManager: layout, inset: .zero)
        try #require(rules.count == 2)
        for index in quotes.indices {
            let quote = (text.string as NSString).range(of: quotes[index])
            let comment = (text.string as NSString).range(of: comments[index])
            #expect(rules[index].minY == lineRect(at: quote.location, layout: layout).minY)
            #expect(rules[index].maxY == lineRect(at: NSMaxRange(quote) - 1, layout: layout).maxY)
            #expect(rules[index].maxY < lineRect(at: comment.location, layout: layout).minY)
        }
        let withoutRules = NSMutableAttributedString(attributedString: text)
        withoutRules.removeAttribute(ChatQuoteStyle.attribute, range: NSRange(location: 0, length: text.length))
        let (plainStorage, plainLayout, plainContainer) = quoteLayout(withoutRules, width: 297)
        defer { withExtendedLifetime(plainStorage) {} }
        #expect(layout.usedRect(for: container) == plainLayout.usedRect(for: plainContainer))
    }

    @Test func agentQuoteRuleStopsBeforeFollowingParagraphInBothProseBuilders() async throws {
        let quote = "Quoted agent words that wrap onto more than one line at a phone's width."
        let paragraph = "An unquoted agent paragraph follows."
        let blocks = try #require(RichJSON.parse("""
            [{"m":"quote","k":[{"m":"p","k":[{"t":"\(quote)"}]}]},
             {"m":"p","k":[{"t":"\(paragraph)"}]}]
            """)?.array)
        let rich = try #require(await RichProseBuilder.textPart(blocks, width: 361, citationBase: 1, measure: { _ in nil }))
        let standard = MarkdownAttributedText.make(
            from: "> \(quote)\n\n\(paragraph)", pointSize: 16, lineSpacing: ReplySpacing.line,
            blockSpacing: ReplySpacing.block, listItemSpacing: ReplySpacing.listItem)
        for text in [standard, rich.string] {
            let (storage, layout, _) = quoteLayout(text, width: 361)
            defer { withExtendedLifetime(storage) {} }
            let rules = QuoteTextView.ruleRects(in: text, layoutManager: layout, inset: .zero)
            #expect(rules.count == 1)
            let rule = try #require(rules.first)
            let lastQuote = NSMaxRange((text.string as NSString).range(of: quote)) - 1
            let comment = (text.string as NSString).range(of: paragraph).location
            #expect(rule.maxY == lineRect(at: lastQuote, layout: layout).maxY)
            #expect(rule.maxY < lineRect(at: comment, layout: layout).minY)
        }
    }

    private func assertRuleStopsBeforeComment(in text: QuoteTextView) throws {
        let comment = (text.attributedText.string as NSString).range(of: "Yes we need to fix that")
        try #require(comment.location != NSNotFound)
        text.layoutManager.ensureLayout(for: text.textContainer)
        let rules = QuoteTextView.ruleRects(in: text.attributedText, layoutManager: text.layoutManager, inset: text.textContainerInset)
        #expect(rules.count == 1)
        let rule = try #require(rules.first)
        let last = lineRect(at: comment.location - 2, layout: text.layoutManager)
        let next = lineRect(at: comment.location, layout: text.layoutManager)
        #expect(rule.maxY == last.maxY + text.textContainerInset.top)
        #expect(rule.maxY < next.minY + text.textContainerInset.top)
    }

    @Test func sentQuoteRuleSurvivesBubbleReuseAtPhoneWidthsAndLargeType() throws {
        let screen = try screen()
        defer { screen.finish() }
        let bubble = UserMessageBubbleView()
        screen.controller.view.addSubview(bubble)
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            screen.window.traitOverrides.preferredContentSizeCategory = category
            screen.window.updateTraitsIfNeeded()
            for phoneWidth: CGFloat in [320, 393, 440] {
                for source in [Self.sentQuote, "Short replacement.", Self.sentQuote] {
                    bubble.render(text: source)
                    let width = phoneWidth - 2 * TranscriptRowView.horizontalPadding
                    bubble.frame = CGRect(x: 0, y: 60, width: width, height: bubble.height(for: width))
                    bubble.layoutIfNeeded()
                    if source == Self.sentQuote {
                        let text = try #require(ChatQuoteTestsHelpers.views(QuoteTextView.self, in: bubble).first)
                        try assertRuleStopsBeforeComment(in: text)
                    }
                }
            }
        }
    }

    @Test func sentQuoteRuleStopsWithMentionAndPlaceholderInsideQuote() throws {
        let screen = try screen()
        defer { screen.finish() }
        for replacement in ["@ALE", "\u{FFFC}"] {
            let source = Self.sentQuote.replacingOccurrences(of: "the voice", with: replacement)
            let bubble = UserMessageBubbleView()
            screen.controller.view.addSubview(bubble)
            defer { bubble.removeFromSuperview() }
            MentionDisplay.$snapshot.withValue(MentionDisplayTestsHelpers.snapshot) { bubble.render(text: source) }
            bubble.frame = CGRect(x: 0, y: 60, width: 361, height: bubble.height(for: 361))
            bubble.layoutIfNeeded()
            let text = try #require(ChatQuoteTestsHelpers.views(QuoteTextView.self, in: bubble).first)
            try assertRuleStopsBeforeComment(in: text)
        }
    }

    /// A sent message keeps its quote's rule when the stored message takes the
    /// place of the row that the phone drew while sending.
    @Test func aSentAndThenStoredQuoteKeepsItsRuleAboveTheComment() throws {
        let screen = try screen()
        defer { screen.finish() }
        var pending = SentMessage(text: Self.sentQuote, sentAt: Date())
        pending.deliveredAt = Date()
        pending.clientMessageID = pending.id
        let stored = try #require(ChatListEntry(ChatListSample.person(Self.sentQuote, message: 1, id: pending.id).raw))
        let rows = [AlfonChatEntry.sent(pending)] + ChatListRows.pieces(stored).compactMap(\.entry)
        #expect(rows.map(\.id) == [stored.id, stored.id])
        let row = TranscriptRowView()
        screen.controller.view.addSubview(row)
        for entry in rows {
            let height = TranscriptRowView.height(entry: entry, width: 393)
            row.frame = CGRect(x: 0, y: 60, width: 393, height: height)
            row.render(entry: entry) { _ in }
            row.layoutIfNeeded()
            let text = try #require(ChatQuoteTestsHelpers.views(QuoteTextView.self, in: row).first)
            try assertRuleStopsBeforeComment(in: text)
        }
    }

    @Test func richAgentQuoteRuleStopsWithInlineChip() async throws {
        let source = Self.sentQuote.replacingOccurrences(of: "the voice", with: "<Badge>the voice</Badge>")
        let prepared = try await RichProseResilienceTestsHelpers.prepare(source)
        let body = RichReplyBodyView(prepared: prepared, width: 361)
        let text = try #require(ChatQuoteTestsHelpers.views(QuoteTextView.self, in: body).first)
        #expect(text.attributedText.string.contains("\u{FFFC}"))
        text.layoutManager.ensureLayout(for: text.textContainer)
        let rules = QuoteTextView.ruleRects(in: text.attributedText, layoutManager: text.layoutManager, inset: .zero)
            .sorted { $0.minY < $1.minY }
        var union = try #require(rules.first)
        let comment = (text.attributedText.string as NSString).range(of: "Yes we need to fix that").location
        let last = lineRect(at: comment - 2, layout: text.layoutManager)
        let next = lineRect(at: comment, layout: text.layoutManager)
        for rule in rules {
            #expect(rule.minY <= union.maxY, "The rule must remain continuous across an inline chip")
            #expect(rule.maxY < next.minY)
            union = union.union(rule)
        }
        #expect(union.maxY == last.maxY)
    }

    @Test func quotedBubbleMeasuresTheTextActuallyDrawnInBothAppearancesAndLargeType() throws {
        let screen = try screen()
        defer { screen.finish() }
        for style in [UIUserInterfaceStyle.light, .dark] {
            screen.window.overrideUserInterfaceStyle = style
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                screen.window.traitOverrides.preferredContentSizeCategory = category
                screen.window.updateTraitsIfNeeded()
                let bubble = UserMessageBubbleView()
                screen.controller.view.addSubview(bubble)
                bubble.traitOverrides.preferredContentSizeCategory = category
                bubble.updateTraitsIfNeeded()
                defer { bubble.removeFromSuperview() }
                bubble.render(text: "> Selected words long enough to wrap inside the bubble at a narrow width.\n>\n> Another quoted line.\n\nMy own reply also wraps across the offered width.")
                let width: CGFloat = 300
                let measured = UserMessageBubbleView.height(for: bubble.text, width: width)
                bubble.frame = CGRect(x: 0, y: 60, width: width, height: measured)
                bubble.layoutIfNeeded()
                let text = try #require(ChatQuoteTestsHelpers.views(UITextView.self, in: bubble).first)
                text.updateTraitsIfNeeded()
                let drawnTextHeight = ceil(text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude)).height)
                #expect(abs(measured - (drawnTextHeight + UserMessageBubbleView.padding * 2)) <= 0.5)
                let fitted = bubble.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                #expect(abs(measured - fitted.height) <= 0.5)
                #expect(text.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.inkSoft)
                let paragraph = try #require(text.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                #expect(paragraph.headIndent == ChatQuoteStyle.indent)
                #expect(text is QuoteTextView)
                #expect(text.traitCollection.preferredContentSizeCategory == category)
            }
        }
    }

}

extension ChatQuoteTests {
    private func quoteRenderFields(style: UIUserInterfaceStyle) throws -> (Screen, ComposerTextField, ComposerTextField) {
        let screen = try screen()
        screen.window.overrideUserInterfaceStyle = style
        func field(y: CGFloat) -> ComposerTextField {
            let field = ComposerTextField()
            field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
            field.backgroundColor = AgentPagePalette.UIColors.paper
            field.frame = CGRect(x: 16, y: y, width: 320, height: 110)
            screen.controller.view.addSubview(field)
            return field
        }
        return (screen, field(y: 70), field(y: 210))
    }

    private func quoteFieldImage(_ field: ComposerTextField) throws -> (width: Int, height: Int, rowBytes: Int, bytes: [UInt8]) {
        field.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: field.bounds, format: format).image { _ in
            field.drawHierarchy(in: field.bounds, afterScreenUpdates: true)
        }
        let cgImage = try #require(image.cgImage)
        try #require(cgImage.bitsPerComponent == 8 && cgImage.bitsPerPixel == 32)
        let data = try #require(cgImage.dataProvider?.data)
        return (cgImage.width, cgImage.height, cgImage.bytesPerRow, [UInt8](data as Data))
    }

    @Test func quoteAttachmentRendersNoFallbackIcon() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let (screen, field, control) = try quoteRenderFields(style: style)
            defer { screen.finish() }
            field.appendQuoteBlock("Rust")
            #expect(await eventually { field.layoutIfNeeded(); return field.quoteAttachmentViews.count == 1 })
            let card = try #require(ChatQuoteTestsHelpers.views(ComposerQuoteCard.self, in: field).first)
            let frame = card.convert(card.bounds, to: field)
            let actual = try quoteFieldImage(field)
            let background = try quoteFieldImage(control)
            try #require(actual.width == background.width && actual.height == background.height)
            func changedPixels(in rect: CGRect) -> Int {
                var changed = 0
                for y in Int(ceil(rect.minY))..<Int(floor(rect.maxY)) {
                    for x in Int(ceil(rect.minX))..<Int(floor(rect.maxX)) {
                        let actualIndex = y * actual.rowBytes + x * 4
                        let backgroundIndex = y * background.rowBytes + x * 4
                        if (0..<4).contains(where: { abs(Int(actual.bytes[actualIndex + $0]) - Int(background.bytes[backgroundIndex + $0])) > 2 }) {
                            changed += 1
                        }
                    }
                }
                return changed
            }
            let bar = CGRect(x: frame.minX, y: frame.minY + 4, width: ChatQuoteStyle.barWidth, height: frame.height - 8)
            #expect(changedPixels(in: bar) > 0, "the sampled image must include the drawn quote rule")
            let emptyInk = CGRect(x: frame.minX + 96, y: frame.minY + 4,
                                  width: frame.width - 96 - ComposerMetrics.quoteRemoveSide - 4, height: frame.height - 8)
            #expect(changedPixels(in: emptyInk) == 0, "TextKit drew a fallback attachment icon in the quote's empty area (style \(style.rawValue))")
        }
    }

    /// The text view's explicit reading order and native view hierarchy must
    /// not both expose a quote's controls as separate accessibility routes.
    @Test func quotesExposeExactlyOneAccessibleLabelAndRemoveControl() async throws {
        let (screen, field, _) = try quoteRenderFields(style: .dark)
        defer { screen.finish() }
        for quote in ["Rust", "Swift"] {
            field.appendQuoteBlock(quote)
            field.insertText("Comment on \(quote)")
        }
        #expect(await eventually { field.layoutIfNeeded(); return field.quoteAttachmentViews.count == 2 })
        func nativeLabels(_ view: UIView) -> [String] {
            guard !view.isHidden, !view.accessibilityElementsHidden else { return [] }
            if view.isAccessibilityElement { return view.accessibilityLabel.map { [$0] } ?? [] }
            return view.subviews.flatMap(nativeLabels)
        }
        let explicit = try #require(field.accessibilityElements)
        let labels = explicit.compactMap { ($0 as? NSObject)?.accessibilityLabel } + field.subviews.flatMap(nativeLabels)
        for quote in ["Rust", "Swift"] {
            #expect(labels.filter { $0 == "Quote: \(quote)" }.count == 1, "quote \(quote) has duplicate accessibility routes: \(labels)")
            #expect(labels.filter { $0 == "Remove quote: \(quote)" }.count == 1, "remove \(quote) has duplicate accessibility routes: \(labels)")
        }
        let remove = try #require(explicit.compactMap { $0 as? UIAccessibilityElement }.first { $0.accessibilityLabel == "Remove quote: Rust" })
        #expect(remove.accessibilityActivate())
        #expect(field.quoteParts == [.text("Comment on Rust"), .quote("Swift"), .text("Comment on Swift")])
    }
}
