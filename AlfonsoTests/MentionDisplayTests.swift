import SwiftUI
import Testing
import UIKit
import SubcChatAskSupport
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ProseTypographyTests {
    private func drawn(_ content: UIView) throws -> [NSAttributedString] {
        let offered = CGSize(width: 350, height: 1_200)
        content.frame = CGRect(origin: .zero, size: content.sizeThatFits(offered))
        content.layoutIfNeeded()
        func texts(_ view: UIView) -> [NSAttributedString] {
            if let text = view as? SelectableMarkdownTextView { return [text.attributedText] }
            return view.subviews.flatMap(texts)
        }
        let result = texts(content)
        #expect(!result.isEmpty, "The native prose view must have drawn text")
        return result
    }

    private func prose(_ source: String, style: MarkdownProseStyle = .page()) -> MarkdownProseView {
        MarkdownProseView(markdown: source, mentions: MentionDisplayTests.snapshot, style: style)
    }


    private func drawn(_ reader: SystemPromptReader) throws -> [NSAttributedString] {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 350, height: 1_200))
        window.rootViewController = reader
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        reader.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        func texts(_ view: UIView) -> [NSAttributedString] {
            if let text = view as? SelectableMarkdownTextView { return [text.attributedText] }
            return view.subviews.flatMap(texts)
        }
        let result = texts(reader.view)
        #expect(!result.isEmpty, "The production prose builder must have drawn text")
        return result
    }

    private func drawn(_ reader: DocumentReaderPage) async throws -> [NSAttributedString] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = reader
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        func texts(_ view: UIView) -> [NSAttributedString] {
            if let text = view as? UITextView, let attributed = text.attributedText { return [attributed] }
            return view.subviews.flatMap(texts)
        }
        try #require(await pageEventually { !texts(reader.view).isEmpty }, "The native reader must draw its prose")
        return texts(reader.view)
    }

    @Test func askQuestionUsesSerifInkAndOneLineChip() throws {
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(
            #"{"requestID":"typography","question":"Ask @ALF before publishing.","askedAt":0}"#.utf8))
        let text = try #require(try drawn(AskOpeningSections(ask: ask, mentions: MentionDisplayTests.snapshot)).first)
        let expected = UIFont(descriptor: UIFont.systemFont(ofSize: 23, weight: .medium)
            .fontDescriptor.withDesign(.serif)!, size: 23)
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(font == expected)
        let color = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: appearance)
            #expect(color.resolvedColor(with: traits) == AgentPagePalette.UIColors.ink.resolvedColor(with: traits))
        }
        var chip: MentionChipAttachment?
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let value = value as? MentionChipAttachment { chip = value }
        }
        #expect(try #require(chip).bounds.height == expected.ascender - expected.descender)
    }

    @Test func verbatimClarificationUsesFifteenPointBody() throws {
        let view = MentionProseView(text: "Literal **words** @ALF", verbatim: true, style: AskPageProse.body,
            mentions: MentionDisplayTests.snapshot)
        let text = try #require(try drawn(view).first)
        #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 15)
        #expect(MentionDraft.plainText(of: text) == "Literal **words** @ALF")
    }

    @Test func readerHeadingUsesSemiboldAndBodyUsesSeventeenPoints() async throws {
        let strings = try await drawn(DocumentReaderPage(title: "Notes", mime: "text/markdown", digest: "",
            noun: "attachment", reading: .markdown("# Heading\n\nParagraph"), load: {}, close: {}))
        let heading = try #require(strings.first(where: { $0.string == "Heading" }))
        #expect(heading.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == .systemFont(ofSize: 17, weight: .semibold))
        let paragraph = try #require(strings.first(where: { $0.string == "Paragraph" }))
        #expect((paragraph.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 17)
    }

    @Test func defaultProseDrawsNativeEmphasisCodeAndMention() throws {
        let actual = try #require(try drawn(prose("Plain **bold** `code` @ALF.")).first)
        #expect((actual.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 16)
        let bold = (actual.string as NSString).range(of: "bold").location
        let code = (actual.string as NSString).range(of: "code").location
        #expect((actual.attribute(.font, at: bold, effectiveRange: nil) as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        #expect(actual.attribute(.font, at: code, effectiveRange: nil) as? UIFont == .monospacedSystemFont(ofSize: 16, weight: .regular))
        #expect(MentionDraft.chips(in: actual).map(\.name) == ["ALF"])
    }

    @Test func systemPromptReaderRestoresBodyHeadingsAndQuote() throws {
        let strings = try drawn(SystemPromptReader(text: "# Heading\n\nParagraph\n\n### Small\n\n- Item\n\n> Quoted", mentions: MentionDisplayTests.snapshot))
        for word in ["Paragraph", "Item", "Quoted"] {
            let text = try #require(strings.first(where: { $0.string.contains(word) }))
            #expect(text.attribute(.font, at: text.string.range(of: word)!.lowerBound.utf16Offset(in: text.string), effectiveRange: nil) as? UIFont == .systemFont(ofSize: 17))
        }
        for (word, size) in [("Heading", CGFloat(17)), ("Small", CGFloat(15))] {
            let text = try #require(strings.first(where: { $0.string == word }))
            #expect(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == .systemFont(ofSize: size, weight: .semibold))
        }
        let paragraph = try #require(strings.first(where: { $0.string == "Paragraph" }))
        #expect(paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .label)
        let quote = try #require(strings.first(where: { $0.string == "Quoted" }))
        #expect(quote.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .secondaryLabel)
    }

    @Test func quotesRestoreHierarchicalCallerInkInAskAndAttachment() async throws {
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(
            #"{"requestID":"quote-typography","question":"Publish?","whyItMatters":"> Quoted","askedAt":0}"#.utf8))
        let askText = try #require(try drawn(AskOpeningSections(ask: ask, mentions: MentionDisplayTests.snapshot)).first(where: { $0.string == "Quoted" }))
        let readerStrings = try await drawn(DocumentReaderPage(title: "Notes", mime: "text/markdown", digest: "",
            noun: "attachment", reading: .markdown("> Quoted"), load: {}, close: {}))
        let readerText = try #require(readerStrings.first(where: { $0.string == "Quoted" }))
        for (text, light, dark, size) in [
            (askText, [0.42, 0.40, 0.375], [0.690, 0.667, 0.635], CGFloat(15)),
            (readerText, [0.11, 0.106, 0.098], [0.925, 0.910, 0.882], CGFloat(17)),
        ] {
            #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == size)
            let color = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            for (appearance, rgb) in [(UIUserInterfaceStyle.light, light), (.dark, dark)] {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                color.resolvedColor(with: UITraitCollection(userInterfaceStyle: appearance)).getRed(&r, green: &g, blue: &b, alpha: &a)
                #expect(abs(r - rgb[0]) < 0.001 && abs(g - rgb[1]) < 0.001 && abs(b - rgb[2]) < 0.001)
                #expect(a == 0.5, "Hierarchical secondary halves the caller's ink opacity, not its RGB components")
            }
        }
    }

    @Test func roomPostUsesFifteenAndAHalfPointInk() throws {
        let text = try #require(try drawn(prose("Room post @ALF.", style: .room)).first)
        #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 15.5)
        #expect(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == AgentPagePalette.UIColors.ink)
    }

    @Test func styledLinksKeepInkAndLineSpacing() throws {
        var style = AskPageProse.question
        style.lineSpacing = 3
        let text = try #require(try drawn(prose("Read [the notes](https://example.com).", style: .page(style))).first)
        let link = (text.string as NSString).range(of: "the notes").location
        #expect(text.attribute(.foregroundColor, at: link, effectiveRange: nil) as? UIColor == style.color)
        #expect(text.attribute(.underlineColor, at: link, effectiveRange: nil) as? UIColor == style.color)
        #expect(text.attribute(.underlineStyle, at: link, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        #expect((text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing == 3)
        style.linkColor = .systemPurple
        let custom = try #require(try drawn(prose("[Notes](https://example.com)", style: .page(style))).first)
        #expect(custom.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .systemPurple)
        #expect(custom.attribute(.underlineColor, at: 0, effectiveRange: nil) as? UIColor == .systemPurple)
    }

    @Test func headingsKeepTheBaseSerifDesignAtBothSizes() throws {
        let strings = try drawn(prose("# First\n\n### Third", style: .page(AskPageProse.question)))
        for (word, size) in [("First", CGFloat(17)), ("Third", CGFloat(15))] {
            let text = try #require(strings.first(where: { $0.string == word }))
            let expected = UIFont(descriptor: UIFont.systemFont(ofSize: size, weight: .semibold)
                .fontDescriptor.withDesign(.serif)!, size: size)
            #expect(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont == expected)
        }
    }

    @Test func onlyRecognizedProseMentionsDrawChips() throws {
        let text = try drawn(prose("Plain\n\nKnown @ALF.\n\nUnknown @nobody.\n\n`@ALF`\n\n[@ALF](https://example.com)",
            style: .page(AskPageProse.body)))
        #expect(text.count == 5)
        #expect(text.map { MentionDraft.chips(in: $0).map(\.name) } == [[], ["ALF"], [], [], []])
    }

    @Test func readerAndQuoteStylesAlsoReachMentionParagraphs() throws {
        let strings = try drawn(SystemPromptReader(text: "Paragraph @ALF.\n\n> Quoted @ALF.", mentions: MentionDisplayTests.snapshot))
        #expect(strings.count == 2)
        for text in strings {
            #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 17)
            #expect(MentionDraft.chips(in: text).map(\.name) == ["ALF"])
        }
        let quote = try #require(strings.first(where: { $0.string.hasPrefix("Quoted") }))
        #expect(quote.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == .secondaryLabel)
        for style in [AskPageProse.explainer, ProseStyle(font: .systemFont(ofSize: 17), color: AgentPagePalette.UIColors.ink)] {
            let text = try #require(try drawn(prose("> Quoted @ALF.", style: .page(style))).first)
            #expect(MentionDraft.chips(in: text).map(\.name) == ["ALF"])
            let color = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            for appearance in [UIUserInterfaceStyle.light, .dark] {
                #expect(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: appearance)).cgColor.alpha == 0.5)
            }
        }
    }

    @Test func styledProsePunctuationHasNoOuterChipGapAndKeepsLineMetrics() throws {
        for style in [AskPageProse.question, AskPageProse.body, RoomStyle.prose,
                      ProseStyle(font: .systemFont(ofSize: 17), color: AgentPagePalette.UIColors.ink)] {
            let text = try #require(try drawn(MentionProseView(text: "and @ALF.", style: style,
                mentions: MentionDisplayTests.snapshot)).first)
            #expect(text.string == "and \u{FFFC}.")
            let chip = try #require(text.attribute(.attachment, at: 4, effectiveRange: nil) as? MentionChipAttachment)
            #expect(chip.bounds.minX == 0)
            #expect(chip.bounds.width == MentionChip.size(chip.target, font: style.font).width)
            #expect(chip.bounds.height == style.font.ascender - style.font.descender)
            let view = SelectableMarkdownTextView()
            view.setLinkedText(text)
            view.frame = CGRect(x: 0, y: 0, width: 350, height: 100)
            view.layoutIfNeeded()
            let start = view.caretRect(for: try #require(view.position(from: view.beginningOfDocument, offset: 4)))
            let end = view.caretRect(for: try #require(view.position(from: view.beginningOfDocument, offset: 5)))
            #expect(abs(end.minX - start.minX - chip.bounds.width) <= 1)
            let chipHeight = view.sizeThatFits(CGSize(width: 350, height: 100)).height
            view.setLinkedText(NSAttributedString(string: "and words.", attributes: [.font: style.font]))
            #expect(view.sizeThatFits(CGSize(width: 350, height: 100)).height == chipHeight)
        }
        let code = try #require(try drawn(MentionProseView(text: "`code` @ALF.", style: AskPageProse.body,
            mentions: MentionDisplayTests.snapshot)).first)
        #expect((code.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == 15)
    }

    @Test func chipLineHeightStaysWithinOnePointOfNativeAskAndRoomProse() {
        for (name, style) in [("ask", AskPageProse.body), ("room", RoomStyle.prose)] {
            let source = "Ask @ALF before publishing."
            let native = MentionProseView(text: source, style: style, mentions: .init())
            let chipped = MentionProseView(text: source, style: style, mentions: MentionDisplayTests.snapshot)
            let offer = CGSize(width: 350, height: 100)
            let nativeHeight = native.sizeThatFits(offer).height
            let chipHeight = chipped.sizeThatFits(offer).height
            #expect(abs(chipHeight - nativeHeight) < 1)
            print("CHIPMETRICS \(name): native=\(nativeHeight)pt chip=\(chipHeight)pt delta=\(chipHeight - nativeHeight)pt")
        }
    }

    @Test func listMarkerKeepsItsColumnBesideAMention() throws {
        let view = prose("- Ask @ALF before publishing.", style: .room)
        view.frame = CGRect(origin: .zero, size: view.sizeThatFits(CGSize(width: 350, height: 100)))
        view.layoutIfNeeded()
        func firstProse(_ view: UIView) -> SelectableMarkdownTextView? {
            if let text = view as? SelectableMarkdownTextView { return text }
            return view.subviews.lazy.compactMap(firstProse).first
        }
        let text = try #require(firstProse(view))
        #expect(text.convert(text.bounds, to: view).minX == 20)
        #expect(text.bounds.width == 330)
    }
}

