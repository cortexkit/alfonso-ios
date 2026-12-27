import PDFKit
import UIKit

/// Which files the readers hand to PDFKit, and what PDFKit made of them.
///
/// A file counts as a PDF when its declared type is `application/pdf`, or when
/// it declares no type, or only the generic binary type, and its name ends in
/// `.pdf`. Any other declared type keeps its own reader, whatever the name.
/// Either way the bytes must start like a PDF (`%PDF-`) before PDFKit sees
/// them: bytes that don't are read as whatever the rest of `DocumentReading`
/// makes of them, so a mislabelled picture or text file isn't parsed as a PDF.
enum PDFReading {
    static let unreadableTitle = String(localized: .Pages.pdfUnreadable)
    static let lockedTitle = String(localized: .Pages.pdfPassword)

    /// `application/pdf`, in any letter case, with or without parameters.
    static func isDeclared(mime: String) -> Bool {
        essence(of: mime) == "application/pdf"
    }

    /// A type that says nothing about the file: none at all, or the generic
    /// binary type a producer sends when it doesn't know the type.
    static func isUntyped(mime: String) -> Bool {
        let essence = essence(of: mime)
        return essence.isEmpty || essence == "application/octet-stream"
    }

    /// A file name or path ending in `.pdf`, in any letter case.
    static func isNamed(_ name: String) -> Bool {
        ComputerPath(name).fileExtension.lowercased() == "pdf"
    }

