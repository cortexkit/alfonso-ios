import MermaidKit
import UIKit

/// Both appearances belong to the same measured box. A trait change redraws
/// the contents, never the row or its neighbours.
struct ChatDiagram: Sendable {
    let source: String
    let light: MermaidDiagram
    let dark: MermaidDiagram

    var label: String { ([String(localized: .Chat.diagramSaid)] + light.accessibilityLabels).joined(separator: ", ") }

    func size(fitting columnWidth: CGFloat) -> CGSize {
        let natural = light.size
        guard natural.width > 0 else { return .zero }
        let width = min(max(0, columnWidth), natural.width)
        return CGSize(width: width, height: natural.height * (width / natural.width))
    }
}

/// Shared by the Markdown and rich paths for one settled reply at one width.
/// The rich parser also reports unfinished fences as code blocks. Only sources
/// from closed, tagged fences can be drawn, and never in an untagged block.
final class ChatDiagrams: Sendable, Equatable {
    private let drawings: [Data: ChatDiagram]

    private let closedFences: [ChatDiagram?]

    private init(_ drawings: [Data: ChatDiagram], closedFences: [ChatDiagram?]) {
        self.drawings = drawings
        self.closedFences = closedFences
    }
    static func == (lhs: ChatDiagrams, rhs: ChatDiagrams) -> Bool { lhs === rhs }

    static func mayContainDiagram(_ text: String) -> Bool {
        text.utf8.contains(96) && text.contains("mermaid") && text.contains("```")
    }

    // Serial layout also bounds the native engine's scratch buffers when
    // several chats need their first diagram at the same time.
    actor Layout {
        static let shared = Layout()

        func prepare(_ text: String, width: CGFloat) -> ChatDiagrams? {
            var drawings: [Data: ChatDiagram] = [:]
            var attempted = Set<Data>()
            var fences: [ChatDiagram?] = []
            for case let .mermaid(source) in AgentTurnSegment.split(text) {
                guard !Task.isCancelled else { return nil }
                // Keep a slot for refused blocks so the next rich node still
                // matches the right fence. Limit native work per reply too.
                let key = Data(source.utf8)
                defer { fences.append(drawings[key]) }
                guard attempted.count < 8, attempted.insert(key).inserted,
                      let light = MermaidDiagram.make(source: source, width: width, dark: false),
                      let dark = MermaidDiagram.make(source: source, width: width, dark: true),
                      light.size == dark.size else { continue }
                drawings[key] = ChatDiagram(source: source, light: light, dark: dark)
            }
            return drawings.isEmpty ? nil : ChatDiagrams(drawings, closedFences: fences)
        }
    }

    func drawing(for code: String) -> ChatDiagram? {
        drawings[Data(code.utf8)]
    }

    /// The drawing for each fenced code block in `blocks`, which must be the
    /// block parser's reading of `markdown`, in order. A slot is empty for an
    /// untagged or unfinished fence, and for a diagram the layout refused.
    /// The segmenter and the block parser share one fence rule, so their fences
    /// pair up one to one; if they ever disagree, no block becomes a diagram.
    func drawings(forFencesIn markdown: String, blocks: [MarkdownBlock]) -> [ChatDiagram?] {
        let fences = AgentTurnSegment.split(markdown).compactMap { segment -> ChatDiagram?? in
            switch segment {
            case .code: .some(nil)
            case .mermaid(let source): .some(drawing(for: source))
            case .prose, .table, .rule: nil
            }
        }
        let code = blocks.compactMap { block -> String? in
            if case .code(let text, _) = block { text } else { nil }
        }
        guard fences.count == code.count else { return [] }
        return zip(fences, code).map { drawing, text in drawing.flatMap { $0.source == text ? $0 : nil } }
    }

    /// Consume closed fences in source order. The rich parser emits a code
    /// node even for an unfinished fence identical to an earlier drawing.
    @MainActor
    final class RichReader {
        private var remaining: ArraySlice<ChatDiagram?>

        init(_ diagrams: ChatDiagrams) { remaining = diagrams.closedFences[...] }

        func take(_ code: String) -> ChatDiagram? {
            guard let slot = remaining.popFirst(), let drawing = slot else { return nil }
            // Some rich nodes retain the newline before the closing fence.
            let source = drawing.source.utf8
            if source.elementsEqual(code.utf8) { return drawing }
            return code.last == "\n" && source.elementsEqual(code.dropLast().utf8) ? drawing : nil
        }
    }
}

@MainActor
final class ChatDiagramView: UIControl {
    static let openViewerHint = String(localized: .Chat.diagramHint)

    let diagram: ChatDiagram
    private let imageID = UUID()
    var copyDestination = TextCopyDestination()
    /// What the page offers in the diagram's menu, above copying its code.
    var pageActions: () -> [UIAction] = { [] }

    init(_ diagram: ChatDiagram) {
        self.diagram = diagram
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
        accessibilityLabel = diagram.label
        accessibilityHint = Self.openViewerHint
        accessibilityCustomActions = [copyAction()]
        addTarget(self, action: #selector(diagramTapped), for: .touchUpInside)
        isContextMenuInteractionEnabled = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatDiagramView, _) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
        let drawing = currentDrawing
        let scale = min(1, bounds.width / drawing.size.width, bounds.height / drawing.size.height)
        drawing.draw(in: context, centeredIn: bounds, scale: scale)
    }