@MainActor @Suite(.serialized)
struct ProseTypographyRenderTests {
    private func export<V: View>(_ view: V, name: String, style: UIUserInterfaceStyle) throws {
        let host = UIHostingController(rootView: view.environment(\.colorScheme, style == .dark ? .dark : .light))
        host.safeAreaRegions = []
        try export(host, name: name, style: style)
    }

    private func export(_ host: UIViewController, name: String, style: UIUserInterfaceStyle) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = try #require(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }.pngData())
        #expect(data.count > 10_000, "The render must contain the prose, not an empty surface")
        if let directory = try TestRenders.folder("ask-typography-renders") {
            let file = directory.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file)
        }
    }

    @Test func askAndClarificationLightAndDark() throws {
        let ask = try AskFormVectors.record("kinds_get") { raw in
            raw["title"] = "AFT sandbox access"
            raw["question"] = "AFT sandbox access"
            raw["rounds"] = [["round": 1, "questions": [[
                "id": "access", "kind": "single", "title": "Allow AFT to read the requested folder?",
                "subtitle": "The agent needs the sample files to check the rendered page.",
                "options": [["id": "once", "label": "Allow once"], ["id": "deny", "label": "Don't allow"]],
            ]]]]
        }
        let model = AskListViewModel(client: FormTestClient(record: try JSONEncoder().encode(ask), replies: []))
        model.syncFormDraft(with: ask)
        let threadAsk = try JSONDecoder().decode(AskRequest.self, from: Data(#"{"requestID":"typography-thread","question":"Should @ALF publish the release notes?","askedAt":0,"thread":[{"who":"user","text":"Which parts of the plan change?","atMs":1000},{"who":"agent","text":"Only the **release notes**, after @ALF verifies the examples.","atMs":2000}]}"#.utf8))
        let threadPage = AskDetailView(model: model, ask: threadAsk)
        let formPage = AskDetailView(model: model, ask: ask)
        for style in [UIUserInterfaceStyle.light, .dark] {
            try export(ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    AskSubviewFixture(AskOpeningSections(ask: ask, model: model, mentions: MentionDisplayTests.snapshot))
                    AskSubviewFixture(formPage.formSection(ask), owner: formPage)
                }.padding(18)
            }.background(Color(uiColor: PaperPalette.paper)), name: "ask-form", style: style)
            try export(VStack(alignment: .leading, spacing: 20) {
                AskSubviewFixture(AskOpeningSections(ask: threadAsk, model: model, mentions: MentionDisplayTests.snapshot))
                AskSubviewFixture(threadPage.clarificationThreadSection(threadAsk), owner: threadPage)
                Spacer(minLength: 0)
            }.padding(18).background(Color(uiColor: PaperPalette.paper)), name: "ask-clarification", style: style)
        }
    }

    @Test func readerRoomAndReviewLightAndDark() throws {
        let source = "# Release notes\n\nA readable paragraph with **important words** and @ALF.\n\n> Verify the examples before publishing."
        let review = ReviewReaderModel(path: "/notes.md", file: source, sha256: String(repeating: "a", count: 64),
            computerID: "typography", target: ReviewTarget(agentID: "agent_alf", agentName: "ALF"),
            client: ReviewTestClient([]))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try export(DocumentReaderPage(title: "Release notes", mime: "text/markdown", digest: "",
                noun: "attachment", reading: .markdown(source), load: {}, close: {}), name: "attachment-reader", style: style)
            try export(VStack(alignment: .leading) {
                AskSubviewFixture(MarkdownProseView(markdown: source, mentions: MentionDisplayTests.snapshot, style: .room))
                    .padding(13).background(Color(uiColor: PaperPalette.card), in: RoundedRectangle(cornerRadius: 16))
                Spacer(minLength: 0)
            }.padding(18).background(Color(uiColor: PaperPalette.paper)), name: "room-post", style: style)
            let reviewReader = ReviewReaderSurface(model: review, source: false)
            reviewReader.view.backgroundColor = PaperPalette.paper
            try export(reviewReader, name: "review-fallback", style: style)
        }
    }
}