    /// The `%PDF-` header. PDF readers accept it anywhere in the first 1,024
    /// bytes, since some producers put a few bytes before it.
    static func hasSignature(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    /// How a file declared or named as a PDF is drawn: the PDF reader for
    /// bytes with the PDF header, the unreadable-PDF notice when there are no
    /// bytes, and nil for bytes that aren't a PDF, which the caller reads as
    /// it would any other file.
    static func reading(of data: Data?) -> DocumentReading? {
        guard let data, !data.isEmpty else { return .undecodablePDF }
        return hasSignature(data) ? .pdf(data) : nil
    }

    private static func essence(of mime: String) -> String {
        (mime.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// What opening the bytes produced.
    enum Opening: Sendable {
        case document(DocumentHandle)
        case unreadable
        case locked
    }

    /// PDFKit doesn't mark its document Sendable. `PDFOpener` creates it and
    /// hands it over here; from then on only the main actor touches it.
    struct DocumentHandle: @unchecked Sendable {
        let document: PDFDocument
    }
}

/// Opens PDF bytes away from the main thread.
protocol PDFDocumentOpening: Sendable {
    /// What the bytes open as, or nil when the calling task was cancelled
    /// before the parse began.
    func open(_ data: Data) async -> PDFReading.Opening?
}

/// The app's PDF opener. Being one actor, it parses one PDF at a time, so
/// readers swiped past while a parse runs queue behind it rather than parsing
/// alongside it, and an open whose reader has gone by the time its turn comes
/// never starts. A parse that has begun runs to the end, since PDFKit's
/// initializer can't be interrupted; its reader drops the result. Pages are
/// not drawn here: PDFKit draws each one only when it scrolls into view.
actor PDFOpener: PDFDocumentOpening {
    static let shared = PDFOpener()

    func open(_ data: Data) -> PDFReading.Opening? {
        guard !Task.isCancelled else { return nil }
        guard PDFReading.hasSignature(data) else { return .unreadable }
        guard let document = PDFDocument(data: data) else { return .unreadable }
        // An encrypted PDF with an empty password is unlocked already; any
        // other password would need asking for, which the reader doesn't do.
        if document.isLocked { return .locked }
        guard document.pageCount > 0 else { return .unreadable }
        return .document(PDFReading.DocumentHandle(document: document))
    }
}

/// The PDF reader both full-screen readers show: the ask attachment pager
/// (`AskAttachmentPageController`) and the document reader a chat link or an
/// artifact opens (`DocumentReaderPage`).
///
/// It is read-only. Pages scroll continuously downwards on the reader's paper,
/// first fitted to the width, and pinch to zoom. A link to a place in the same
/// PDF still works; a link to a web address, another file or a form action does
/// nothing, and form fields can't be filled in. The PDF is parsed off the main
/// thread (`PDFOpener`) while the reader is in a window, which includes a
/// neighbouring page the attachment pager keeps mounted. Taken out of the
/// window before the PDF opens, the reader stops waiting for it and opens it
/// again when it returns; once open, the PDF stays for its return, as from
/// a screen that covered it.
final class PDFReaderSurface: UIView, PDFViewDelegate {
    enum Phase: Equatable {
        case opening, shown, unreadable, locked
    }

    /// The most a page can be magnified, as a multiple of its fitted size.
    static let maximumZoom: CGFloat = 5

    private let data: Data
    private let opener: any PDFDocumentOpening
    private(set) var phase: Phase = .opening
    private(set) var pdfView: ReadOnlyPDFView?
    private var notice: AskAttachmentMessage?
    /// The open in progress, if any.
    private(set) var opening: Task<Void, Never>?
    /// Counts opens started, so a result from an earlier one is never shown.
    private var openings = 0
    /// The scale that fits a page to `fittedWidth`; zero until a fit succeeds.
    private(set) var fittedScale: CGFloat = 0
    /// The width the pages were last fitted to; zero until a fit succeeds.
    private var fittedWidth: CGFloat = 0

    init(data: Data, opener: any PDFDocumentOpening = PDFOpener.shared) {
        self.data = data
        self.opener = opener
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.paper
        // While the reader has no size the PDF keeps its last frame; it
        // mustn't show outside the reader meanwhile.
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    /// Lets go of the PDF as soon as the reader goes. PDFKit's view can outlive
    /// the reader for a while, finishing work on its own queues, and it would
    /// hold the whole document until then.
    isolated deinit {
        opening?.cancel()
        pdfView?.document = nil
    }

    /// Detach the document before the pager removes its page, since UIKit and
    /// PDFKit can keep the views alive after removal.
    func discardForEviction() {
        opening?.cancel()
        opening = nil
        guard let view = pdfView else { return }
        NotificationCenter.default.removeObserver(self, name: .PDFViewVisiblePagesChanged, object: view)
        view.document = nil
        view.removeFromSuperview()
        pdfView = nil
    }

    /// The notice for a PDF with no bytes to open, shown without a surface.
    static func unreadableNotice() -> AskAttachmentMessage {
        AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Pages.symbolWarning), title: PDFReading.unreadableTitle)
    }

    /// Whether the pages are at the scale that fits them to the width.
    var isFitted: Bool {
        guard let pdfView, fittedScale > 0 else { return true }
        return abs(pdfView.scaleFactor - fittedScale) < 0.001
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            // Off screen before the PDF opened: stop waiting for it. An open
            // PDF is kept, since the reader may only be covered for a while.
            opening?.cancel()
            opening = nil
            return
        }
        // Parse only while the reader is in a window; a surface that is built
        // and dropped never parses its PDF.
        guard phase == .opening, opening == nil else { return }
        openings += 1
        let attempt = openings
        opening = Task { [weak self, data, opener] in
            let opened = await opener.open(data)
            guard let self, !Task.isCancelled, attempt == openings, let opened else { return }
            opening = nil
            show(opened)
        }
    }

    private func show(_ opened: PDFReading.Opening) {
        switch opened {
        case .document(let handle): mount(handle.document)
        case .unreadable:
            phase = .unreadable
            install(Self.unreadableNotice())
        case .locked:
            phase = .locked
            install(AskAttachmentMessage(symbol: "lock", symbolLabel: String(localized: .Pages.symbolLocked), title: PDFReading.lockedTitle))
        }
    }

    private func install(_ message: AskAttachmentMessage) {
        notice = message
        addSubview(message)
        setNeedsLayout()
    }

    private func mount(_ document: PDFDocument) {
        let view = ReadOnlyPDFView(frame: .zero)
        view.delegate = self
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        // PDFKit's own first fit opens on the top of the first page; setting a
        // scale itself zooms about the middle, which on a wide reader hides the
        // top of the page. The first `fit` adopts that scale and turns this off.
        view.autoScales = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.document = document
        NotificationCenter.default.addObserver(self, selector: #selector(visiblePagesChanged),
                                               name: .PDFViewVisiblePagesChanged, object: view)
        addSubview(view)
        pdfView = view
        phase = .shown
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        notice?.frame = bounds
        guard let pdfView else { return }
        // A container can pass through no width or height while it changes;
        // there is nothing to fit to then, so nothing changes until it has a
        // size again.
        guard bounds.width > 0, bounds.height > 0 else { return }
        // A layout that keeps the fitted width, such as a taller or shorter
        // reader, keeps the scale and the place in the PDF.
        guard bounds.width != fittedWidth else {
            pdfView.frame = bounds
            return
        }
        // A new width fits the pages to it again, keeping any zoom as the
        // same multiple of the fitted size and the same place in the PDF.
        let zoom = fittedScale > 0 ? pdfView.scaleFactor / fittedScale : 1
        let place = fittedScale > 0 ? viewportTop() : nil
        pdfView.frame = bounds
        guard fit(zoom: zoom) else { return }
        if let place { keep(place) }
        disarm(pdfView.visiblePages)
    }

    /// A point of a page and where it sat in the reader.
    private struct Place {
        let page: PDFPage
        let point: CGPoint
        let shownAt: CGPoint
    }

    /// The point of the PDF at the top centre of the reader. Above the first
    /// page that is a point in the margin over it, so the top of the PDF stays
    /// the top.
    private func viewportTop() -> Place? {
        guard let pdfView else { return nil }
        let shownAt = CGPoint(x: pdfView.bounds.midX, y: 0)
        guard let page = pdfView.page(for: shownAt, nearest: true) else { return nil }
        return Place(page: page, point: pdfView.convert(shownAt, to: page), shownAt: shownAt)
    }

    /// Scrolls so `place` is back at the height it was shown at, and centred
    /// across, within the scrollable range. PDFKit's own `currentDestination`
    /// and `go(to:)` round trip can land a page away, notably from the very
    /// top, so the PDF's scroll view is moved directly; without one, `go(to:)`
    /// is the fallback.
    private func keep(_ place: Place) {
        guard let pdfView else { return }
        guard let scroll = Self.scrollView(in: pdfView) else {
            pdfView.go(to: PDFDestination(page: place.page, at: place.point))
            return
        }
        pdfView.layoutIfNeeded()
        let now = pdfView.convert(place.point, from: place.page)
        let inset = scroll.adjustedContentInset
        let lowest = CGPoint(x: -inset.left, y: -inset.top)
        let highest = CGPoint(x: max(lowest.x, scroll.contentSize.width - scroll.bounds.width + inset.right),
                              y: max(lowest.y, scroll.contentSize.height - scroll.bounds.height + inset.bottom))
        let wanted = CGPoint(x: scroll.contentOffset.x + now.x - pdfView.bounds.midX,
                             y: scroll.contentOffset.y + now.y - place.shownAt.y)
        scroll.contentOffset = CGPoint(x: min(max(wanted.x, lowest.x), highest.x),
                                       y: min(max(wanted.y, lowest.y), highest.y))
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        for subview in view.subviews {
            if let scroll = subview as? UIScrollView { return scroll }
            if let scroll = scrollView(in: subview) { return scroll }
        }
        return nil
    }

    /// Fits the pages to the current width, keeping `zoom` as a multiple of
    /// the fit. Nothing is recorded unless PDFKit reports a usable fit.
    private func fit(zoom: CGFloat) -> Bool {
        guard let pdfView else { return false }
        pdfView.layoutIfNeeded()
        let fitted = pdfView.scaleFactorForSizeToFit
        guard fitted > 0, fitted.isFinite else { return false }
        fittedScale = fitted
        fittedWidth = bounds.width
        // Move whichever bound keeps the minimum below the maximum throughout.
        let largest = fitted * Self.maximumZoom
        if largest >= pdfView.minScaleFactor {
            pdfView.maxScaleFactor = largest
            pdfView.minScaleFactor = fitted
        } else {
            pdfView.minScaleFactor = fitted
            pdfView.maxScaleFactor = largest
        }
        pdfView.autoScales = false
        pdfView.scaleFactor = fitted * min(max(zoom, 1), Self.maximumZoom)
        return true
    }

    /// Back to the fitted scale at the same place, as a page left in the
    /// attachment pager does, so it pages sideways again on return.
    func returnToFit() {
        guard let pdfView, !isFitted else { return }
        let place = viewportTop()
        pdfView.scaleFactor = fittedScale
        if let place { keep(place) }
    }

    @objc private func visiblePagesChanged() {
        disarm(pdfView?.visiblePages ?? [])
    }

    /// Makes each page's form fields read-only and drops every link action that
    /// leaves the PDF, before the page can be tapped. Only pages that have come
    /// into view are touched, so a long PDF isn't walked page by page.
    private func disarm(_ pages: [PDFPage]) {
        for page in pages {
            for annotation in page.annotations {
                Self.disarm(annotation)
            }
        }
    }

    static func disarm(_ annotation: PDFAnnotation) {
        if annotation.type?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Widget", !annotation.isReadOnly {
            annotation.isReadOnly = true
        }
        if annotation.url != nil { annotation.url = nil }
        if let action = annotation.action, !ReadOnlyPDFView.isPageMove(action) {
            annotation.action = nil
        }
    }

    // PDFKit's default for a tapped web link opens it in another app; for a
    // link to another PDF file, it would ask the delegate to open that file.
    // The reader does neither.
    nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}

    nonisolated func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}
}

/// PDFKit's view with the text selection menu cut down to Copy, so a selection
/// can't be shared, looked up, translated or searched on the web.
final class ReadOnlyPDFView: PDFView {
    /// Named actions include Print and Find as well as page navigation.
    /// Apply the same rule to a tap even if PDFKit hasn't yet reported that
    /// the page containing the annotation is visible.
    static func isPageMove(_ action: PDFAction) -> Bool {
        if action is PDFActionGoTo { return true }
        guard let named = action as? PDFActionNamed else { return false }
        switch named.name {
        case .nextPage, .previousPage, .firstPage, .lastPage, .goBack, .goForward: return true
        default: return false
        }
    }

    override func perform(_ action: PDFAction) {
        guard Self.isPageMove(action) else { return }
        super.perform(action)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard action == #selector(UIResponderStandardEditActions.copy(_:)) else { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        for menu: UIMenu.Identifier in [.share, .lookup, .learn] {
            builder.remove(menu: menu)
        }
    }
}
