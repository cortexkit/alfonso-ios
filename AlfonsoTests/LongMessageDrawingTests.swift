import Testing
import UIKit
@testable import Alfonso

private final class LongMessageFixtureBundle: NSObject {}

@Suite(.serialized)
@MainActor
struct LongMessageDrawingTests {
    @Test(arguments: [CGFloat(374), 402, 438])
    func longUserBubbleDrawsThroughTheLastLine(width: CGFloat) async throws {
        try await checkLongMessage(agent: false, width: width)
    }

    @Test(arguments: [CGFloat(374), 402, 438])
    func longAgentReplyDrawsThroughTheLastLine(width: CGFloat) async throws {
        try await checkLongMessage(agent: true, width: width)
    }

    private func checkLongMessage(agent: Bool, width: CGFloat) async throws {
        // Invented harbour words exercise varied run lengths, headings, lists,
        // and inline code without depending on any real conversation's text.
        let url = try #require(Bundle(for: LongMessageFixtureBundle.self)
            .url(forResource: "long-message-invented", withExtension: "md"))
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(source.count == 27_194)
        #expect(source.split(separator: "\n", omittingEmptySubsequences: false).count == 239)
        let longRow = agent ? "e:passage:m2#0" : "s:m2"
        let entries: [ChatListSample] = [
            .passage("Inspect the harbour register before recording the next observation.", message: 1),
            agent ? .passage(source, message: 2) : .person(source, message: 2),
            .chat(isWorking: false, ["lastRun": ["runId": "invented-run", "state": "interrupted", "reason": "stopped"]]),
        ]
        for _ in 0..<100 where UIApplication.shared.connectedScenes.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let session = "alfonso:bg_\(UUID().uuidString)"
            let outbox = MessageOutbox(retryInterval: .seconds(3_600))
            let controller = AlfonChatViewController(
                agentLabel: "Harbour review", session: session, sender: ReadOnlyChatSender(),
                client: ChatListComputer(entries), harness: "broca", levelWiring: .fixture(),
                store: SentMessageStore(directory: directory.appendingPathComponent("sent")),
                outbox: outbox, copies: ChatListCopies(directory: directory.appendingPathComponent("chats")),
                isForeground: { true }, readOnly: true)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: scene.screen.bounds.height)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            defer {
                controller.beginAppearanceTransition(false, animated: false)
                controller.endAppearanceTransition()
                window.isHidden = true
                window.rootViewController = nil
                outbox.stop()
                ChatCompositionCache.shared.removeComposition(for: session)
                try? FileManager.default.removeItem(at: directory)
            }
            let scroll = try #require(views(TranscriptCollectionView.self, in: controller.view).first)
            var candidate: UITextView?
            for _ in 0..<500 {
                window.layoutIfNeeded()
                candidate = scroll.visibleCells.flatMap { views(UITextView.self, in: $0) }
                    .first { $0.attributedText.length > 20_000 }
                if candidate != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let first = try #require(candidate, "the worker's chat never appeared")
            // The view that is first shown stays. To lay the whole text out
            // again takes long enough to see.
            #if DEBUG
            var drawings = 0, reloaded: [Set<String>] = []
            controller.onTranscriptRedrawForTesting = { drawings += 1 }
            controller.collectionController?.didReloadTranscriptEntriesForTesting = { reloaded.append($0) }
            #endif
            try await Task.sleep(for: .milliseconds(400))
            window.layoutIfNeeded()
            let text = try #require(scroll.visibleCells.flatMap { views(UITextView.self, in: $0) }
                .first { $0.attributedText.length > 20_000 }, "the long message went away again")
            #expect(text === first, "the long text got another view after it was shown: \(drawings) drawings, reloaded \(reloaded)")
            let expectedWidth = agent ? width - TranscriptRowView.horizontalPadding * 2
                : ComposerMetrics.chatTextWidth(pageWidth: width)
            #expect(text.bounds.width == expectedWidth)
            // The invented text's numbered list starts at 7 and runs across a
            // blank line, so it counts 7 to 19 rather than restarting at 1.
            #expect(text.attributedText.length == 26_492)
            #expect(text.attributedText.string.split(separator: "\n", omittingEmptySubsequences: false).count == 169)
            #expect(text.bounds.height > 12_000)
            if agent {
                #expect(text is SelectableMarkdownTextView)
            } else {
                #expect(!views(UserMessageBubbleView.self, in: scroll).isEmpty)
            }

            // The first frame must already be at the newest content. Drawing
            // from the top first can conceal incomplete offscreen text layout.
            #expect(text.convert(text.bounds, to: window).minY < -10_000)
            try await Task.sleep(for: .milliseconds(100))
            var lastImage = try expectInk(in: text, scroll: scroll, window: window, style: style, position: "initial bottom")
            let newest = scroll.contentOffset.y
            scroll.sticksToBottom = false
            scroll.clearPreservedAnchor()
            for fraction: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                scroll.contentOffset.y = -scroll.adjustedContentInset.top
                    + (newest + scroll.adjustedContentInset.top) * fraction
                scroll.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                lastImage = try expectInk(in: text, scroll: scroll, window: window, style: style, position: "scroll \(fraction)")
            }

            // Pause only on request, so the simulator's accessibility inspector
            // and screenshot tool can capture the live worker transcript window.
            if width == 402 && ProcessInfo.processInfo.environment["ALFONSO_LONG_MESSAGE_CAPTURE"] == "1" {
                print("LONG_MESSAGE_CAPTURE \(agent ? "agent" : "user")-\(style == .light ? "light" : "dark")")
                try await Task.sleep(for: .seconds(15))
            }
            let end = text.endOfDocument
            let start = try #require(text.position(from: end, offset: -80))
            let range = try #require(text.textRange(from: start, to: end))
            let lines = text.selectionRects(for: range).filter { !$0.rect.isEmpty }
            #expect(!lines.isEmpty, "the last words have no laid-out lines")
            #expect((lines.last?.rect.maxY ?? 0) > text.bounds.height - 100)
            #expect(lines.allSatisfy { $0.rect.maxY <= text.bounds.height + 1 })
            let finalStart = try #require(text.position(from: end, offset: -1))
            let finalRange = try #require(text.textRange(from: finalStart, to: end))
            let finalRect = text.selectionRects(for: finalRange).first { !$0.rect.isEmpty }?.rect ?? .zero
            #expect(!finalRect.isEmpty, "the final character is not laid out")
            if !finalRect.isEmpty {
                // Sample the saved image, before geometry queries could repair
                // layout. A whole word is more reliable ink than punctuation.
                let lastWord = "station."
                #expect(text.attributedText.string.hasSuffix(lastWord))
                let wordStart = try #require(text.position(from: end, offset: -lastWord.utf16.count))
                let wordRange = try #require(text.textRange(from: wordStart, to: end))
                let wordRect = try #require(text.selectionRects(for: wordRange).last { !$0.rect.isEmpty }?.rect)
                let finalInk = text.convert(wordRect, to: window).insetBy(dx: 0, dy: 1)
                try #require(window.bounds.contains(finalInk), "the final word is not visible at the bottom")
                #expect(try inkPixels(lastImage, in: finalInk, style: style) > 10,
                    "the final word has a frame but was not drawn")
            }
            let manager = text.layoutManager
            let laidGlyphs = manager.glyphRange(for: text.textContainer)
            let laidCharacters = manager.characterRange(forGlyphRange: laidGlyphs, actualGlyphRange: nil)
            #expect(NSMaxRange(laidCharacters) == text.attributedText.length)

            // Fitting probes come after the pixel checks: forcing a complete
            // layout before taking the image could repair the very bug tested.
            let fitted = ceil(text.sizeThatFits(CGSize(width: expectedWidth, height: .greatestFiniteMagnitude)).height)
            // AgentProseCache rounds to whole points; Auto Layout can retain a
            // fractional display pixel inside the exactly measured row.
            #expect(fitted == ceil(text.bounds.height))
            let entry = try #require(controller.drawnRows.first { $0.id == longRow })
            let cell = try #require(scroll.visibleCells.first { views(UITextView.self, in: $0).contains(text) })
            #expect(cell.bounds.height == TranscriptRowView.height(entry: entry, width: width))
        }
    }

    private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        (root as? T).map { [$0] } ?? root.subviews.flatMap { views(type, in: $0) }
    }

    @discardableResult
    private func expectInk(in text: UITextView, scroll: UIScrollView, window: UIWindow,
                           style: UIUserInterfaceStyle, position: String) throws -> UIImage {
        let visible = text.convert(text.bounds, to: window)
            .intersection(scroll.convert(scroll.bounds, to: window)).intersection(window.bounds)
        try #require(!visible.isNull, "no part of the text is visible at \(position)")
        let region = CGRect(x: visible.minX + 16, y: visible.maxY - 140,
                            width: min(220, visible.width - 32), height: 100)
        try #require(visible.contains(region), "no text band visible at \(position)")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { context in
            window.layer.render(in: context.cgContext)
        }
        #expect(try inkPixels(image, in: region, style: style) > 200,
            "style \(style.rawValue), \(position): the bottom text band has no ink")
        return image
    }

    private func inkPixels(_ image: UIImage, in rect: CGRect, style: UIUserInterfaceStyle) throws -> Int {
        let cg = try #require(image.cgImage)
        let data = try #require(cg.dataProvider?.data)
        let bytes = [UInt8](data as Data)
        try #require(cg.bitsPerPixel == 32 && cg.bitsPerComponent == 8)
        var count = 0
        for y in Int(ceil(rect.minY))..<Int(floor(rect.maxY)) {
            for x in Int(ceil(rect.minX))..<Int(floor(rect.maxX)) {
                let offset = y * cg.bytesPerRow + x * 4
                let channels = bytes[offset..<(offset + 3)].map(Int.init)
                if style == .light ? channels.max()! < 150 && channels.min()! > 20 : channels.min()! > 160 {
                    count += 1
                }
            }
        }
        return count
    }
}