@MainActor
@Suite("Written mentions", .serialized)
struct MentionDisplayTests: RoomTestWaits {
    static let snapshot = MentionDisplaySnapshot(items: [
        .init(target: .agent("ALF", detail: "", creature: nil), agentID: "agent_alf"),
        .init(target: .agent("SUBC", detail: "", creature: nil), agentID: "agent_subc"),
        .init(target: .person("Robin", detail: ""), agentID: nil),
    ])

    private func attributed(_ source: String, snapshot: MentionDisplaySnapshot = Self.snapshot) -> NSAttributedString {
        MentionDisplay.$snapshot.withValue(snapshot) {
            AgentProseCache.attributed(markdown: source, pointSize: 16, lineSpacing: 0, blockSpacing: 6)
        }
    }

    @Test func matchesRegistryNamesIgnoringCaseAndLeavesUnknownNamesPlain() {
        let text = attributed("👩🏽‍💻 Ask **@aLf**, then @SUBC and @unknown. @all @Robin")
        #expect(MentionDraft.chips(in: text).map(\.name) == ["ALF", "SUBC", "Robin"])
        #expect(text.string.contains("@unknown"))
        #expect(text.string.contains("@all"))
        #expect(MentionDraft.plainText(of: text) == "👩🏽‍💻 Ask @ALF, then @SUBC and @unknown. @all @Robin")
    }

