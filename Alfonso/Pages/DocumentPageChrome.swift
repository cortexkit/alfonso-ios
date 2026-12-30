import Observation
import UIKit

enum AttachmentReaderProse {
    static let body = ProseStyle(font: .systemFont(ofSize: 17), color: AgentPagePalette.UIColors.ink)
}

/// Shared frame layout for the full-screen document and video readers.
@MainActor
class DocumentPageController: UIViewController {
    private let header: AskAttachmentHeader
    private let divider = UIView()
    private let noticeWash = UIView()
    private let notice = UILabel()
    private let bottomFill = UIView()
    private var picker: PageModePickerController?
    private(set) var bodyController: UIViewController?
    private(set) var bodyView: UIView?
    private var extendsBelowSafeArea = false
    private(set) var surfacesReconfigured = 0

    init(title: String, mime: String, digest: String, backToCall: Bool = false, close: @escaping () -> Void) {
        header = AskAttachmentHeader(backToCall: backToCall, close: close)
        header.show(title: title, mime: mime, digest: digest)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        bottomFill.isUserInteractionEnabled = false
        view.addSubview(bottomFill)
        view.addSubview(header)
        notice.isHidden = true
        noticeWash.isHidden = true
        noticeWash.backgroundColor = AgentPagePalette.UIColors.amberWash
        noticeWash.layer.cornerRadius = 12
        noticeWash.layer.cornerCurve = .continuous
        noticeWash.isAccessibilityElement = false
        notice.numberOfLines = 0
        notice.textColor = AgentPagePalette.UIColors.ink
        view.addSubview(noticeWash)
        view.addSubview(notice)
        divider.backgroundColor = AgentPagePalette.UIColors.hairline
        view.addSubview(divider)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        header.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: 58)
        var top = header.frame.maxY
        if !notice.isHidden {
            notice.font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
            let width = max(1, safe.width - 64)
            let height = ceil(notice.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            notice.frame = CGRect(x: safe.minX + 32, y: top + 14, width: width, height: height)
            noticeWash.frame = notice.frame.insetBy(dx: -12, dy: -7)
            top = notice.frame.maxY + 14
        }
        let pickerHeight = picker?.height(for: safe.width) ?? 0
        picker?.view.frame = CGRect(x: safe.minX, y: top, width: safe.width, height: pickerHeight)
        let rule = 1 / max(1, view.traitCollection.displayScale)
        divider.frame = CGRect(x: safe.minX, y: top + pickerHeight, width: safe.width, height: rule)
        let bottom = extendsBelowSafeArea ? view.bounds.maxY : safe.maxY
        bottomFill.frame = CGRect(x: 0, y: safe.maxY, width: view.bounds.width, height: max(0, view.bounds.maxY - safe.maxY))
        bodyView?.frame = CGRect(x: safe.minX, y: divider.frame.maxY, width: safe.width,
                                 height: max(0, bottom - divider.frame.maxY))
        if extendsBelowSafeArea, let scroll = bodyView as? UIScrollView {
            let inset = max(0, view.bounds.maxY - safe.maxY)
            if scroll.contentInset.bottom != inset {
                scroll.contentInset.bottom = inset
                scroll.verticalScrollIndicatorInsets.bottom = inset
            }
        }
    }

    func showNotice(_ text: String?, subtitle: String?) {
        if let subtitle { header.setDigest(subtitle) }
        notice.text = text
        notice.isHidden = text == nil
        noticeWash.isHidden = text == nil
        orderAccessibility()
        view.setNeedsLayout()
    }

    func showPicker(for model: PageViewModel?) {
        guard picker?.model !== model else { return }
        remove(picker)
        picker = model.map(PageModePickerController.init(model:))
        if let picker { attach(picker) }
        orderAccessibility()
    }

    func show(_ content: UIView?, extendingScrollToBottom: Bool = false) {
        replaceBody()
        extendsBelowSafeArea = extendingScrollToBottom
        bodyView = content
        if let content { view.insertSubview(content, belowSubview: header) }
        orderAccessibility()
    }

    func show(_ controller: UIViewController, bottomColor: UIColor? = nil) {
        replaceBody()
        bottomFill.backgroundColor = bottomColor
        bodyController = controller
        bodyView = controller.view
        attach(controller)
        orderAccessibility()
    }

    private func orderAccessibility() {
        view.accessibilityElements = [header, notice.isHidden ? nil : notice, picker?.view, bodyView].compactMap { $0 }
    }

    private func replaceBody() {
        remove(bodyController)
        bodyController = nil
        bodyView?.removeFromSuperview()
        bodyView = nil
        extendsBelowSafeArea = false
        bottomFill.backgroundColor = nil
        surfacesReconfigured += 1
        view.setNeedsLayout()
    }

    private func attach(_ controller: UIViewController) {
        addChild(controller)
        view.insertSubview(controller.view, belowSubview: header)
        controller.didMove(toParent: self)
    }

    private func remove(_ controller: UIViewController?) {
        guard let controller else { return }
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }
}

/// The document's read state, or its live HTML page when Page is selected.
final class DocumentReaderPage: DocumentPageController {
    private struct Input: Equatable {
        let reading: DocumentReading
        let review: ReviewReaderModel?
        let page: PageViewModel?
        let mode: PageViewModel.Mode?
        var fileChanged = false
        var subtitle: String?

