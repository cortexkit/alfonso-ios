import Foundation
import PDFKit
import Testing
import UIKit
@testable import Alfonso

/// The full-screen attachment reader: what it shows for each kind of file and
/// each fetch state, and how the ask page opens it.
@MainActor
struct AskAttachmentReaderTests {
    private func payload(_ mime: String, _ title: String, _ data: Data) -> AskAttachmentPayload {
        AskAttachmentPayload(
            requestID: "ask_a", index: 0, artifactID: nil, title: title, mime: mime,
            byteCount: data.count, contentB64: data.base64EncodedString(), nextOffset: nil)
    }

    private func loaded(_ mime: String, _ title: String, _ text: String) -> AskAttachmentFetchState {
        .loaded(payload(mime, title, Data(text.utf8)))
    }

    /// Each kind of file is drawn its own way, and a file the phone can't
    /// draw says so instead of reaching a renderer.
    @Test func theReaderDrawsEachKindOfFile() throws {
        typealias Reading = DocumentReading
        #expect(Reading.of(loaded("text/markdown", "draft.md", "# Draft\n\nBody")) == .markdown("# Draft\n\nBody"))
        #expect(Reading.of(loaded("text/x-diff", "change.diff", "+a\n-b")) == .columnar("+a\n-b"))
        #expect(Reading.of(loaded("text/plain", "gate.log", "ok")) == .columnar("ok"))
        #expect(Reading.of(loaded("text/plain", "notes.txt", "a note")) == .plain("a note"))

        let png = try #require(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        } as Data?)
        #expect(Reading.of(.loaded(payload("image/png", "shot.png", png))) == .image(png))
        #expect(Reading.of(.loaded(payload("image/png", "shot.png", Data([1, 2, 3])))) == .undecodableImage)
        // 0xFF never appears in UTF-8, so these bytes can't be read as text.
        #expect(Reading.of(.loaded(payload("text/plain", "notes.txt", Data([0xFF, 0xFE, 0xFD])))) == .undecodableText)

        let blob = payload("application/octet-stream", "blob.bin", Data([0, 1]))
        #expect(Reading.of(.loaded(blob)) == .unknown(digest: AskDetailView.digestLine(blob)))
    }

