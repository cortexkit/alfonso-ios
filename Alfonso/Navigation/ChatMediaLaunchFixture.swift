#if DEBUG
import UIKit

@MainActor
final class ChatMediaLaunchFixture: UIViewController {
    static let argument = "-chat-media-profile-fixture"
    static let imageLabel = "Full-screen image"
    static let documentLabel = "Harbour field report"
    private nonisolated static let documentPath = "/home/finch/harbour.md"

    enum Surface: String { case image, document }
    private let surface: Surface
    private var started = false

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        surface = value.flatMap(Surface.init(rawValue:)) ?? .image
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window) }
    }

    static func imageBytes(size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor(red: 0.08, green: 0.12, blue: 0.22, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for index in 0..<12 {
                UIColor(red: index.isMultiple(of: 2) ? 0.1 : 0.25, green: 0.5, blue: 0.75, alpha: 1).setFill()
                context.fill(CGRect(x: CGFloat(index) * size.width / 12, y: CGFloat(index % 3) * size.height / 10,
                                    width: size.width / 20, height: size.height * 0.75))
            }
        }
    }

    static func documentBytes() -> Data {
        let heading = "# \(documentLabel)\n\n"
        let paragraph = "The team surveyed the harbour and checked the lights against the plan. All markers were in place.\n\n"
        let remainder = 60_000 - heading.utf8.count
        return Data((heading + String(repeating: paragraph, count: remainder / paragraph.utf8.count)
            + String(paragraph.prefix(remainder % paragraph.utf8.count))).utf8)
    }

    private func measure(in window: UIWindow) async {
        let path = URL.documentsDirectory.appendingPathComponent("chat-media-\(surface.rawValue).txt")
        var lines: [String] = []
        do {
            let size = CGSize(width: 4_000, height: 3_000)
            let image = surface == .image ? Self.imageBytes(size: size) : Data()
            let bytes = surface == .document ? Self.documentBytes() : Data()
            let label = surface == .image ? Self.imageLabel : Self.documentLabel
            for index in 1...5 {
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: label) {
                    switch surface {
                    case .image:
                        guard let source = TranscriptImageSource(identity: .localTurn(messageID: "fixture", previewIndex: 0),
                            bytes: image, pixelSize: size),
                        let viewer = TranscriptImageViewerViewController(selection: .init(source: source, sourceView: { nil }))
                        else { return }
                        // An unanimated full-screen opening measures layout instead of the zoom transition.
                        viewer.modalPresentationStyle = .fullScreen
                        present(viewer, animated: false)
                    case .document:
                        let scope = ChatLinkScope(client: DocumentComputer(bytes: bytes), links: ChatLinks())
                        let model = ChatDocumentReaderModel(
                            document: .file(path: Self.documentPath, line: nil, size: bytes.count), scope: scope)
                        present(ChatDocumentReaderController(content: .document(model)), animated: false)
                    }
                }
                lines.append("\(surface.rawValue) open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
            }
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(10)
            lines.append("\(error)\nVisible labels: \(labels)")
        }
        try? lines.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)
    }

    private struct DocumentComputer: ManagementClient {
        let bytes: Data

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.operatorFileRead.rawValue, params["path"] as? String == documentPath else {
                throw URLError(.unsupportedURL)
            }
            return try JSONSerialization.data(withJSONObject: [
                "bytesB64": bytes.base64EncodedString(), "offset": 0, "nextOffset": bytes.count,
                "eof": true, "size": bytes.count, "sha256": AttachmentUploadPlan.digestHex(of: bytes),
            ])
        }
    }
}
#endif