        static func == (lhs: Input, rhs: Input) -> Bool {
            guard lhs.page === rhs.page, lhs.mode == rhs.mode else { return false }
            // The page controller observes its own phase. Keep the web view alive
            // while metadata unrelated to the shown page is changing.
            if lhs.mode == .page { return true }
            return lhs.reading == rhs.reading && lhs.review === rhs.review
                && lhs.fileChanged == rhs.fileChanged && lhs.subtitle == rhs.subtitle
        }
    }

    /// Whether the notices call the document a file. One that a Fonso made or shared without a path is a document.
    private let isFile: Bool
    private let isToolFile: Bool
    private let read: () -> Input
    private let load: () async -> Void
    private var input: Input?
    private var readTask: Task<Void, Never>?

    init(model: ChatDocumentReaderModel, close: @escaping () -> Void) {
        isFile = model.isFile
        isToolFile = model.isToolFile
        read = { Input(reading: model.reading, review: model.review, page: model.page, mode: model.page?.mode,
                       fileChanged: model.fileChanged, subtitle: model.isToolFile ? model.digest : nil) }
        load = { await model.load() }
        super.init(title: model.document.title, mime: model.mime, digest: model.digest, backToCall: model.isToolFile, close: close)
    }

    #if DEBUG
    init(title: String, mime: String, digest: String, noun: String, reading: DocumentReading,
         load: @escaping () async -> Void = {}, close: @escaping () -> Void = {},
         review: ReviewReaderModel? = nil, page: PageViewModel? = nil) {
        isFile = noun == "file"
        isToolFile = false
        read = { Input(reading: reading, review: review, page: page, mode: page?.mode) }
        self.load = load
        super.init(title: title, mime: mime, digest: digest, close: close)
    }
    #endif

    required init?(coder: NSCoder) { nil }

    deinit { readTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if readTask == nil { startRead() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A screen covering the reader, such as a sheet, is not the reader
        // closing: its read carries on and its content stays as it was. Only
        // dismissal or removal, its own or a container's, ends the read.
        guard isLeaving else { return }
        readTask?.cancel()
        readTask = nil
        input?.page?.close()
    }

    /// Whether this disappearance is the reader going away: it or a container
    /// is being dismissed or taken out of its parent, such as popped from a
    /// navigation stack, or it has left the window with nothing presenting it.
    private var isLeaving: Bool {
        var controller: UIViewController? = self
        while let current = controller {
            if current.isBeingDismissed || current.isMovingFromParent { return true }
            controller = current.parent
        }
        return view.window == nil && presentingViewController == nil
    }

    func refresh() {
        let newInput = withObservationTracking(read, onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        })
        guard newInput != input else { return }
        input = newInput
        let changed = newInput.fileChanged && newInput.mode != .page
        showNotice(changed ? String(localized: .Pages.fileChangedSince) : nil, subtitle: newInput.subtitle)
        showPicker(for: newInput.page)
        if let page = newInput.page, newInput.mode == .page {
            show(PageContentController(model: page))
            return
        }
        switch newInput.reading {
        case .loading: show(AskAttachmentMessage())
        case .markdown where newInput.review != nil:
            if let review = newInput.review { show(ReviewReaderSurface(model: review, source: false)) }
        case .markdown(let text):
            let scroll = AskAttachmentMarkdownScroll(markdown: text, pagesForAccessibility: true)
            scroll.isViewportVisible = true
            show(scroll, extendingScrollToBottom: true)
        case .plain(let text): show(AskAttachmentLiteralScroll(text: text, kind: .plain, layout: .chat), extendingScrollToBottom: true)
        case .columnar(let text): show(AskAttachmentLiteralScroll(text: text, kind: .columnar, layout: .chat), extendingScrollToBottom: true)
        case .source where newInput.review != nil:
            if let review = newInput.review { show(ReviewReaderSurface(model: review, source: true)) }
        case .source(let text, let line):
            show(AskAttachmentLiteralScroll(text: text, kind: .source(line: line), layout: .chat, toolFile: isToolFile),
                 extendingScrollToBottom: true)
        case .image(let data): show(UIImage(data: data).map(ZoomingImageScrollView.init(image:)))
        case .pdf(let data): show(PDFReaderSurface(data: data))
        case .undecodablePDF: show(PDFReaderSurface.unreadableNotice())
        case .undecodableText:
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Pages.symbolWarning),
                title: isFile ? String(localized: .Pages.fileTextUndecodable) : String(localized: .Pages.documentTextUndecodable)))
        case .undecodableImage:
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Pages.symbolWarning),
                title: isFile ? String(localized: .Pages.fileImageUndecodable) : String(localized: .Pages.documentImageUndecodable)))
        case .unknown(let digest):
            show(AskAttachmentMessage(symbol: "doc", symbolLabel: String(localized: .Pages.symbolDocument),
                title: String(localized: .Pages.fileKindNotShown), detail: digest))
        case .refused(let message):
            show(AskAttachmentMessage(symbol: "nosign", symbolLabel: String(localized: .Pages.symbolStop),
                title: isFile ? String(localized: .Pages.fileCannotOpen) : String(localized: .Pages.documentCannotOpen), detail: message))
        case .failed(let message):
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Pages.symbolWarning),
                title: isFile ? String(localized: .Pages.fileNotFetched) : String(localized: .Pages.documentNotFetched),
                detail: message, retry: { [weak self] in self?.startRead() }))
        }
    }

    private func startRead() {
        readTask?.cancel()
        readTask = Task { [load] in await load() }
    }
}
