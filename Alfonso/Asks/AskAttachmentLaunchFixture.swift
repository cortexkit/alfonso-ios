#if DEBUG
import UIKit

@MainActor
final class AskAttachmentLaunchFixture: UIViewController {
    static let argument = "-ask-attachment-profile-fixture"
    static let bodyLabel = "Run log summary"
    private let variant: Variant
    private let renderRunLog: Bool
    private var started = false

    enum Variant: String, CaseIterable {
        case document, runLog, pager
        /// A PDF and a markdown note in the real pager, left open for a person
        /// to swipe and zoom; nothing is measured.
        case pdf

        var byteCount: Int { self == .runLog ? 1_500_000 : 60_000 }
        var pageCount: Int { self == .pager ? 20 : 1 }
    }

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        variant = value.flatMap(Variant.init(rawValue:)) ?? .document
        renderRunLog = arguments.contains("-ask-attachment-render-run-log")
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(in: window) }
    }

    static func document(_ variant: Variant) -> Data {
        let heading = "# \(bodyLabel)\n\n"
        let line = String(repeating: "validated manifest and compared dependency versions; ", count: 7)
        let section = "## Build checkpoint\n\n- Checked the **release**.\n- Kept the signed outputs.\n\n```text\n"
            + Array(repeating: line, count: 14).joined(separator: "\n") + "\n```\n\n"
        var text = heading
        for _ in 0..<(variant.byteCount - heading.utf8.count) / section.utf8.count { text += section }
        text += String(repeating: "Short status update.\n", count: max(0, variant.byteCount - text.utf8.count) / 21)
        return Data(text.utf8)
    }

    private func run(in window: UIWindow) async {
        if variant == .pdf {
            let screen = Self.pdfReader()
            screen.modalPresentationStyle = .fullScreen
            present(screen, animated: false)
            return
        }
        let url = URL.documentsDirectory.appendingPathComponent("ask-attachment-\(variant.rawValue).txt")
        do {
            let requestID = "ask_attachment_profile"
            let bytes = Self.document(variant)
            let items = (0..<variant.pageCount).map { index in
                OpenAskAttachment(ref: .inline(index), title: "Build log \(index + 1).md",
                                  mime: "text/markdown", digest: "Markdown")
            }
            let replies = try items.enumerated().map { index, item in
                try JSONSerialization.data(withJSONObject: [
                    "requestID": requestID, "index": index, "title": item.title, "mime": item.mime,
                    "byteCount": bytes.count, "contentB64": bytes.base64EncodedString(),
                ])
            }
            var lines: [String] = []
            for index in 1...5 {
                let model = AskListViewModel(client: Client(replies: replies))
                // Fetch the bytes before measuring, so each sample times opening the
                // attachment screen, not the connection or the byte cache.
                for offset in 0..<min(2, items.count) { await model.fetchAttachment(requestID: requestID, ref: items[offset].ref) }
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: Self.bodyLabel) {
                    let screen = AskAttachmentReaderController(model: model, requestID: requestID,
                        item: items[0], reviewTarget: nil, items: items, selectionChanged: { _ in }, close: {})
                    screen.modalPresentationStyle = .fullScreen
                    present(screen, animated: false)
                }
                if renderRunLog, variant == .runLog {
                    guard let reader = presentedViewController, let scroll = Self.documentScroll(in: reader.view) else {
                        throw ManagementCallError(message: "The run log has no scroll view to render")
                    }
                    try await captureRunLog(in: window, scroll: scroll)
                    return
                }
                lines.append("\(variant.rawValue) open \(index): content \(sample.contentShows * 1000) ms; longest iteration \(sample.longestIteration * 1000) ms")
                let work = MainRunLoopWork()
                if let scroll = presentedViewController.flatMap({ Self.documentScroll(in: $0.view) }) {
                    work.start()
                    for step in 1...30 {
                        scroll.contentOffset.y = min(CGFloat(step * 140), scroll.contentSize.height - scroll.bounds.height)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    work.stop()
                    lines.append("\(variant.rawValue) scroll \(index): longest iteration \(work.longest * 1000) ms")
                }
                work.start()
                await withCheckedContinuation { continuation in
                    dismiss(animated: false) { continuation.resume() }
                }
                try await Task.sleep(for: .milliseconds(100))
                work.stop()
                lines.append("\(variant.rawValue) close \(index): longest iteration \(work.longest * 1000) ms")
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(10)
            try? "\(error)\nVisible labels: \(labels)".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func captureRunLog(in window: UIWindow, scroll: UIScrollView) async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        for (name, offset) in [("first", 0.0), ("fences", 550.0)] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await Task.sleep(for: .milliseconds(250))
            window.layoutIfNeeded()
            let png = renderer.pngData { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let url = URL.documentsDirectory.appendingPathComponent("ask-attachment-run-log-\(name).png")
            try png.write(to: url, options: .atomic)
        }
    }

    private static func documentScroll(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, !scroll.isHidden, scroll.bounds.height > 0,
           scroll.contentSize.height > scroll.bounds.height { return scroll }
        return view.subviews.lazy.compactMap { documentScroll(in: $0) }.first
    }

    private struct Client: ManagementClient {
        let replies: [Data]

        func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.askAttachmentContent.rawValue }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.askAttachmentContent.rawValue,
                  let index = params["index"] as? Int, replies.indices.contains(index)
            else { throw ManagementCallError(message: "Not served by the attachment profile fixture") }
            return replies[index]
        }
    }
}