    @Test func aNameOfSeveralWordsIsOneMention() throws {
        let known = MentionDisplaySnapshot(items: [
            .init(target: .agent("Tax Help", detail: "", creature: nil), agentID: "agent-tax"),
            .init(target: .agent("Tax", detail: "", creature: nil), agentID: "agent-short"),
        ])
        #expect(known.namesOfSeveralWords == ["Tax Help"])
        let source = "é Ask @tax help today, and @Tax tomorrow."
        try MentionDisplay.$snapshot.withValue(known) {
            let marked = MarkdownAttributedText.inline(source, font: .systemFont(ofSize: 16), lineSpacing: 0, keepingLinks: true, mentions: known)
            #expect(MentionDraft.chips(in: marked).map(\.name) == ["Tax Help", "Tax"])
            #expect(MentionDraft.plainText(of: marked) == "é Ask @Tax Help today, and @Tax tomorrow.")
            let verbatim = MentionVerbatimProse.attributed(source, style: ProseStyle(), mentions: known, deferImages: false)
            #expect(MentionDraft.chips(in: verbatim).map(\.name) == ["Tax Help", "Tax"])
        }
        // Without that Fonso, the same words name the other one.
        let short = MentionDisplaySnapshot(items: [known.items[1]])
        #expect(TextReferenceLinks.mentions(in: source, names: short.namesOfSeveralWords).map(\.target) == ["tax", "Tax"])
    }