    /// A PDF attachment opens in PDFKit's reader, rather than as a kind of
    /// file the phone can't show.
    @Test func aPDFAttachmentOpensInPDFKitRatherThanAsAnUnknownFile() async throws {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).pdfData { context in
            context.beginPage()
            ("Permissions" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 30)])
        }
        let reading = DocumentReading.of(.loaded(payload("application/pdf", "Permissions side by side.pdf", pdf)))
        let page = DocumentReaderPage(title: "Permissions side by side.pdf", mime: "application/pdf",
                                      digest: "application/pdf", noun: "attachment", reading: reading)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func pdfView(in view: UIView) -> PDFView? {
            (view as? PDFView) ?? view.subviews.lazy.compactMap { pdfView(in: $0) }.first
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while pdfView(in: page.view)?.document == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!UIKitComparison.visibleTexts(in: page.view).contains("This kind of file can't be shown here."))
        #expect(pdfView(in: page.view)?.document?.pageCount == 1)
    }

    /// A size that differs from what the view draws cuts off the last lines or leaves a blank end.
    @Test(arguments: [362, 100_000] as [CGFloat], [2_000, 40_000])
    func aTextGetsExactlyTheSizeItDraws(width: CGFloat, bytes: Int) {
        let text = Self.log(bytes: bytes)
        for (string, font) in [(text, UIFont.systemFont(ofSize: 17)), (text + "\n", .monospacedSystemFont(ofSize: 13, weight: .regular))] {
            let view = AskAttachmentTextView(text: string, font: font, color: .black)
            let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            view.frame = CGRect(origin: .zero, size: size)
            view.layoutIfNeeded()
            view.layoutManager.ensureLayout(for: view.textContainer)
            let drawn = view.layoutManager.usedRect(for: view.textContainer)
            #expect(abs(size.height - drawn.height) < 1 && abs(size.width - drawn.width) < 1, "\(size) \(drawn)")
            #expect(view.layoutManager.glyphRange(for: view.textContainer).length == view.layoutManager.numberOfGlyphs)
        }
    }

    /// Four times the text may take about four times the work, not sixteen. The processor time of this
    /// thread doesn't depend on what else the computer is doing.
    @Test func measuringALongTextGrowsWithItsLength() {
        func work(bytes: Int) -> UInt64 {
            let view = AskAttachmentTextView(text: Self.log(bytes: bytes), font: .systemFont(ofSize: 17), color: .black)
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = view.sizeThatFits(CGSize(width: 362, height: CGFloat.greatestFiniteMagnitude))
            return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
        }
        _ = work(bytes: 50_000)
        #expect(work(bytes: 400_000) < work(bytes: 100_000) * 9)
    }

    /// Mostly short lines with a long one now and then, as logs have.
    private static func log(bytes: Int) -> String {
        let lines = (0..<20).map { index in
            "2026-12-22T09:14:\(10 + index) INFO  build step \(index) finished, warnings=0"
                + (index % 10 == 9 ? String(repeating: " module=harbour/gauge", count: 8) : "")
        }.joined(separator: "\n") + "\n"
        return String(String(repeating: lines, count: bytes / lines.utf8.count + 1).prefix(bytes))
    }

    /// A measurement, not a check: prints how long the page takes to lay out a
    /// text attachment for the first time, which runs whole on the main thread.
    /// A `.txt` wraps at the page's width and a `.log` keeps its columns, so
    /// both are measured. It checks only that the page drew the whole text.
    /// It holds the main thread for as long as it measures, so it runs only
    /// when asked for.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_ATTACHMENT_LAYOUT_PROFILE"] == "1"),
          arguments: ["plain", "log"], [200_000, 1_000_000, 4_000_000, 20_000_000])
    func attachmentLayoutTimeBySize(kind: String, bytes: Int) throws {
        let text = Self.log(bytes: bytes)
        try #require(text.utf8.count == bytes)
        let title = kind == "log" ? "build.log" : "notes.txt"
        let reading = DocumentReading.of(loaded("text/plain", title, text))
        #expect(reading == (kind == "log" ? .columnar(text) : .plain(text)))
        let page = DocumentReaderPage(title: title, mime: "text/plain", digest: "text/plain", noun: "attachment",
                                      reading: reading)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        // Building the page's views comes first, so the time is the layout's.
        page.loadViewIfNeeded()
        let elapsed = ContinuousClock().measure {
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }
        func body(in view: UIView) -> AskAttachmentTextView? {
            (view as? AskAttachmentTextView) ?? view.subviews.lazy.compactMap { body(in: $0) }.first
        }
        let words = try #require(body(in: page.view))
        let scroll = try #require(words.superview as? UIScrollView)
        #expect(words.textStorage.length == text.utf16.count)
        #expect(scroll.contentSize.height > window.bounds.height && words.frame.height > window.bounds.height,
                "the page never laid out its text")
        let milliseconds = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
        print("ATTACHMENT_LAYOUT kind=\(kind) bytes=\(bytes) ms=\(String(format: "%.1f", milliseconds))")
    }

    /// Until the file arrives the reader waits; a failure offers another try
    /// and a refusal doesn't.
    @Test func theReaderSaysWhereTheFetchStands() {
        typealias Reading = DocumentReading
        #expect(Reading.of(nil) == .loading)
        #expect(Reading.of(.loading) == .loading)
        #expect(Reading.of(.failed(nil)) == .failed(nil))
        #expect(Reading.of(.failed("store_busy")) == .failed("store_busy"))
        #expect(Reading.of(.refused("artifact_unknown")) == .refused("artifact_unknown"))
        #expect(AskDetailView.isRefused(.refused("artifact_unknown")))
        #expect(!AskDetailView.isRefused(.failed(nil)))
        #expect(!AskDetailView.isRefused(nil))
    }

    @Test func transportFailureNamesTheKindButOffersNoDetails() throws {
        for (mime, title, kind) in [("image/png", "Photo", "picture"), ("application/zip", "Archive", "file"),
                                    ("text/html", "Report", "page")] {
            let item = OpenAskAttachment(ref: .inline(0), title: title, mime: mime, digest: mime)
            var retries = 0
            let message = AskAttachmentMessage(failed: item, failure: AskAttachmentFailure(code: nil, canRetry: true),
                                               computerName: nil, retry: { retries += 1 })
            let labels = message.subviews.compactMap { ($0 as? UILabel)?.text }
            #expect(labels == ["Couldn't load this \(kind)", "Didn't load."])
            let buttons = message.subviews.compactMap { $0 as? AskPageButton }
            #expect(buttons.map(\.accessibilityLabel) == ["Try again"])
            try #require(buttons.first).sendActions(for: .touchUpInside)
            #expect(retries == 1)
        }
    }

    // MARK: How the ask page opens the reader

    /// These rules live in the ask page's view body, which no unit test can
    /// run, so its source is read instead.
    private static let opensTheReader = #"openAttachment\(OpenAskAttachment\("#
    private static let zoomsFromTheRow =
        #"let ref = openedAttachment, let source = attachmentSources\[ref\]\?\.view"#
    private static let rowIsTheSource = #"registerSource\(button, for: ref\)"#
    private static let keepsFilesWhileReading =
        #"if reader == nil \{\s*model\.clearAttachmentFetches\(requestID: current\.requestID\)"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The matchers accept the real code and refuse two lookalikes: a zoom
    /// whose source is anything but the attachment's identity, and a call that
    /// clears the page's fetched files without first checking that the reader
    /// is closed.
    @Test func theMatchersTellTheWiringFromALookalike() {
        #expect(Self.matches(Self.zoomsFromTheRow,
                             "let ref = openedAttachment, let source = attachmentSources[ref]?.view"))
        #expect(!Self.matches(Self.zoomsFromTheRow,
                              "let source = attachmentSources[item.id]?.view"))
        #expect(Self.matches(Self.keepsFilesWhileReading, """
            if reader == nil {
                model.clearAttachmentFetches(requestID: current.requestID)
            """))
        #expect(!Self.matches(Self.keepsFilesWhileReading,
                              "model.clearAttachmentFetches(requestID: current.requestID)"))
    }

    @Test func theAskPageOpensFilesInTheReaderAndKeepsThemWhileItIsOpen() throws {
        let page = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Asks/AskDetailView.swift"),
            encoding: .utf8)
        let rows = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Asks/AskDetailContent.swift"), encoding: .utf8)
        #expect(page.contains("final class AskDetailView: UIViewController"), "the scan didn't reach the ask page")
        #expect(Self.matches(Self.opensTheReader, rows), "a row no longer opens the reader")
        #expect(page.contains("controller.preferredTransition = .zoom"))
        #expect(Self.matches(Self.zoomsFromTheRow, page), "the reader no longer zooms out of its row")
        #expect(Self.matches(Self.rowIsTheSource, rows), "the row no longer marks itself as the zoom's source")
        // The ask page clears its fetched files in exactly one place, and only
        // when no reader is open. The reader shows the file from those fetched
        // files, and covering the page with the reader can make the page
        // disappear, so a clear at that moment would leave the reader empty.
        #expect(page.components(separatedBy: "model.clearAttachmentFetches(").count - 1 == 1)
        #expect(Self.matches(Self.keepsFilesWhileReading, page),
                "the page clears its fetched files while the reader still shows one")
        #expect(!rows.contains("AttachmentViewport("), "the page draws files inline again")
        #expect(rows.contains("enabled: ref != nil && !Self.isRefused(state)"),
                "a refused file's row opens a reader that can only repeat the refusal")
    }
}