extension AskAttachmentLaunchFixture {
    static let pdfRequestID = "ask_pdf_fixture"
    static let pdfTitle = "Permissions side by side.pdf"
    static let noteTitle = "Rollout notes.md"
    static let pdfPageCount = permissionSections.count

    /// The attachment reader on two files served from memory: the PDF first,
    /// then a markdown note, as an ask with two attachments opens them.
    static func pdfReader(close: @escaping () -> Void = {}) -> AskAttachmentReaderController {
        let files = [(pdfTitle, "application/pdf", permissionsPDF()), (noteTitle, "text/markdown", Data(rolloutNote.utf8))]
        let items = files.enumerated().map { index, file in
            OpenAskAttachment(ref: .inline(index), title: file.0, mime: file.1,
                              digest: "\(file.1) • \(AskDetailView.byteCountText(file.2.count))")
        }
        let replies = files.enumerated().map { index, file in
            (try? JSONSerialization.data(withJSONObject: [
                "requestID": pdfRequestID, "index": index, "title": file.0, "mime": file.1,
                "byteCount": file.2.count, "contentB64": file.2.base64EncodedString(),
            ])) ?? Data()
        }
        return AskAttachmentReaderController(model: AskListViewModel(client: Client(replies: replies)),
            requestID: pdfRequestID, item: items[0], items: items, close: close)
    }

    static let rolloutNote = """
        # Rollout notes

        The permission changes ship to the internal testers first.

        - Files stay limited to the project folder.
        - Network access asks before each new host.
        - Calendar access is removed.
        """