    @Test func codeLinksAndTablesNeverContainMentionChips() {
        let text = attributed("""
            @ALF `@SUBC` [@ALF](https://example.com)

            ```
            @ALF
            ```

            | Name | Status |
            | --- | --- |
            | @SUBC | Ready |
            """)
        #expect(MentionDraft.chips(in: text).map(\.name) == ["ALF"])
        #expect(text.string.contains("@SUBC"))
        #expect(text.string.contains("@ALF"))
        MentionDisplay.$snapshot.withValue(Self.snapshot) {
            let label = MarkdownAttributedText.inline("@ALF", font: .systemFont(ofSize: 16), lineSpacing: 0)
            #expect(MentionDraft.chips(in: label).isEmpty, "table cell labels must stay words")
        }
    }

    @Test func attachmentsUseExactlyOneLineAndOnlyAgentsNavigate() throws {
        let text = attributed("@ALF @Robin")
        let attachment = try #require(text.attribute(.attachment, at: 0, effectiveRange: nil) as? MentionChipAttachment)
        let font = UIFont.systemFont(ofSize: 16)
        #expect(attachment.bounds.height == MentionChip.lineHeight(font))
        #expect(attachment.bounds.minY == font.descender)
        let url = try #require(text.attribute(.link, at: 0, effectiveRange: nil) as? URL)
        var opened: [String] = []
        let previous = MentionDisplay.openAgent
        MentionDisplay.openAgent = { opened.append($0) }
        defer { MentionDisplay.openAgent = previous }
        #expect(MentionDisplay.open(url))
        #expect(opened == ["agent_alf"])
        #expect(text.attribute(.link, at: text.length - 1, effectiveRange: nil) == nil)
        let shown = ChatLinks.shared.shown(text).text
        #expect(shown.attribute(.link, at: 0, effectiveRange: nil) as? URL == url)
    }

