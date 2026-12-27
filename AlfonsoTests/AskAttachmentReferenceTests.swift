import AVKit
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AskAttachmentReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/ask-attachments", isDirectory: true)
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "ask-attachments").folder

    private enum State: String, CaseIterable, Sendable {
        case loading, markdown, plain, columnar, unknown, undecodableText, undecodableImage, failed, refused
        case image, zoomed, secondPage, lastPage, midSwipe
        case htmlPage, htmlSource, htmlFailed, markdownReview, htmlReview
        case videoChecking, videoPlaying, videoWriting, videoRefused, videoFailed

        var video: Bool { rawValue.hasPrefix("video") }
        var html: Bool { rawValue.hasPrefix("html") }
        var review: Bool { self == .markdownReview || self == .htmlReview }
        var paging: Bool { [.secondPage, .lastPage, .midSwipe].contains(self) }
        var mime: String {
            if video { return "video/mp4" }
            if html { return "text/html" }
            switch self {
            case .markdown, .markdownReview: return "text/markdown"
            case .columnar: return "text/x-diff"
            case .unknown: return "application/zip"
            case .image, .zoomed, .secondPage, .lastPage, .midSwipe, .undecodableImage: return "image/png"
            default: return "text/plain"
            }
        }
        var filename: String {
            if video { return "Build clip.mp4" }
            if html { return "Build report.html" }
            switch self {
            case .markdown, .markdownReview: return "Build report.md"
            case .columnar: return "Build changes.diff"
            case .unknown: return "Build outputs.zip"
            case .image, .zoomed, .secondPage, .lastPage, .midSwipe, .undecodableImage: return "Build photo.png"
            default: return "Build report.txt"
            }
        }
    }

    @Test func attachmentAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await captureMatrix(scene)
    }

    private func captureMatrix(_ scene: UIWindowScene) async throws {
        let key = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let usesSceneWindow = size.width != 402
        let window = usesSceneWindow ? key : UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let previous = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        defer {
            window.rootViewController = usesSceneWindow ? previous : nil
            window.overrideUserInterfaceStyle = previousStyle
            if !usesSceneWindow { window.isHidden = true; key.makeKey() }
            window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        }
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unsupported geometry: \(geometry)")
        let movie = try await VideoPlayerTests.movie(fileType: .mp4)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = .large
            let theme = style == .light ? "light" : "dark"
            for state in State.allCases {
                try await capture(state, name: "attachment-\(state.rawValue)-\(geometry)-\(theme)", movie: movie, window: window)
            }
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try await capture(.markdown, name: "attachment-markdown-\(geometry)-\(theme)-axl", movie: movie, window: window)
            try await capture(.htmlSource, name: "attachment-htmlSource-\(geometry)-\(theme)-axl", movie: movie, window: window)
        }
    }

    private func capture(_ state: State, name: String, movie: Data, window: UIWindow) async throws {
        let client = try Client(state: state, movie: movie)
        let files = (0..<(state.paging ? 4 : 1)).map { index in
            OpenAskAttachment(ref: state.review ? .artifact("art_matrix_\(state.rawValue)") : .inline(index),
                title: state.paging ? "Build photo \(index + 1).png" : state.filename,
                mime: state.mime, digest: "Fixture · 8 KB")
        }
        let selected = state == .lastPage ? 3 : state.paging ? 1 : 0
        let reader = AskAttachmentReaderState(model: AskListViewModel(clients: [client]),
            requestID: "ask_attachment_matrix", items: files, opening: files[selected].ref,
            reviewTarget: state.review ? AttachmentVectors.target : nil)
        let host = AskAttachmentReaderController(reader: reader)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { reader.close() }
        if [.htmlSource, .htmlReview].contains(state) { reader.page(at: 0).openDocument(); reader.page(at: 0).page?.showSource() }
        try await Task.sleep(for: .milliseconds(state.video || state.html || state.review ? 900 : 330))
        if state.review {
            try #require(await WatchTestSupport.eventually {
                let fetched = reader.model.attachmentFetchState(requestID: reader.requestID, ref: files[0].ref)
                return reader.page(at: 0).review(for: fetched, target: reader.reviewTarget, cache: reader.model.attachmentCache) != nil
            })
        }
        if state == .midSwipe || state == .zoomed {
            let pager = try #require(find(AttachmentPagerController.self, in: host))
            if state == .midSwipe { pager.scrollView.contentOffset.x = 1.5 * pager.pageStride }
            else { try #require(pager.pages[0]?.imageScrollView).setZoomScale(2.5, animated: false) }
            try await Task.sleep(for: .milliseconds(100))
        }
        let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
        var result = try UIKitComparison.capture(window)
        // iOS names its own player by what it has loaded so far: Media, or Video.
        func compared(_ capture: UIKitComparison.Capture) throws -> [String] {
            try UIKitComparison.compare(window, referenceIn: Self.references, named: name, review: review, capture: capture)
                .filter { state != .videoPlaying || $0 != "Element 3 (Video): label" }
        }
        var differences = try compared(result)
        // A slow machine needs longer than the pause above to lay out a document.
        let deadline = ContinuousClock.now + .seconds(30)
        while !differences.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            result = try UIKitComparison.capture(window)
            differences = try compared(result)
        }
        let labels = result.accessibility.compactMap(\.label)
        try #require(labels.contains("Close"), "Missing native AX for \(name): \(labels)")
        if state == .videoPlaying {
            let player = try #require(find(AVPlayerViewController.self, in: host))
            #expect(player.player != nil)
            #expect(player.showsPlaybackControls)
        }
        assertVisibleControls(in: window, host: host, name: name)
        if ProcessInfo.processInfo.environment["ALFONSO_WRITE_ATTACHMENT_REVIEW"] == "1" {
            let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try after.writeReferencePNG(result.png, named: name)
            try result.writeAccessibility(to: after.folder, named: name)
        }
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
    }

    private func assertVisibleControls(in window: UIWindow, host: UIViewController, name: String) {
        func owner(_ element: NSObject) -> UIView? {
            if let view = element as? UIView { return view }
            let container = (element as? UIAccessibilityElement)?.accessibilityContainer as? NSObject
            return container.flatMap(owner)
        }
        let page = find(AskAttachmentPageController.self, in: host)
        var controls: Set<String> = []
        for element in WindowAccessibilityTree.elements(in: window)
        where element.accessibilityTraits.contains(.button) || element.accessibilityTraits.contains(.adjustable) {
            let frame = window.convert(element.accessibilityFrame, from: window.screen.coordinateSpace)
            let centre = CGPoint(x: frame.midX, y: frame.midY)
            let label = element.accessibilityLabel ?? ""
            // SwiftUI's accessibility elements don't always say which UIView draws them.
            // Page and Source live in the first child; the embedded body is last.
            let target = owner(element) ?? (["Page", "Source"].contains(label)
                ? page?.children.first?.view : page?.children.last?.view)
            guard frame.width > 0, frame.height > 0, window.bounds.contains(centre),
                  let target, target === host.view || target.isDescendant(of: host.view) else { continue }
            let hit = window.hitTest(centre, with: nil)
            controls.insert(label)
            #expect(hit === target || hit?.isDescendant(of: target) == true,
                    "\(name): \(element.accessibilityLabel ?? "unlabelled control") is covered at \(centre)")
        }
        #expect(controls.contains("Close"), "\(name): Close was not hit-tested")
        if name.hasPrefix("attachment-html") {
            #expect(controls.isSuperset(of: ["Page", "Source"]), "\(name): Page and Source were not both hit-tested")
        }
    }

    private func find<T: UIViewController>(_ type: T.Type, in host: UIViewController) -> T? {
        (host as? T) ?? host.children.lazy.compactMap { find(type, in: $0) }.first
    }
}

