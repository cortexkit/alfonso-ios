import AvatarKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Conversation renders exported as PNGs.
///
/// Each view is realised in a window the way a row draws it, snapshotted, and
/// written beside a JSON file of the realised frames. The frames let a pixel
/// probe check the image against what the views report, which catches a
/// snapshot that looks right for the wrong reason.
@MainActor
struct ChatRowRenderExportTests {

    /// Keeps the realised hierarchy alive while it is snapshotted.
    private static var window: UIWindow?

    private func realise(_ view: UIView, width: CGFloat, height: CGFloat) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            fatalError("no window scene: a realised hierarchy cannot be inspected without one")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 600))
        let controller = UIViewController()
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        Self.window = window
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        view.layoutIfNeeded()
    }

    /// Snapshots a view over white and writes it next to its frame data.
    ///
    /// Written to the sandbox temp directory, which lives on the host disk, and
    /// also offered at /tmp for anything looking there; both paths are printed
    /// so the run's log says where the renders went.
    private func export(
        _ view: UIView, name: String, frames: [String: Any]
    ) throws {
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        let data = renderer.pngData { context in
            UIColor.white.setFill()
            context.fill(view.bounds)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }

        let json = try JSONSerialization.data(
            withJSONObject: frames, options: [.prettyPrinted, .sortedKeys])

        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfonso-row-renders", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sandbox, withIntermediateDirectories: true)
        try data.write(to: sandbox.appendingPathComponent("\(name).png"))
        try json.write(to: sandbox.appendingPathComponent("\(name).json"))
        print("render export: \(sandbox.appendingPathComponent("\(name).png").path)")

        let tmp = URL(fileURLWithPath: "/tmp/alfonso-row-renders", isDirectory: true)
        if (try? FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)) != nil {
            try? data.write(to: tmp.appendingPathComponent("\(name).png"))
            try? json.write(to: tmp.appendingPathComponent("\(name).json"))
            print("render export: \(tmp.appendingPathComponent("\(name).png").path)")
        }
    }

    private func rect(_ rect: CGRect) -> [String: Any] {
        ["x": rect.minX, "y": rect.minY, "w": rect.width, "h": rect.height]
    }

    /// A subview's frame in the snapshotted view's space, which is the space
    /// the exported pixels live in.
    private func rect(of subview: UIView, in ancestor: UIView) -> [String: Any] {
        rect(subview.convert(subview.bounds, to: ancestor))
    }

    private func frame(of subview: UIView, in ancestor: UIView) -> CGRect {
        subview.convert(subview.bounds, to: ancestor)
    }

    private func subviews<T: UIView>(of type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in
            let match = (subview as? T).map { [$0] } ?? []
            return match + subviews(of: type, in: subview)
        }
    }

    private func previewData(size: CGSize, color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.withAlphaComponent(0.55).setFill()
            context.fill(CGRect(
                x: size.width * 0.4, y: 0,
                width: size.width * 0.2, height: size.height))
        }
    }

    private func attachmentViews(in row: UIView) -> [UIImageView] {
        subviews(of: UIImageView.self, in: row).filter {
            $0.accessibilityIdentifier == "message-attachment-preview"
        }
    }

    private func realisedHeight(of row: UIView, width: CGFloat) -> CGFloat {
        row.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
    }

    private func chatTextComposer(in page: UIView, leadingControl: Bool = true) -> (ScreenComposerContainer, ComposerTextField) {
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        let bar = ScreenComposerContainer(field: field)
        bar.usesChatTextWidth = true
        page.addSubview(bar)
        bar.setChrome(attachOffered: leadingControl, attachEnabled: leadingControl,
                      attachmentSources: ComposerAttachmentSources(acceptedMimeTypes: []),
                      hasSendControl: true, isSending: false, attachments: [])
        UIView.performWithoutAnimation {
            bar.setLayout(editing: true, stacked: false, hasSendControl: true, hasAttachments: false)
        }
        bar.frame = CGRect(x: 0, y: page.bounds.height - 230, width: page.bounds.width, height: 230)
        bar.layoutIfNeeded()
        return (bar, field)
    }

    private func chatTextRow(_ entry: AlfonChatEntry, y: CGFloat = 0, in page: UIView) -> TranscriptRowView {
        let row = TranscriptRowView()
        let width = page.bounds.width
        row.frame = CGRect(x: 0, y: y, width: width, height: TranscriptRowView.height(entry: entry, width: width))
        page.addSubview(row)
        row.render(entry: entry) { _ in }
        row.layoutIfNeeded()
        row.layoutIfNeeded()
        return row
    }

    @Test func plainSentTextKeepsTheFieldsLineBreaks() throws {
        let word = "keep "
        let widths: [CGFloat] = [402, 874, 408, 748]
        for width in widths {
            for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
                let page = UIView()
                page.traitOverrides.preferredContentSizeCategory = category
                realise(page, width: width, height: 500)
                let (bar, field) = chatTextComposer(in: page)
                // Seed the one-, three- and eight-line samples using the number
                // of repeated words that the field actually fits in a line.
                field.text = String(repeating: word, count: 160)
                bar.setTextHeight(field.heightThatFits(width: field.bounds.width))
                bar.layoutIfNeeded()
                let firstWrap = try #require(SendMorph.lines(of: field)?.starts.dropFirst().first)
                let wordsPerLine = firstWrap / word.utf16.count
                let samples: [(String, Int?)] = [
                    ("On it.", 1),
                    (String(repeating: word, count: wordsPerLine).trimmingCharacters(in: .whitespaces), 1),
                    (String(repeating: "electroencephalographically", count: 8), nil),
                    ("Next read https://example.com/notes/on/layout/with/quite/a/long/path?keep=every-word before sending.", nil),
                    (String(repeating: "🧑🏽‍💻 🇹🇷 🥾 👨‍👩‍👧‍👦 Ready ", count: 7), nil),
                    (String(repeating: "İstanbul ışığında küçük bir yürüyüşe çıkalım mı? ", count: 5), nil),
                    (String(repeating: "春が来たら、川沿いを散歩しながら新しい花を探しましょう。", count: 5), nil),
                    (String(repeating: word, count: wordsPerLine * 2 + wordsPerLine / 2), 3),
                    (String(repeating: word, count: wordsPerLine * 7 + wordsPerLine / 2), 8),
                ]
                for (text, expectedLines) in samples {
                    field.text = text.trimmingCharacters(in: .whitespaces)
                    bar.setTextHeight(field.heightThatFits(width: field.bounds.width))
                    bar.layoutIfNeeded()
                    let row = chatTextRow(.sent(SentMessage(text: field.text, attachments: [])), in: page)
                    defer { row.removeFromSuperview() }
                    let bubble = try #require(row.sendMorphBubble)
                    let bubbleText = try #require(bubble.sendMorphTextView as? UITextView)
                    let drawnFont = bubbleText.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                    let context = "\(width) pt, \(category.rawValue), \(text.prefix(28))"
                    #expect(drawnFont?.pointSize == field.font?.pointSize, "\(context)")
                    // Some glyphs use an installed fallback font rather than
                    // the nominal field font. A Latin sample tests that font.
                    if text == "On it." { #expect(drawnFont == field.font, "\(context)") }
                    let fieldLines = try #require(SendMorph.lines(of: field)?.starts)
                    if let expectedLines { #expect(fieldLines.count == expectedLines, "\(context)") }
                    #expect(bubble.sendMorphLines()?.starts == fieldLines, "\(context)")
                    if fieldLines.count > 1, expectedLines != nil {
                        #expect(abs(bubbleText.bounds.width - field.bounds.width) < 0.1, "\(context)")
                    }
                }
            }
        }
    }

    static let threeLineChatDraft = "Walk past the bakery and keep going until you see the garden. Wait by the gate."

    @Test func exportsChatTextForReview() async throws {
        guard let folder = try TestRenders.folder("text") else { return }
        let screens: [(String, CGFloat, CGFloat, UIContentSizeCategory)] = [
            ("phone-default", 402, 874, .large),
            ("phone-largest", 402, 874, .accessibilityExtraExtraExtraLarge),
            ("ipad-landscape-column", 748, 820, .large),
        ]
        for (name, width, height, category) in screens {
            let page = UIView()
            page.traitOverrides.userInterfaceStyle = .light
            page.traitOverrides.preferredContentSizeCategory = category
            page.backgroundColor = AgentPagePalette.UIColors.paper
            realise(page, width: width, height: height)
            let reply = "The garden is open until sunset. Bring water if you plan to stay, and leave the gate as you found it."
            let replyRow = chatTextRow(.turn(AgentTranscriptMessage(ordinal: 1, role: "assistant", text: reply,
                blockSummaries: [], files: [], createdAtMs: nil)), y: 80, in: page)
            let draft = width == 402 ? Self.threeLineChatDraft : [String](repeating: Self.threeLineChatDraft, count: 3).joined(separator: " ")
            let sentRow = chatTextRow(.sent(SentMessage(text: draft, attachments: [])), y: replyRow.frame.maxY + 8, in: page)
            let (bar, field) = chatTextComposer(in: page)
            field.text = draft
            bar.setTextHeight(field.heightThatFits(width: field.bounds.width))
            bar.frame = CGRect(x: 0, y: height - bar.requiredHeight, width: width, height: bar.requiredHeight)
            bar.layoutIfNeeded()
            for (suffix, view) in [("", page), ("-reply", replyRow), ("-sent", sentRow)] {
                let picture = UIGraphicsImageRenderer(bounds: view.bounds).pngData { _ in
                    view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
                }
                try picture.write(to: folder.appendingPathComponent(name + suffix + ".png"))
            }
            let bubble = try #require(sentRow.sendMorphBubble)
            print("Chat text \(name): field \(field.bounds.width) pt \(SendMorph.lines(of: field)?.starts ?? []); "
                + "bubble \(bubble.sendMorphTextView.bounds.width) pt \(bubble.sendMorphLines()?.starts ?? [])")
        }
        try await ComponentSamples.withRichMetrics {
            let image = try await ComponentReview.reply()
            let data = try #require(image.pngData())
            try data.write(to: folder.appendingPathComponent("rich-reply.png"))
        }
    }

    @Test func exportsARenderOfTheChipFlow() throws {
        let names = ["bash", "read", "grep", "apply_patch", "web_search", "edit"]
        let flow = ToolChipFlowView()
        flow.configure(names: names, calls: [], onSelect: nil)
        let width: CGFloat = 200
        let height = flow.height(for: width)
        realise(flow, width: width, height: height)

        try export(flow, name: "tool-chip-flow", frames: [
            "view": rect(flow.bounds),
            "chips": flow.chips.map { chip in
                var entry = rect(of: chip, in: flow)
                entry["name"] = chip.name
                return entry
            },
        ])
    }

    /// A table at both widths, exported so the drawing can be looked at.
    ///
    /// Its arithmetic is fenced elsewhere; what a picture adds is the part no
    /// assertion reaches — whether the columns read as a table. Two cases,
    /// because the layout genuinely differs: one that fits sits at the text
    /// margins, and one that does not bleeds past them and scrolls.
    @Test func exportsARenderOfMarkdownTables() throws {
        func exportTable(_ text: String, name: String, width: CGFloat) throws {
            let body = AgentTurnBodyView()
            body.render(text: text)
            let height = body.height(for: width)
            realise(body, width: width, height: height)

            let tables = subviews(of: AgentTableBlockScrollView.self, in: body)
            let table = try #require(tables.first, "no table was rendered for \(name)")

            try export(body, name: name, frames: [
                "view": rect(body.bounds),
                "table": rect(of: table, in: body),
                // The drawn width, taken from the table's own intrinsic size:
                // the scroller is private, and a picture is worth nothing if
                // the number beside it came from somewhere else.
                "tableContentWidth": table.intrinsicContentSize.width,
                "bleeds": table.intrinsicContentSize.width > width,
            ])

            #expect(abs(realisedHeight(of: body, width: width) - height) <= 0.5, """
                \(name) measured \(height)pt but realises \
                \(realisedHeight(of: body, width: width))pt — rows would overlap
                """)
        }

        try exportTable("""
            Here is what the sweep found:

            | Surface | Rows | Verdict |
            | :--- | ---: | :--- |
            | status line | 1,294 | **coarse** |
            | board fold | 62 | strict |
            | the phone | 0 | `renders` |

            Nothing else changed.
            """, name: "markdown-table-narrow", width: 360)

        try exportTable("""
            | Operation | Calls | Share | No-op | Owner | Verdict |
            | :--- | ---: | ---: | ---: | :--- | :--- |
            | session.display_read | 81,790 | 36.7% | 96.3% | the phone | **poll** |
            | session.transcript_page | 45,949 | 20.6% | 90.1% | the phone | poll |
            | board.state | 37,832 | 17.0% | n/a | desktop | read |
            """, name: "markdown-table-wide", width: 300)
    }

    @Test func exportsARenderOfTheAgentBody() throws {
        let body = AgentTurnBodyView()
        body.render(text: """
            The `gate` is green after the fix.

            ```
            cargo test -p alfonso          ok      41s
            ./scripts/mutation-check.sh    ok      128s
            ```

            Both mutants were killed by their own tests.
            """)
        let width: CGFloat = 340
        let height = body.height(for: width)
        realise(body, width: width, height: height)

        var codeBlocks: [[String: Any]] = []
        func collect(from view: UIView) {
            for subview in view.subviews {
                if let block = subview as? AgentCodeBlockScrollView {
                    let scroller = block.subviews.compactMap { $0 as? UIScrollView }.first
                    var entry = rect(of: block, in: body)
                    entry["contentWidth"] = scroller?.contentSize.width ?? 0
                    entry["viewportWidth"] = scroller?.bounds.width ?? 0
                    codeBlocks.append(entry)
                }
                collect(from: subview)
            }
        }
        collect(from: body)

        try export(body, name: "agent-body", frames: [
            "view": rect(body.bounds),
            "codeBlocks": codeBlocks,
        ])
    }

    @Test func exportsARenderOfTheUserBubble() throws {
        let bubble = UserMessageBubbleView()
        bubble.render(text: "Run the gate and send me the numbers.")
        let width: CGFloat = 340
        let height = bubble.height(for: width)
        realise(bubble, width: width, height: height)

        let inner = bubble.subviews.first {
            $0.layer.cornerRadius == UserMessageBubbleView.cornerRadius
        }
        try export(bubble, name: "user-bubble", frames: [
            "view": rect(bubble.bounds),
            "bubble": inner.map { rect(of: $0, in: bubble) } ?? rect(.zero),
        ])
    }

    @Test func exportsARenderOfTheAttachmentTray() throws {
        let pngBytes = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let tray = AttachmentTrayView()
        tray.configure(attachments: [
            StagedComposerAttachment(attachment: MessageAttachment(
                mime: "image/png", filename: "screenshot.png", data: pngBytes)),
            StagedComposerAttachment(attachment: MessageAttachment(
                mime: "text/plain", filename: "release-notes.txt",
                data: Data("notes".utf8))),
        ])
        let width: CGFloat = 340
        let height = tray.height(for: width)
        realise(tray, width: width, height: height)

        try export(tray, name: "attachment-tray", frames: [
            "view": rect(tray.bounds),
            "chips": tray.chips.map { chip in
                var entry = rect(of: chip, in: tray)
                entry["filename"] = chip.filename
                entry["hasThumbnail"] = chip.showsImageThumbnail
                return entry
            },
        ])
    }

    /// A lone photograph leads its caption, keeps its aspect, and agrees with
    /// the height promised before the row entered the transcript.
    @Test func exportsOneAttachmentAboveItsCaption() throws {
        let preview = previewData(
            size: CGSize(width: 320, height: 180), color: .systemIndigo)
        var message = AgentTranscriptMessage(
            ordinal: 21, role: "user", text: "1",
            blockSummaries: [],
            files: [AgentMessageFile(
                mime: "image/png", filename: "subject.png", byteCount: preview.count)],
            createdAtMs: 1_770_000_000_000)
        message.localPreviews = [preview]
        let entry = AlfonChatEntry.turn(message)
        let width: CGFloat = 390
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let cell = TranscriptRowCell(
            frame: CGRect(x: 0, y: 0, width: width, height: promised))
        cell.render(entry: entry) { _ in }
        realise(cell, width: width, height: promised)
        let row = cell.contentView

        let imageView = try #require(attachmentViews(in: row).first)
        let bubble = try #require(subviews(of: UserMessageBubbleView.self, in: row).first)
        let imageFrame = frame(of: imageView, in: row)
        let bubbleFrame = frame(of: bubble, in: row)

        #expect(abs(max(imageFrame.width, imageFrame.height) - 180) <= 0.5)
        #expect(abs(imageFrame.width / imageFrame.height - 320.0 / 180.0) < 0.02)
        #expect(imageView.contentMode == .scaleAspectFit)
        #expect(imageView.layer.cornerRadius == UserMessageBubbleView.cornerRadius)
        #expect(abs(imageFrame.maxX - (width - TranscriptRowView.horizontalPadding)) <= 0.5)
        #expect(imageFrame.maxY < bubbleFrame.minY, "the caption was drawn above its image")

        try export(row, name: "message-one-attachment", frames: [
            "view": rect(row.bounds),
            "preview": rect(imageFrame),
            "caption": rect(bubbleFrame),
            "promisedHeight": promised,
        ])

        message.text = ""
        let imageOnlyEntry = AlfonChatEntry.turn(message)
        let imageOnlyHeight = TranscriptRowView.height(entry: imageOnlyEntry, width: width)
        let imageOnlyCell = TranscriptRowCell(
            frame: CGRect(x: 0, y: 0, width: width, height: imageOnlyHeight))
        imageOnlyCell.render(entry: imageOnlyEntry) { _ in }
        imageOnlyCell.layoutIfNeeded()
        imageOnlyCell.layoutIfNeeded()
        #expect(subviews(
            of: UserMessageBubbleView.self, in: imageOnlyCell.contentView
        ).isEmpty, "a wordless attachment drew an empty message bubble")
        #expect(abs(realisedHeight(
            of: imageOnlyCell.contentView, width: width
        ) - imageOnlyHeight) <= 0.5, """
            a wordless attachment row draws taller than its promised height
            """)
    }

    /// Several photographs become one trailing row of square, centre-cropped
    /// tiles instead of three full-width rows.
    @Test func exportsThreeAttachmentsAboveTheirCaption() throws {
        let previews = [
            previewData(size: CGSize(width: 180, height: 300), color: .systemRed),
            previewData(size: CGSize(width: 320, height: 180), color: .systemGreen),
            previewData(size: CGSize(width: 220, height: 220), color: .systemBlue),
        ]
        let message = SentMessage(
            text: "3",
            attachments: previews.enumerated().map { index, preview in
                SentAttachment(
                    filename: "reference-\(index + 1).png", mime: "image/png",
                    encodedByteCount: preview.count, thumbnail: preview)
            })
        let entry = AlfonChatEntry.sent(message)
        let width: CGFloat = 390
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let cell = TranscriptRowCell(
            frame: CGRect(x: 0, y: 0, width: width, height: promised))
        cell.render(entry: entry) { _ in }
        realise(cell, width: width, height: promised)
        let row = cell.contentView

        let imageViews = attachmentViews(in: row)
        let imageFrames = imageViews.map { frame(of: $0, in: row) }
        let bubble = try #require(subviews(of: UserMessageBubbleView.self, in: row).first)
        let bubbleFrame = frame(of: bubble, in: row)

        #expect(imageFrames.count == 3)
        #expect(imageFrames.allSatisfy {
            abs($0.width - 90) <= 0.5 && abs($0.height - 90) <= 0.5
        })
        #expect(imageViews.allSatisfy { $0.contentMode == .scaleAspectFill })
        #expect(imageFrames.dropFirst().allSatisfy {
            abs($0.minY - (imageFrames.first?.minY ?? 0)) <= 0.5
        })
        #expect(abs((imageFrames.last?.maxX ?? 0)
                    - (width - TranscriptRowView.horizontalPadding)) <= 0.5)
        #expect((imageFrames.map(\.maxY).max() ?? 0) < bubbleFrame.minY, """
            the caption was drawn above the attachment tiles
            """)

        try export(row, name: "message-three-attachments", frames: [
            "view": rect(row.bounds),
            "previews": imageFrames.map(rect),
            "caption": rect(bubbleFrame),
            "promisedHeight": promised,
        ])

        let imageOnly = SentMessage(text: "", attachments: message.attachments)
        let imageOnlyEntry = AlfonChatEntry.sent(imageOnly)
        let imageOnlyHeight = TranscriptRowView.height(entry: imageOnlyEntry, width: width)
        let imageOnlyCell = TranscriptRowCell(
            frame: CGRect(x: 0, y: 0, width: width, height: imageOnlyHeight))
        imageOnlyCell.render(entry: imageOnlyEntry) { _ in }
        imageOnlyCell.layoutIfNeeded()
        imageOnlyCell.layoutIfNeeded()
        #expect(abs(realisedHeight(
            of: imageOnlyCell.contentView, width: width
        ) - imageOnlyHeight) <= 0.5, """
            a wordless tiled attachment row draws taller than its promised height
            """)
    }
}


extension ChatRowRenderExportTests {
    @Test func exportsNeutralAndHappyCreatures() async throws {
        let avatar = ResolvedAgentAvatar(
            agentId: "agent-export",
            fingerprint: "fingerprint-export",
            genome: String(
                repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
            type: classicAvatarType,
            version: 2)
        let size = CGSize(width: 160, height: 160)

        for mood in [Mood.neutral, .happy] {
            // A creature that isn't cached yet is drawn off the main thread and
            // reaches the view later. Drawing it first means `configure` finds
            // it in the cache, so the view holds the image when it is exported.
            await AvatarRenderer.shared.prepare([
                AvatarRenderer.Request(avatar: avatar, size: size, scale: 3, mood: mood),
            ])
            let imageView = AgentAvatarImageView()
            imageView.configure(
                avatar: avatar, size: size, scale: 3, mood: mood,
                renderer: .shared)
            realise(imageView, width: size.width, height: size.height)
            #expect(imageView.image != nil)
            try export(
                imageView,
                name: "avatar-\(mood.rawValue)",
                frames: ["view": rect(imageView.bounds)])
        }
    }

}

extension ChatRowRenderExportTests {
    /// The rows that the chat's fold makes of `messages` at a level.
    static func rows(of messages: [AgentTranscriptMessage], values: ChatLevelsTable.Values) -> [AlfonChatEntry] {
        let entries = ChatListSample.entries(messages).compactMap { ChatListEntry($0.raw) }
        var fold = ChatListFold()
        return fold.update(ChatListShown(entries), changedFrom: 0, chat: nil,
                           input: .init(table: ChatLevelWiring.fixtureTable, values: values)).rows
    }

    /// A row's height is known before the row is there. Whatever a level
    /// leaves out, each row is as high as it was said to be.
    @Test func filteredRowPromisedHeightMatchesItsDrawnHeightForEveryCombination() throws {
        let turns = [
            AgentTranscriptMessage(
                ordinal: 1,
                role: "user",
                text: "Reader words.\n<system-reminder>machine context</system-reminder>",
                blockSummaries: []),
            AgentTranscriptMessage(
                ordinal: 2,
                role: "assistant",
                text: "Assistant prose that wraps onto more than one line at phone width.",
                blockSummaries: ["bash"],
                toolCalls: [AgentToolCall(
                    name: "bash",
                    argumentsJSON: "{}",
                    argumentsTruncated: false,
                    outputBytes: nil,
                    index: 0)]),
            AgentTranscriptMessage(
                ordinal: 3,
                role: "user",
                text: "<system-reminder>machine context only</system-reminder>",
                blockSummaries: []),
        ]
        let width: CGFloat = 320

        for mask in stride(from: 0, to: 16, by: 2) {
            let values = ChatTranscriptFixture.values(
                thinking: mask & 2 != 0, calls: mask & 4 != 0, arrivals: mask & 8 != 0)
            let entries = Self.rows(of: turns, values: values)

            let layout = TranscriptExactFlowLayout()
            layout.estimatedItemSize = .zero
            let collection = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
            let controller = TranscriptCollectionController()
            collection.delegate = controller
            controller.install(on: collection)
            realise(collection, width: width, height: 600)
            let mountedWindow = Self.window
            defer { mountedWindow?.isHidden = true; Self.window?.isHidden = true }
            controller.update(entries: entries,
                version: ChatDrawVersion(number: turns.count * 1_000),
                topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
            collection.layoutIfNeeded()

            var measuredCalls = 0
            for (index, entry) in entries.enumerated() {
                let promised = TranscriptRowView.height(entry: entry, width: width)
                if case .fold(let row) = entry {
                    // Fold lines take their height from the collection's exact layout;
                    // an unattached cell's compressed fitting size is not their drawn size.
                    let cell = try #require(collection.cellForItem(at: IndexPath(item: index, section: 0)))
                    #expect(cell.bounds.height == promised, "preference mask \(mask), \(entry.id)")
                    guard row.style == .call else {
                        let words = ToolRowSamples.descendants(cell, UILabel.self).filter { !$0.isHidden && $0.text?.isEmpty == false }
                        #expect(words.allSatisfy { $0.convert($0.bounds, to: cell).maxY <= promised + 0.5 },
                                "preference mask \(mask) clipped the words of \(entry.id)")
                        continue
                    }
                    let line = try #require(ToolRowSamples.descendants(cell, ChatCallLineView.self).first)
                    let drawn = line.convert(line.bounds, to: cell.contentView)
                    let words = line.subviews.compactMap { $0 as? UILabel }.filter { !$0.isHidden }
                    try #require(!words.isEmpty)
                    #expect(drawn.height == promised, "preference mask \(mask) measured \(promised) but drew \(drawn.height)")
                    #expect(drawn.minY == 0 && drawn.maxY == cell.contentView.bounds.height)
                    #expect(words.allSatisfy { $0.bounds.height > 0 && $0.frame.maxY <= line.bounds.height },
                        "preference mask \(mask) clipped the folded call's visible words")
                    measuredCalls += 1
                    continue
                }
                let cell = TranscriptRowCell(
                    frame: CGRect(x: 0, y: 0, width: width, height: promised))
                cell.render(entry: entry) { _ in }
                realise(cell, width: width, height: promised)
                let drawn = ceil(realisedHeight(of: cell.contentView, width: width))

                #expect(drawn == promised, "preference mask \(mask) measured \(promised) but drew \(drawn)")
            }
            #expect(measuredCalls == (mask & 4 == 0 ? 0 : 1))
        }
    }
}


extension ChatRowRenderExportTests {
    /// A reasoning-only turn is measured before insertion at the collection's
    /// final width, and the realised row must consume that exact promise.
    @Test func exportsReasoningRowWithExactHeightAtMultipleWidths() throws {
        let message = AgentTranscriptMessage(
            ordinal: 81, role: "assistant", text: "", blockSummaries: [],
            reasoning: ["I should compare the cached boundary with the fresh host page before answering."])
        let entry = AlfonChatEntry.turn(message)

        for width: CGFloat in [240, 340] {
            let promised = TranscriptRowView.height(entry: entry, width: width)
            let cell = TranscriptRowCell(
                frame: CGRect(x: 0, y: 0, width: width, height: promised))
            cell.render(entry: entry) { _ in }
            realise(cell, width: width, height: promised)
            let drawn = ceil(realisedHeight(of: cell.contentView, width: width))

            #expect(drawn == promised, "reasoning row promised \(promised) but drew \(drawn) at \(width)pt")

            if width == 340 {
                let row = cell.contentView
                let reasoning = try #require(
                    subviews(of: ReasoningBodyView.self, in: row).first)
                let text = try #require(
                    subviews(of: SelectableMarkdownTextView.self, in: reasoning).first)
                let foreground = text.attributedText.attribute(
                    .foregroundColor, at: 0, effectiveRange: nil) as? UIColor
                // Subordination is carried entirely by type now that the panel and
                // heading are gone, so both halves of it are asserted: dimmer than
                // the reply's own colour, and smaller than the reply's own size.
                #expect(foreground == .secondaryLabel)
                let reasoningSize = try #require(
                    text.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                ).pointSize
                #expect(reasoningSize == 13)
                let reply = SelectableMarkdownTextView()
                reply.setMarkdown(
                    "reply", pointSize: AgentTurnBodyView.defaultProsePointSize,
                    lineSpacing: 3, blockSpacing: 8)
                let replySize = try #require(
                    reply.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
                ).pointSize
                #expect(reasoningSize < replySize)
                try export(row, name: "reasoning-row", frames: [
                    "view": rect(row.bounds),
                    "reasoning": rect(of: reasoning, in: row),
                    "promisedHeight": promised,
                ])
            }
        }
    }
}