    private var currentDrawing: MermaidDiagram {
        traitCollection.userInterfaceStyle == .dark ? diagram.dark : diagram.light
    }

    @objc private func diagramTapped() {
        _ = accessibilityActivate()
    }

    override func accessibilityActivate() -> Bool {
        guard let window, let presenter = sequence(first: self as UIResponder, next: { $0.next })
            .lazy.compactMap({ $0 as? UIViewController }).first,
              presenter.presentedViewController == nil,
              let source = viewerImage(viewport: window.bounds.size, displayScale: window.screen.scale)
        else { return false }
        let selection = TranscriptImageSelection(source: source, sourceView: { [weak self] in
            guard let self, let window = self.window,
                  self.convert(self.bounds, to: window).intersects(window.bounds) else { return nil }
            return self
        })
        guard let viewer = TranscriptImageViewerViewController(selection: selection) else { return false }
        alpha = 0
        viewer.onDismiss = { [weak self] in self?.alpha = 1 }
        presenter.present(viewer, animated: true)
        return true
    }

    /// Opens with the diagram at screen density, which is all the fitted picture
    /// can show, then delivers one with detail for zooming, drawn off the main
    /// thread.
    private func viewerImage(viewport: CGSize, displayScale: CGFloat) -> TranscriptImageSource? {
        let drawing = currentDrawing
        let fitted = TranscriptImageViewerViewController.aspectFitSize(source: drawing.size, viewport: viewport)
        guard fitted.width > 0, fitted.height > 0 else { return nil }
        let page = ChatDiagramPage(drawing: drawing, size: fitted,
            background: AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection))
        let sharpScale = page.sharpScale(displayScale: displayScale)
        // Both deliveries carry the sharp picture's size, so the swap can't
        // change the layout or the zoom.
        let pixelSize = CGSize(width: fitted.width * sharpScale, height: fitted.height * sharpScale)
        return TranscriptImageSource(
            identity: .diagram(imageID),
            initialDelivery: TranscriptImageDelivery(drawn: page.image(scale: displayScale), pixelSize: pixelSize)
        ) {
            AsyncStream { continuation in
                let task = Task {
                    if let image = await ChatDiagramPainter.shared.image(of: page, scale: sharpScale) {
                        continuation.yield(TranscriptImageDelivery(drawn: image, pixelSize: pixelSize))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { @Sendable _ in task.cancel() }
            }
        }
    }

    func openAction(number: Int? = nil) -> UIAccessibilityCustomAction {
        let title = number.map { String(localized: .Chat.diagramOpenNumber(number: String($0))) } ?? String(localized: .Chat.diagramOpen)
        return UIAccessibilityCustomAction(name: title) { [weak self] _ in
            self?.accessibilityActivate() ?? false
        }
    }

    func copyAction(number: Int? = nil) -> UIAccessibilityCustomAction {
        let title = number.map { String(localized: .Chat.diagramCopyNumber(number: String($0))) } ?? String(localized: .Chat.diagramCopy)
        return UIAccessibilityCustomAction(name: title, target: self, selector: #selector(copySource))
    }

    @objc func copySource() -> Bool {
        copyDestination.copy(diagram.source)
        return true
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let copy = UIAction(title: String(localized: .Chat.diagramCopyMenu), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                _ = self?.copySource()
            }
            return UIMenu(children: (self?.pageActions() ?? []) + [copy])
        }
    }
}

private extension MermaidDiagram {
    func draw(in context: CGContext, centeredIn rect: CGRect, scale: CGFloat) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.midX - size.width * scale / 2,
                            y: rect.midY + size.height * scale / 2)
        context.scaleBy(x: scale, y: -scale)
        draw(in: context)
    }
}

/// One diagram fitted to the viewer, ready to be drawn on any thread.
private struct ChatDiagramPage: Sendable {
    /// 36 million pixels take 144 MB at 4 bytes each. On a phone 402 points wide
    /// and 3 pixels per point, a diagram up to about 620 points tall still gets
    /// one pixel per display pixel at 4× zoom. A taller one gets a little less
    /// detail at full zoom instead of up to 200 MB of memory.
    static let maximumSharpPixels: CGFloat = 36_000_000

    let drawing: MermaidDiagram
    let size: CGSize
    let background: UIColor

    /// Pixels per point that keep the picture sharp up to the viewer's minimum
    /// zoom ceiling, or as many as the pixel limit allows.
    @MainActor func sharpScale(displayScale: CGFloat) -> CGFloat {
        let full = displayScale * TranscriptImageViewerViewController.magnificationFloor
        return min(full, (Self.maximumSharpPixels / (size.width * size.height)).squareRoot())
    }

    func image(scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        let rect = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(background.cgColor)
            context.fill(rect)
            drawing.draw(in: context, centeredIn: rect, scale: size.width / drawing.size.width)
        }
    }
}

/// Draws sharp pictures off the main thread. One at a time, so closing and
/// reopening a diagram quickly never holds two large bitmaps being drawn.
private actor ChatDiagramPainter {
    static let shared = ChatDiagramPainter()

    func image(of page: ChatDiagramPage, scale: CGFloat) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return page.image(scale: scale)
    }
}