extension AskAttachmentReferenceTests {
    private struct Client: ManagementClient, Sendable {
        let state: State
        let bytes: Data
        let bundle = PageArtifactClient(artifacts: PageStandIn.artifacts.merging([
            "art_manifest01": PageStandIn.manifestJSON()
        ]) { first, _ in first })

        var computerID: String? { state.review ? ReviewVectors.computer : nil }

        @MainActor init(state: State, movie: Data) throws {
            self.state = state
            switch state {
            case .markdown, .markdownReview:
                bytes = Data("# Release checks\n\nConfirmed the **signed** output.\n\n- Check the report\n- Archive the log\n\n```\nA    B    C\n1    2    3\n```".utf8)
            case .columnar:
                bytes = Data("--- before\n+++ after\n@@ -1 +1 @@\n- old release\n+ new release".utf8)
            case .image, .zoomed, .secondPage, .lastPage, .midSwipe:
                let size = CGSize(width: 180, height: 260)
                bytes = UIGraphicsImageRenderer(size: size).pngData { context in
                    UIColor.systemTeal.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                    UIColor.white.withAlphaComponent(0.25).setFill()
                    for row in 0..<5 { context.fill(CGRect(x: 18, y: row * 40 + 24, width: 140, height: 22)) }
                }
            case .undecodableImage, .undecodableText, .unknown: bytes = Data([0xff, 0x00, 0xff])
            case .htmlPage, .htmlSource, .htmlFailed, .htmlReview: bytes = Data("<!doctype html>\n<p>Literal report</p>".utf8)
            case .videoPlaying, .videoWriting: bytes = movie
            default: bytes = Data("Build completed successfully.\nAll checkpoints passed.".utf8)
            }
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != FedOperation.artifactReadRange.rawValue || state.review || (state.video && state != .videoRefused)
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.askAttachmentContent.rawValue:
                switch state {
                case .loading: try await Task.sleep(for: .seconds(60))
                case .failed: throw ManagementCallError(message: "The connection dropped.")
                case .refused: throw ManagementCallError(message: "The file is not available here.", isPermanent: true, code: "artifact_foreign_project")
                default: break
                }
                let id = params["index"] as? Int ?? 0
                var reply: [String: Any] = ["requestID": "ask_attachment_matrix", "title": state.filename,
                    "mime": state.mime, "byteCount": bytes.count, "contentB64": bytes.base64EncodedString()]
                if state.review {
                    reply["artifactId"] = "art_matrix_\(state.rawValue)"
                    reply["sha256"] = PageStandIn.sha256(bytes)
                } else { reply["index"] = id }
                return try JSONSerialization.data(withJSONObject: reply)
            case FedOperation.artifactStat.rawValue where state.video || isReviewFile(params):
                if state == .videoChecking { try await Task.sleep(for: .seconds(60)) }
                if state == .videoFailed { throw ManagementCallError(message: "The connection dropped.") }
                return try JSONSerialization.data(withJSONObject: ["size": bytes.count, "sealed": state != .videoWriting,
                    "sha256": PageStandIn.sha256(bytes), "mime": state.mime, "title": state.filename])
            case FedOperation.artifactReadRange.rawValue where state.video || isReviewFile(params):
                let offset = params["offset"] as? Int ?? 0, length = params["length"] as? Int ?? 0
                guard (0...bytes.count).contains(offset), length > 0 else { throw ManagementCallError(message: "Invalid fixture range") }
                return bytes.subdata(in: offset..<min(offset + length, bytes.count))
            case FedOperation.pageBundle.rawValue where state == .htmlFailed:
                throw ManagementCallError(message: "The connection dropped.")
            case FedOperation.pageBundle.rawValue, FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue:
                return try await bundle.call(method: method, params: params)
            default: return AttachmentVectors.noReviews
            }
        }

        private func isReviewFile(_ params: [String: any Sendable]) -> Bool {
            state.review && params["artifactId"] as? String == "art_matrix_\(state.rawValue)"
        }
    }
}