    /// The capsule's inner padding and round end remain visible, but
    /// neither display conversion nor the shared typing attachment adds a gap.
    @Test func punctuationImmediatelyFollowsTheZeroMarginAttachment() throws {
        let font = UIFont.systemFont(ofSize: 16)
        let typing = NSMutableAttributedString(attributedString: MentionChip.attributed(
            .person("Robin", detail: ""), font: font, attributes: [.font: font]))
        typing.append(NSAttributedString(string: ",", attributes: [.font: font]))
        for text in [attributed("@Robin,"), typing] {
            #expect(text.string == "\u{FFFC},")
            let chip = try #require(text.attribute(.attachment, at: 0, effectiveRange: nil) as? MentionChipAttachment)
            let image = try #require(chip.image)
            #expect(chip.bounds.minX == 0)
            #expect(chip.bounds.width == MentionChip.size(chip.target, font: font).width)
            #expect(chip.bounds.height == MentionChip.lineHeight(font))
            let cg = try #require(image.cgImage)
            let stride = cg.width * 4
            var pixels = [UInt8](repeating: 0, count: stride * cg.height)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(
                    data: bytes.baseAddress, width: cg.width, height: cg.height,
                    bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: CGFloat(cg.height)))
                return true
            }
            #expect(drawn)
            let middle = (cg.height / 2) * stride
            #expect(pixels[middle + 3] > 0, "the capsule must reach the image's leading edge")
            #expect(pixels[middle + (cg.width - 1) * 4 + 3] > 0, "the capsule must reach its trailing edge")
            for view in [UITextView(usingTextLayoutManager: false), UITextView(usingTextLayoutManager: true)] {
                view.isScrollEnabled = false
                view.textContainerInset = .zero
                view.textContainer.lineFragmentPadding = 0
                view.attributedText = text
                view.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
                view.layoutIfNeeded()
                let before = view.caretRect(for: view.beginningOfDocument)
                let after = view.caretRect(for: try #require(view.position(from: view.beginningOfDocument, offset: 1)))
                let extraAdvance = after.minX - before.minX - chip.bounds.width
                #expect(extraAdvance <= 1, "TextKit must not add an outer attachment margin")
            }
        }
    }

    @Test func aFleetArrivalCannotChangeAnAlreadyMeasuredRow() {
        var available = MentionDisplaySnapshot()
        let snapshots = TranscriptMentionSnapshots(capture: { available })
        let entry = AlfonChatEntry.sent(SentMessage(text: "Ask @ALF before sending the release notes."))
        let original = snapshots.snapshot(for: entry, width: 320)
        #expect(MentionDraft.chips(in: attributed("Ask @ALF", snapshot: original)).isEmpty)
        available = Self.snapshot
        #expect(snapshots.snapshot(for: entry, width: 320) == original)
        let remeasured = snapshots.snapshot(for: entry, width: 390)
        #expect(MentionDraft.chips(in: attributed("Ask @ALF", snapshot: remeasured)).count == 1)
        #expect(MentionDraft.chips(in: attributed("Ask @ALF", snapshot: original)).isEmpty)
    }

    @Test func sentAndReplyRowsDrawAtTheirPreinsertionHeightAtTwoWidths() throws {
        let reply = try #require(AgentTranscriptDecoder.decode(["messages": [[
            "ordinal": 1, "role": "assistant", "messageId": "msg-mention-height",
            "text": "I asked @ALF to check the notes with @SUBC. The unknown @other remains words.",
            "createdAtMs": 1_770_000_000_000,
        ]]]).messages.first)
        let entries: [AlfonChatEntry] = [
            .sent(SentMessage(text: "Can @ALF check these notes with @SUBC before the next release?")),
            .turn(reply),
        ]
        for width: CGFloat in [290, 390] {
            for entry in entries {
                let promised = MentionDisplay.$snapshot.withValue(Self.snapshot) {
                    TranscriptRowView.height(entry: entry, width: width)
                }
                let row = TranscriptRowView()
                row.mentionSnapshot = Self.snapshot
                row.render(entry: entry) { _ in }
                row.frame = CGRect(x: 0, y: 0, width: width, height: promised)
                row.layoutIfNeeded()
                row.layoutIfNeeded()
                let drawn = row.systemLayoutSizeFitting(
                    CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                let chips = MentionRenderTests.descendants(row).compactMap { $0 as? UITextView }
                    .flatMap { MentionDraft.chips(in: $0.attributedText) }
                #expect(chips.map(\.name) == ["ALF", "SUBC"])
                #expect(abs(drawn - promised) < 0.5, "row at \(width): measured \(promised), drawn \(drawn)")
            }
        }
    }

    @Test func spokenBubblesKeepTheMeasuredMentionSnapshotForTheirMark() {
        let snapshot = MentionDisplaySnapshot(items: [
            .init(target: .agent("ALF", detail: "", creature: UIImage(systemName: "circle.fill")), agentID: "agent_alf"),
        ])
        for width: CGFloat in [290, 390] {
            for count in 1...8 {
                let text = String(repeating: "word ", count: count) + "@ALF"
                let bubble = UserMessageBubbleView()
                let promised = MentionDisplay.$snapshot.withValue(snapshot) {
                    bubble.render(text: text, spoken: true)
                    return UserMessageBubbleView.height(for: text, width: width, spoken: true)
                }
                let drawn = MentionDisplay.$snapshot.withValue(MentionDisplaySnapshot()) {
                    bubble.frame = CGRect(x: 0, y: 0, width: width, height: promised)
                    bubble.layoutIfNeeded()
                    bubble.layoutIfNeeded()
                    return bubble.systemLayoutSizeFitting(
                        CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
                }
                #expect(abs(drawn - promised) < 0.5,
                    "spoken mention at \(width), \(count) words: measured \(promised), drawn \(drawn)")
            }
        }
    }

    @Test func richProseMeasuresChipsAndKeepsThemWhenAppearanceChanges() async throws {
        let node = try #require(RichJSON.parse(#"{"m":"p","k":[{"t":"Ask @ALF and @unknown."}]}"#))
        let section = try #require(await MentionDisplay.$snapshot.withValue(Self.snapshot) {
            await RichProseBuilder.section(
                nodes: [node],
                width: 290, citationBase: 1, measure: { _ in nil })
        })
        guard case let .text(text) = try #require(section.parts.first) else { Issue.record("missing prose"); return }
        #expect(MentionDraft.chips(in: text.string).map(\.name) == ["ALF"])
        let restrung = try #require(MentionDisplay.$snapshot.withValue(MentionDisplaySnapshot()) {
            RichProseBuilder.restring(text)
        })
        #expect(MentionDraft.chips(in: restrung).map(\.name) == ["ALF"])
        #expect(restrung.string.contains("@unknown"))
        #expect(ceil(RichProseScratch.measure(restrung, width: 290)) == text.height)
    }
}

