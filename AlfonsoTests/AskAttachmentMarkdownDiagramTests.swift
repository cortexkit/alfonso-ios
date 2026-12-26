import MermaidKit
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AskAttachmentMarkdownDiagramTests {
    private static let flow = "flowchart LR\n  A[\"Draft\"] --> B[\"Review\"]"
    private static let second = "flowchart TD\n  A[\"Archive\"] --> B[\"Notify\"]"
    static let rolloutFlow = """
        flowchart LR
          R["Private root key<br/>Cryptomator on iCloud"] -->|"signs only when keys change"| L["List of public keys<br/>and their permitted jobs"]
          L --> C["Computer or phone"]
          P["Root public key<br/>included in the program"] -->|"checks the list"| C
          S["Service signs its own updates"] -->|"checked with the listed key for that job"| C
        """
    static let rolloutSequence = """
        sequenceDiagram
          participant U as You, with the root key
          participant S as CortexKit services
          participant C as Computer
          U->>S: Signed list 2 permits the new model key
          C->>S: Check for updates
          S-->>C: List 2 and a signed model update
          C->>C: Check list 2 with the root public key
          C->>C: Check the update with the listed model key
          Note over C: A model key cannot authorize a software upgrade
        """
    // Keep every node, edge and message, but use labels that fit on one line.
    private static let drawableFlow = """
        flowchart LR
          R["Private root key"] -->|"signs list"| L["Public key list"]
          L --> C["Device"]
          P["Root public key"] -->|"checks list"| C
          S["Service update"] -->|"uses listed key"| C
        """
    private static let drawableSequence = """
        sequenceDiagram
          participant U as You
          participant S as Services
          participant C as Device
          U->>S: Sign key list 2
          C->>S: Check for updates
          S-->>C: List 2 and update
          C->>C: Check list with root key
          C->>C: Check update with listed key
          Note over C: Model key only
        """

    @Test func firstMeasuredHeightIncludesTheDiagramBeforeTheViewportMounts() async throws {
        let last = "Last paragraph."
        let tail = (0..<40).map { "Checkpoint \($0)" } + [last]
        let markdown = (["# Rollout", fence(Self.flow)] + tail).joined(separator: "\n\n")
        try await withReader(markdown, viewportVisible: false) { _, scroll in
            try #require(scroll.layoutInstallations == 1)
            let measured = scroll.contentSize.height
            #expect(measured > scroll.bounds.height)
            #expect(scroll.blocksMounted == 0)
            scroll.isViewportVisible = true
            scroll.layoutIfNeeded()
            let diagram = try #require(diagrams(in: scroll).first)
            #expect(diagram.diagram.source == Self.flow)
            #expect(diagram.frame.size == diagram.diagram.light.size)
            #expect(diagram.frame.midX == scroll.bounds.midX)
            #expect(diagram.frame.maxY < measured)

            scroll.contentOffset.y = measured - scroll.bounds.height
            scroll.layoutIfNeeded()
            let lastView = try #require(scroll.subviews.compactMap { $0 as? AskAttachmentTextView }.first { $0.text == last })
            #expect(lastView.frame.maxY + 18 == measured)
            #expect(scroll.layoutInstallations == 1)
            #expect(scroll.contentSize.height == measured)
        }
    }

    @Test func onlyTheClosedTaggedFenceDrawsEvenWhenTheSourcesRepeat() async throws {
        let markdown = [fence(Self.flow, tag: ""), fence(Self.flow, tag: "text"), fence(Self.flow),
                        fence(Self.flow, closed: false)].joined(separator: "\n\n")
        try await withReader(markdown) { _, scroll in
            #expect(diagrams(in: scroll).map(\.diagram.source) == [Self.flow])
            #expect(code(in: scroll) == [Self.flow, Self.flow, Self.flow])
        }
    }

    @Test func aRefusedLayoutKeepsTheOriginalCodeBlock() async throws {
        let unsupported = "unsupportedDiagram\n  A --> B"
        try await withReader(fence(unsupported) + "\n\n" + fence(Self.flow)) { _, scroll in
            #expect(diagrams(in: scroll).map(\.diagram.source) == [Self.flow])
            #expect(code(in: scroll) == [unsupported])
        }
    }

    @Test func originalRolloutFencesDrawInDocumentOrder() async throws {
        let markdown = ["# Update rollout", fence(Self.rolloutFlow), fence(Self.rolloutSequence)].joined(separator: "\n\n")
        try await withReader(markdown) { _, scroll in
            let drawings = diagrams(in: scroll)
            #expect(drawings.map(\.diagram.source) == [Self.rolloutFlow, Self.rolloutSequence])
            #expect(code(in: scroll).isEmpty)
            for drawing in drawings { expectDiagramSize(drawing, column: scroll.bounds.width - 40) }
        }
    }

    @Test func originalRolloutFencesUseTheScaledHeightBeforeMounting() async throws {
        let next = "The paragraph after the diagram."
        for source in [Self.rolloutFlow, Self.rolloutSequence] {
            let markdown = ([fence(source), next] + (0..<40).map { "Checkpoint \($0)" }).joined(separator: "\n\n")
            try await withReader(markdown, viewportVisible: false) { _, scroll in
                let measured = scroll.contentSize.height
                #expect(scroll.blocksMounted == 0)
                #expect(measured > scroll.bounds.height)
                scroll.isViewportVisible = true
                scroll.layoutIfNeeded()
                let drawn = try #require(diagrams(in: scroll).first)
                #expect(drawn.diagram.source == source)
                #expect(code(in: scroll).isEmpty)
                let column = scroll.bounds.width - 40
                if column == 362 { #expect(drawn.diagram.light.size.width > column) }
                expectDiagramSize(drawn, column: column)
                let following = try #require(scroll.subviews.compactMap { $0 as? AskAttachmentTextView }.first { $0.text == next })
                #expect(abs(following.frame.minY - drawn.frame.maxY - 6) < 0.001)
                #expect(scroll.layoutInstallations == 1)
                #expect(scroll.contentSize.height == measured)
            }
        }
    }

    @Test func accessibilityReadsTwoDiagramsAsSingleElementsInDocumentOrderAndPagesPastThem() async throws {
        let tail = (0..<55).map { "Checkpoint \($0)" }
        let markdown = (["Start of report", fence(Self.flow), "Between diagrams", fence(Self.second), "End of diagrams"] + tail)
            .joined(separator: "\n\n")
        try await withReader(markdown) { _, scroll in
            let drawing = diagrams(in: scroll)
            try #require(drawing.count == 2)
            let order = try #require(scroll.accessibilityElements as? [UIView])
            let labels = Array(order.prefix(5)).map { ($0 as? UITextView)?.text ?? $0.accessibilityLabel }
            #expect(labels == ["Start of report", drawing[0].diagram.label, "Between diagrams", drawing[1].diagram.label, "End of diagrams"])
            for diagram in drawing {
                #expect(diagram.isAccessibilityElement)
                #expect(diagram.accessibilityTraits.contains(.image))
                #expect(diagram.accessibilityTraits.contains(.button))
                #expect(diagram.accessibilityHint == "Opens the diagram full screen.")
                #expect(order.filter { $0 === diagram }.count == 1)
            }
            #expect(scroll.accessibilityScroll(.down))
            #expect(scroll.contentOffset.y > 0)
            let after = try #require(scroll.accessibilityElements as? [UIView])
            #expect(after.contains { ($0 as? UITextView)?.text?.hasPrefix("Checkpoint") == true && $0.frame.intersects(scroll.bounds) })
            #expect(scroll.accessibilityScroll(.up))
            #expect(scroll.contentOffset.y == 0)
        }
    }

    @Test func copyActionUsesTheExactMermaidSource() async throws {
        let source = "flowchart LR\n  A[\"España & 東京\"] --> B[\"İstanbul\"]  \n"
        try await withReader(fence(source)) { _, scroll in
            let diagram = try #require(diagrams(in: scroll).first)
            let name = UIPasteboard.Name("io.cortexkit.alfonso.tests.attachment-diagram.\(UUID().uuidString)")
            let pasteboard = try #require(UIPasteboard(name: name, create: true))
            defer { UIPasteboard.remove(withName: name) }
            diagram.copyDestination = TextCopyDestination(pasteboard: pasteboard)
            let menu = try #require(diagram.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
            #expect(menu.delegate === diagram)
            #expect(diagram.contextMenuInteraction(menu, configurationForMenuAtLocation: .zero) != nil)
            let copy = try #require(diagram.accessibilityCustomActions?.first)
            #expect(copy.name == "Copy diagram code")
            #expect(copy.selector == #selector(ChatDiagramView.copySource))
            #expect(diagram.copySource())
            #expect(pasteboard.string?.utf8.elementsEqual(source.utf8) == true)
        }
    }

    @Test func aNewWidthReplacesTheMeasuredDiagramInOneInstallation() async throws {
        let wide = "flowchart LR\n  A --> B --> C"
        try await withReader(fence(wide)) { page, scroll in
            let original = try #require(diagrams(in: scroll).first)
            let width = scroll.bounds.width
            let height = scroll.contentSize.height
            let installations = scroll.layoutInstallations
            page.view.frame.size.width = 300
            page.view.setNeedsLayout()
            page.view.layoutIfNeeded()
            #expect(scroll.bounds.width < width)
            #expect(scroll.contentSize.height == height)
            #expect(diagrams(in: scroll).first === original)

            try await readTestProgress("The new diagram width was not installed") {
                scroll.layoutInstallations > installations
            }
            let fitted = try #require(diagrams(in: scroll).first)
            #expect(fitted !== original)
            #expect(fitted.diagram.source == original.diagram.source)
            expectDiagramSize(fitted, column: scroll.bounds.width - 40)
            #expect(fitted.frame.height < original.frame.height)
            #expect(scroll.contentSize.width == scroll.bounds.width)
            #expect(scroll.layoutInstallations == installations + 1)
        }
    }

    @Test func tappingAnOriginalDiagramOpensAFullDensityImage() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let output = try TestRenders.folder("reader-and-viewer")
        for (name, source, style) in [
            ("flow", Self.rolloutFlow, UIUserInterfaceStyle.light),
            ("sequence", Self.rolloutSequence, .light),
            ("flow-dark", Self.rolloutFlow, .dark),
        ] {
            let markdown = "# Update rollout\n\n" + fence(source)
            try await AppearanceProbe.withWindow(in: scene, style: style, category: .large, make: { reader(markdown) }) { window, controller in
                let page = try #require(controller as? DocumentReaderPage)
                let scroll = try #require(page.bodyView as? AskAttachmentMarkdownScroll)
                try await waitForLayout(scroll)
                let diagram = try #require(diagrams(in: scroll).first)
                #expect(diagram.diagram.source == source)
                #expect(diagram.traitCollection.userInterfaceStyle == style)
                if let output, scene.traitCollection.userInterfaceIdiom == .phone {
                    try writeCapture(window, folder: output, name: "reader-\(name)")
                }

                diagram.sendActions(for: .touchUpInside)
                let viewer = try #require((window.rootViewController?.presentedViewController ?? page.presentedViewController)
                    as? TranscriptImageViewerViewController)
                try await readTestProgress("The diagram viewer did not finish opening") {
                    viewer.viewIfLoaded?.window === window && viewer.openingAnimations.isEmpty
                }
                #expect(viewer.zoomSourceView() === diagram)
                let density = window.screen.scale * viewer.scrollView.maximumZoomScale
                // The viewer opens at screen density. The full-density picture
                // is drawn off the main thread and replaces it.
                try await readTestProgress("The full-density diagram never arrived") {
                    CGFloat(viewer.imageView.image?.cgImage?.width ?? 0) >= viewer.imageView.bounds.width * density - 1
                }
                let pixels = try #require(viewer.imageView.image?.cgImage)
                let natural = diagram.diagram.light.size
                #expect(abs(CGFloat(pixels.width) / CGFloat(pixels.height) - natural.width / natural.height) < 0.005)
                #expect(viewer.scrollView.maximumZoomScale >= TranscriptImageViewerViewController.magnificationFloor)
                #expect(CGFloat(pixels.width) >= viewer.imageView.bounds.width * density - 1)
                #expect(CGFloat(pixels.height) >= viewer.imageView.bounds.height * density - 1)
                if let output, scene.traitCollection.userInterfaceIdiom == .phone {
                    try writeCapture(window, folder: output, name: "viewer-\(name)")
                }
                viewer.closeButton.sendActions(for: .touchUpInside)
                try await readTestProgress("The diagram viewer did not close") { viewer.viewIfLoaded?.window == nil }
                #expect(diagram.alpha == 1)
            }
        }
    }

    /// The tap draws only what the opened picture can show on this screen. The
    /// detail for zooming follows once the viewer is already on its way.
    @Test func tappingADiagramDrawsOnlyScreenPixelsOnTheMainThread() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for source in [Self.rolloutFlow, Self.rolloutSequence] {
            let markdown = "# Update rollout\n\n" + fence(source)
            try await AppearanceProbe.withWindow(in: scene, category: .large, make: { reader(markdown) }) { window, controller in
                let page = try #require(controller as? DocumentReaderPage)
                let scroll = try #require(page.bodyView as? AskAttachmentMarkdownScroll)
                try await waitForLayout(scroll)
                let diagram = try #require(diagrams(in: scroll).first)
                let fitted = TranscriptImageViewerViewController.aspectFitSize(
                    source: diagram.diagram.light.size, viewport: window.bounds.size)

                // Nothing else runs on the main thread between the tap and this
                // look, so the picture here is all the tap itself drew.
                diagram.sendActions(for: .touchUpInside)
                let viewer = try #require((window.rootViewController?.presentedViewController ?? page.presentedViewController)
                    as? TranscriptImageViewerViewController)
                let opened = try #require(viewer.imageView.image?.cgImage)
                let screenPixels = (fitted.width * window.screen.scale + 1) * (fitted.height * window.screen.scale + 1)
                #expect(CGFloat(opened.width * opened.height) <= screenPixels,
                        "the tap drew \(opened.width) × \(opened.height) pixels on the main thread")

                try await readTestProgress("The sharp diagram never replaced the first one") {
                    (viewer.imageView.image?.cgImage?.width ?? 0) > opened.width
                }
                let sharp = try #require(viewer.imageView.image?.cgImage)
                #expect(sharp.width * sharp.height <= 36_100_000)
                #expect(viewer.scrollView.zoomScale == 1)
                try await readTestProgress("The diagram viewer did not finish opening") {
                    viewer.viewIfLoaded?.window === window && viewer.openingAnimations.isEmpty
                }
                viewer.closeButton.sendActions(for: .touchUpInside)
                try await readTestProgress("The diagram viewer did not close") { viewer.viewIfLoaded?.window == nil }
            }
        }
    }

    @Test func wideDiagramChatCaptures() async throws {
        guard let output = try TestRenders.folder("chat") else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        guard scene.traitCollection.userInterfaceIdiom == .phone else { return }
        for (name, source) in [("flow", Self.rolloutFlow), ("sequence", Self.rolloutSequence)] {
            let client = DiagramCaptureTranscript(markdown: "Here is the rollout diagram:\n\n" + fence(source))
            let chat = ConversationScreenController(label: "Update rollout", session: "diagram-\(UUID().uuidString)",
                sender: DiagramCaptureSender(), client: client, levelWiring: .fixture(level: nil))
            try await AppearanceProbe.withWindow(in: scene, style: .light, category: .large, make: { chat }) { window, _ in
                try await readTestProgress("The chat did not draw the rollout diagram") {
                    window.layoutIfNeeded()
                    return AskDiagramTests.descendants(ChatDiagramView.self, in: chat.view).contains {
                        $0.diagram.source == source && !$0.bounds.isEmpty
                    }
                }
                try writeCapture(window, folder: output, name: "chat-\(name)")
            }
        }
    }

    @Test func diagramDocumentReferenceCaptures() async throws {
        let markdown = """
        # Update rollout

        The public key list names which key can sign each update.

        \(fence(Self.drawableFlow))

        \(fence(Self.drawableSequence))

        - Check the key list.
        - Verify the update.
        """
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let phone = scene.traitCollection.userInterfaceIdiom == .phone
        let traits: [(UIUserInterfaceStyle, UIContentSizeCategory, String)] = phone
            ? [(.light, .large, "light"), (.dark, .large, "dark"), (.light, .accessibilityExtraExtraExtraLarge, "light-axxxl")]
            : [(.light, .large, "light")]
        let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/uikit-port/ask-attachments", isDirectory: true)
        for (style, category, suffix) in traits {
            try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { reader(markdown) }) { window, controller in
                let page = try #require(controller as? DocumentReaderPage)
                let scroll = try #require(page.bodyView as? AskAttachmentMarkdownScroll)
                try await waitForLayout(scroll)
                let diagram = try #require(diagrams(in: scroll).first)
                #expect(diagram.traitCollection.userInterfaceStyle == style)
                #expect(diagram.traitCollection.preferredContentSizeCategory == category)
                expectDiagramSize(diagram, column: scroll.bounds.width - 40)

                let geometry = "\(Int(window.bounds.width))x\(Int(window.bounds.height))"
                let name = "attachment-mermaid-\(geometry)-\(suffix)"
                let result = try UIKitComparison.capture(window)
                #expect(result.accessibility.filter { $0.label == diagram.diagram.label }.count == 1)
                if let folder = try TestRenders.folder("ask-attachment-mermaid") {
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(result.png, named: name)
                    try result.writeAccessibility(to: folder, named: name)
                } else if ["402x874", "820x1180"].contains(geometry) {
                    let differences = try UIKitComparison.compare(window, referenceIn: references, named: name, capture: result)
                    #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
                }
            }
        }
    }

    private func reader(_ markdown: String) -> DocumentReaderPage {
        let title = "Build report.md"
        let mime = "text/markdown"
        let digest = "Fixture · 8 KB"
        let reading = DocumentReading.of(mime: mime, title: title, data: Data(markdown.utf8), digest: digest)
        return DocumentReaderPage(title: title, mime: mime, digest: digest, noun: "document", reading: reading)
    }

    private func withReader(_ markdown: String, viewportVisible: Bool = true,
                            check: @MainActor (DocumentReaderPage, AskAttachmentMarkdownScroll) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = reader(markdown)
        page.loadViewIfNeeded()
        let scroll = try #require(page.bodyView as? AskAttachmentMarkdownScroll)
        scroll.isViewportVisible = viewportVisible
        try await AppearanceProbe.withWindow(in: scene, category: .large, make: { page }) { _, _ in
            try await waitForLayout(scroll)
            try await check(page, scroll)
        }
    }

    private func waitForLayout(_ scroll: AskAttachmentMarkdownScroll) async throws {
        try await readTestProgress("The Markdown reader did not install its layout") { scroll.layoutInstallations > 0 }
    }

    private func expectDiagramSize(_ drawing: ChatDiagramView, column: CGFloat) {
        let natural = drawing.diagram.light.size
        let width = min(natural.width, column)
        #expect(drawing.frame.width == width)
        #expect(abs(drawing.frame.height - natural.height * width / natural.width) < 0.001)
    }

    private func writeCapture(_ window: UIWindow, folder: URL, name: String) throws {
        let result = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(result.png, named: name)
        try result.writeAccessibility(to: folder, named: name)
    }

    private func fence(_ source: String, tag: String = "mermaid", closed: Bool = true) -> String {
        "```\(tag)\n\(source)" + (closed ? "\n```" : "")
    }

    private func diagrams(in scroll: AskAttachmentMarkdownScroll) -> [ChatDiagramView] {
        scroll.subviews.compactMap { $0 as? ChatDiagramView }.sorted { $0.frame.minY < $1.frame.minY }
    }

    private func code(in scroll: AskAttachmentMarkdownScroll) -> [String] {
        AskDiagramTests.descendants(UIScrollView.self, in: scroll)
            .filter { $0 !== scroll && !($0 is UITextView) }
            .sorted { $0.convert(.zero, to: scroll).y < $1.convert(.zero, to: scroll).y }
            .flatMap { $0.subviews.compactMap { ($0 as? AskAttachmentTextView)?.text } }
    }
}

private struct DiagramCaptureTranscript: ManagementClient {
    let markdown: String

    func call(method: String, params _: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.sessionTranscriptPage.rawValue else { return Data("{}".utf8) }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let turn: [String: Any] = [
            "ordinal": 1, "role": "assistant", "messageId": "rollout-diagram", "replyMethod": "text",
            "text": markdown, "blockSummaries": [], "createdAtMs": now, "completedAtMs": now,
        ]
        return try JSONSerialization.data(withJSONObject: ["messages": [turn], "reachedStart": true])
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}

private actor DiagramCaptureSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }

    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        .delivered
    }
}