    private static let permissionSections: [(heading: String, summary: String, rows: [(String, String, String)])] = [
        ("Overview", "This review compares what the release agent may do today with what the proposed role allows. Each page covers one area; changes are marked in the right-hand column.", [
            ("Role", "Release agent", "Release agent (limited)"),
            ("Reviewed by", "Platform team", "Platform and security"),
            ("Applies from", "Now", "Next release train"),
        ]),
        ("Files and folders", "Reading stays broad enough to inspect build output; writing is narrowed to the project and its build folder.", [
            ("Read project files", "Allowed", "Allowed"),
            ("Write project files", "Allowed", "Allowed"),
            ("Read home folder", "Allowed", "Removed"),
            ("Write outside project", "Asks first", "Removed"),
            ("Delete build output", "Allowed", "Allowed"),
        ]),
        ("Network", "Package downloads keep working. Any other host needs approval the first time it is contacted.", [
            ("Package registries", "Allowed", "Allowed"),
            ("Source hosting", "Allowed", "Allowed"),
            ("Other hosts", "Allowed", "Asks first"),
            ("Incoming connections", "Allowed", "Removed"),
        ]),
        ("Calendar and contacts", "The agent never needed these during a release, so both are removed.", [
            ("Read calendar", "Allowed", "Removed"),
            ("Create events", "Asks first", "Removed"),
            ("Read contacts", "Allowed", "Removed"),
        ]),
        ("Developer tools", "Build and test tools keep their access. Signing still needs a person to approve each run.", [
            ("Run builds", "Allowed", "Allowed"),
            ("Run tests", "Allowed", "Allowed"),
            ("Sign release builds", "Asks first", "Asks first"),
            ("Change build settings", "Allowed", "Asks first"),
        ]),
        ("Summary", "Six permissions are removed and two now ask first. Nothing the release checklist uses is lost.", [
            ("Removed", "", "6"),
            ("Now asks first", "", "2"),
            ("Unchanged", "", "8"),
        ]),
    ]

    /// A US Letter PDF with one area of the comparison per page, each page
    /// numbered in large type so a swipe or a scroll is easy to follow.
    static func permissionsPDF() -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: "Permissions side by side"]
        let ink = UIColor(white: 0.12, alpha: 1)
        let soft = UIColor(white: 0.42, alpha: 1)
        let accent = UIColor(red: 0.16, green: 0.36, blue: 0.62, alpha: 1)
        func draw(_ text: String, in rect: CGRect, size: CGFloat, weight: UIFont.Weight = .regular,
                  color: UIColor = ink, alignment: NSTextAlignment = .left) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineSpacing = 3
            (text as NSString).draw(in: rect, withAttributes: [
                .font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph,
            ])
        }
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            for (offset, section) in permissionSections.enumerated() {
                context.beginPage()
                let number = offset + 1
                accent.setFill()
                context.fill(CGRect(x: 0, y: 0, width: page.width, height: 10))
                draw("Permissions side by side", in: CGRect(x: 54, y: 40, width: 380, height: 22), size: 13, weight: .semibold, color: soft)
                draw("\(number)", in: CGRect(x: 440, y: 28, width: 118, height: 90), size: 72, weight: .bold, color: accent, alignment: .right)
                draw(section.heading, in: CGRect(x: 54, y: 78, width: 380, height: 40), size: 30, weight: .bold)
                draw(section.summary, in: CGRect(x: 54, y: 132, width: 504, height: 80), size: 14, color: soft)
                let columns: [CGFloat] = [54, 270, 414]
                let widths: [CGFloat] = [206, 134, 144]
                var y: CGFloat = 230
                for (column, title) in ["Permission", "Today", "Proposed"].enumerated() {
                    draw(title, in: CGRect(x: columns[column], y: y, width: widths[column], height: 20), size: 12, weight: .semibold, color: soft)
                }
                y += 26
                for row in section.rows {
                    UIColor(white: 0.86, alpha: 1).setFill()
                    context.fill(CGRect(x: 54, y: y - 6, width: 504, height: 1))
                    let changed = row.1 != row.2 && !row.1.isEmpty
                    draw(row.0, in: CGRect(x: columns[0], y: y, width: widths[0], height: 22), size: 15)
                    draw(row.1, in: CGRect(x: columns[1], y: y, width: widths[1], height: 22), size: 15)
                    draw(row.2, in: CGRect(x: columns[2], y: y, width: widths[2], height: 22), size: 15,
                         weight: changed ? .semibold : .regular, color: changed ? accent : ink)
                    y += 40
                }
                draw("Page \(number) of \(permissionSections.count)", in: CGRect(x: 54, y: page.height - 54, width: 504, height: 18),
                     size: 11, color: soft, alignment: .center)
            }
        }
    }
}
#endif