extension MentionDisplayTests {
    /// Chips drawn in every text view under `view`.
    static func chipCount(in view: UIView) -> Int {
        MentionRenderTests.descendants(view).compactMap { $0 as? UITextView }
            .reduce(0) { $0 + MentionDraft.chips(in: $1.attributedText).count }
    }

    private struct Client: ManagementClient {
        let reply: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { reply }
    }

    private struct Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    private func directory(_ creatures: [String: UIImage] = [:]) -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_alf", name: "ALF", harness: "opencode", session: "ses_alf", creature: creatures["ALF"]),
            .init(agentID: "agent_subc", name: "SUBC", harness: "opencode", session: "ses_subc", creature: creatures["SUBC"]),
            .init(agentID: "agent_occi", name: "OCCI", harness: "opencode", session: "ses_occi", creature: creatures["OCCI"]),
        ])
        return directory
    }

    @Test func roomMembersUseRegistryNamesAndTheSnapshotPersonName() async throws {
        let oldName = MentionDisplay.personName
        MentionDisplay.personName = nil
        defer { MentionDisplay.personName = oldName }
        let creatures = directory()
        #expect(MentionDisplaySnapshot.fleet(directory: creatures).item(named: "Robin") == nil)
        let model = RoomsViewModel(clients: [Client(reply: try MentionRenderTests.roomReply())], creatures: creatures)
        await model.openRoom("rm_mentions")
        let members = model.displayedMentions
        #expect(members.item(named: "alf")?.agentID == "agent_alf")
        #expect(members.item(named: "Robin")?.target.kind == .person)
        #expect(members.item(named: "all")?.target.kind == .everyone)
        #expect(members.item(named: "OCCI") == nil, "a nonmember must not imply a room wake")
        #expect(MentionDisplaySnapshot.fleet(directory: creatures).item(named: "Robin")?.target.kind == .person)
        let text = attributed("@alf @Robin @all @OCCI", snapshot: members)
        #expect(MentionDraft.chips(in: text).map(\.name) == ["ALF", "Robin", "all"])
        #expect(text.string.hasSuffix("@OCCI"))
    }

    @Test func exportsChatAndRoomInLightAndDark() async throws {
        let fleet = try await MentionRenderTests.fleet()
        let creatures = directory(fleet.creatures)
        let snapshot = MentionDisplaySnapshot.fleet(directory: creatures, personName: "Robin")
        for (appearance, style) in MentionRenderTests.styles {
            try await MentionDisplay.$snapshot.withValue(snapshot) {
                let session = "ses_draw_mentions_\(appearance)"
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let chat = AlfonChatViewController(
                    agentLabel: "ALF", session: session, sender: Sender(),
                    client: MentionRenderTests.chat([
                        ("user", "Can you check with @ALF whether the notes are ready, and ask @SUBC too?"),
                        ("assistant", "@ALF has the notes. I'll ask @SUBC to check the last two pages before we send them."),
                    ], other: try CommandHost(previews: [])), harness: "opencode2", levelWiring: .fixture(), computerName: "studio",
                    store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
                    copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
                    isForeground: { true }, sessionRoute: .occipital)
                let window = try MentionRenderTests.window(style: style)
                window.rootViewController = chat
                window.makeKeyAndVisible()
                // Lay out at the final width before the first await. Rows are
                // measured when the chat arrives, in a task that inherits this test's
                // mention snapshot. A later width change would re-measure them
                // in a layout pass outside it, where the shared fleet
                // directory supplies no agents and every chip drops.
                window.layoutIfNeeded()
                defer {
                    chat.invalidateSessionRoute()
                    window.isHidden = true
                    window.rootViewController = nil
                    ChatCompositionCache.shared.removeComposition(for: session)
                }
                // The chat arrives by itself; wait for its rows rather
                // than a fixed time, which a loaded machine can outlast.
                #expect(await eventually { Self.chipCount(in: chat.view) == 4 },
                        "the two rows should draw four chips, saw \(Self.chipCount(in: chat.view))")
                try await export(window, name: "chat-\(appearance)")
            }

            var reply = try #require(JSONSerialization.jsonObject(with: MentionRenderTests.roomReply()) as? [String: Any])
            var events = try #require(reply["events"] as? [[String: Any]])
            events[0]["body"] = ["text": "@ALF the notes are ready. @Robin, can you check the last two pages? @all"]
            reply["events"] = events
            let model = RoomsViewModel(clients: [Client(reply: try JSONSerialization.data(withJSONObject: reply))], creatures: creatures)
            let window = try MentionRenderTests.window(style: style)
            let host = UINavigationController(rootViewController: RoomScreenController(model: model, roomId: "rm_mentions"))
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            #expect(await eventually { Self.chipCount(in: host.view) == 3 },
                    "the room post should draw three chips, saw \(Self.chipCount(in: host.view))")
            try await export(window, name: "room-\(appearance)")
        }
    }

    private func export(_ window: UIWindow, name: String) async throws {
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try #require(image.pngData())
        #expect(data.count > 20_000)
        let folder = URL(fileURLWithPath: "/private/tmp/mention-draw-renders", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
