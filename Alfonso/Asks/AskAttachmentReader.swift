import Observation
import SubcChatAskSupport
import UIKit

/// One file attached to an ask, opened to fill the screen.
struct OpenAskAttachment: Identifiable {
    let ref: AskAttachmentRef
    let title: String
    let mime: String
    /// The type and size line the attachment's row shows.
    let digest: String

    var id: AskAttachmentRef { ref }

    @MainActor
    static func files(in attachments: [AskAttachment]) -> [OpenAskAttachment] {
        attachments.compactMap { attachment in
            guard attachment.kind != AskAttachment.linkKind, let ref = AskAttachmentRef(attachment) else { return nil }
            return OpenAskAttachment(ref: ref, title: attachment.title, mime: attachment.mime,
                                     digest: AskDetailView.digestLine(attachment))
        }
    }

    @MainActor
    func page(requestID: String, client: any ManagementClient) -> PageViewModel? {
        guard PageViewModel.isHTML(mime: mime, title: title) else { return nil }
        return PageViewModel(ask: requestID, attachment: ref, client: client)
    }
}

/// What the document reader shows for one fetch state: the document drawn the
/// way its reader needs it, or a line saying why it can't be.
///
/// Markdown is rendered, since a report or draft written as markdown reads as
/// prose, not as its syntax. Plain text wraps. Diffs, logs and structured text
/// keep their lines and scroll sideways, because wrapping them changes the
/// columns a reader is comparing. A file opened from a chat link reads as
/// source, with line numbers, at the line the link names.
enum DocumentReading: Equatable {
    case loading
    case markdown(String)
    case columnar(String)
    case plain(String)
    /// A text file shown as an editor shows it, opened at `line` when the
    /// link named one.
    case source(String, line: Int?)
    case image(Data)
    /// Bytes that start like a PDF. `PDFReaderSurface` parses them off the
    /// main thread and says there when they can't be opened.
    case pdf(Data)
    case undecodableText
    case undecodableImage
    /// A PDF that came with no bytes to open.
    case undecodablePDF
    /// A type the phone doesn't draw, named by its type and size line rather
    /// than fed to a renderer whose assumptions could hide or corrupt it.
    case unknown(digest: String)
    case failed(String?)
    case refused(String?)

    static func of(_ state: AskAttachmentFetchState?) -> DocumentReading {
        switch state {
        case .none, .loading:
            return .loading
        case let .failed(code):
            return .failed(code)
        case let .refused(code):
            return .refused(code)
        case let .loaded(payload):
            return of(mime: payload.mime, title: payload.title, data: payload.data,
                      digest: AskDetailView.digestLine(payload))
        }
    }

    /// How a fetched document with a declared type is drawn. `data` is nil
    /// when its bytes couldn't be decoded from the reply.
    static func of(mime: String, title: String, data: Data?, digest: String) -> DocumentReading {
        if PDFReading.isDeclared(mime: mime) || PDFReading.isUntyped(mime: mime) && PDFReading.isNamed(title),
           let reading = PDFReading.reading(of: data) {
            return reading
        }
        if PageViewModel.isHTML(mime: mime, title: title) {
            guard let data, let text = String(data: data, encoding: .utf8) else { return .undecodableText }
            return .source(text, line: nil)
        }
        if AskDetailView.isTextEvidence(mime: mime) {
            guard let data, let text = String(data: data, encoding: .utf8) else {
                return .undecodableText
            }
            if AskDetailView.isMarkdown(mime: mime, title: title) { return .markdown(text) }
            if AskDetailView.isColumnar(mime: mime, title: title) { return .columnar(text) }
            return .plain(text)
        }
        if AskDetailView.isImage(mime: mime) {
            guard let data, UIImage(data: data) != nil else { return .undecodableImage }
            return .image(data)
        }
        // A producer that doesn't know a file's type sends the generic binary
        // type, even for a diff or a log. Bytes that are plainly text are shown
        // as text: never rendered as markdown or HTML, so nothing in them is
        // interpreted, only displayed.
        if mime.lowercased() == "application/octet-stream", let data, let text = plainText(data) {
            if AskDetailView.isColumnar(mime: mime, title: title) || looksLikeDiff(text) { return .columnar(text) }
            return .plain(text)
        }
        return .unknown(digest: digest)
    }

    /// The text in `data` when it is valid UTF-8 with no control characters a
    /// text file wouldn't hold: tab, newline, carriage return, form feed and
    /// escape (from coloured logs) are allowed; NUL or any other one means
    /// binary.
    static func plainText(_ data: Data) -> String? {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
        let allowed: Set<UInt32> = [0x09, 0x0A, 0x0C, 0x0D, 0x1B]
        for scalar in text.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            guard allowed.contains(scalar.value) else { return nil }
        }
        return text
    }

    /// A unified diff: a `diff` header, or old and new file lines, or a hunk
    /// header at the start of a line.
    static func looksLikeDiff(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(40)
        if lines.contains(where: { $0.hasPrefix("diff --git ") || $0.hasPrefix("@@ ") }) { return true }
        return lines.contains { $0.hasPrefix("--- ") } && lines.contains { $0.hasPrefix("+++ ") }
    }

    /// Attachment reads produce source only for HTML. Its literal text, like
    /// markdown's original text, anchors notes to the bytes the phone checked.
    var attachmentReviewText: String? {
        switch self {
        case let .markdown(text), let .source(text, _): text
        default: nil
        }
    }
}

struct AskAttachmentFailure {
    let code: String?
    let canRetry: Bool

    func sentence(computerName: String?) -> String {
        if !canRetry {
            guard let code else { return String(localized: .Asks.attachmentUnopenable) }
            return ArtifactReadError.refusalSentence(code, computerName: computerName)
        }
        guard code != nil else { return String(localized: .Asks.attachmentLoadFailed) }
        return String(localized: .Asks.attachmentNotSent(computer: computerName))
    }

    func rowLine(computerName: String?) -> String {
        sentence(computerName: computerName) + (canRetry ? " " + String(localized: .Asks.attachmentRetryHint) : "")
    }

    func rowLabel(title: String) -> String {
        canRetry ? String(localized: .Asks.attachmentRetryNamed(title: title)) : title
    }
}

extension AskAttachmentFetchState {
    var failure: AskAttachmentFailure? {
        switch self {
        case .failed(let code): return AskAttachmentFailure(code: code, canRetry: true)
        case .refused(let code): return AskAttachmentFailure(code: code, canRetry: false)
        case .loading, .loaded: return nil
        }
    }
}

extension ReviewReaderModel {
    /// Notes on a question's attachment, or nil when it takes none here.
    ///
    /// It takes them when it is a stored artifact (an inline attachment has
    /// no artifact id for a review to name), the reader shows markdown or HTML source,
    /// the read confirmed its checksum (`AskAttachmentPayload.sha256`), the
    /// ask page knows the agent that asked, and its computer is known. The
    /// notes name `requestID`, the question it was opened from.
    static func forAttachment(
        _ payload: AskAttachmentPayload, ref: AskAttachmentRef, requestID: String, target: ReviewTarget?,
        client: any ManagementClient, services: ReviewServices = .shared, cache: AskAttachmentCache? = nil
    ) -> ReviewReaderModel? {
        guard case let .artifact(artifact) = ref, !requestID.isEmpty, let sha256 = payload.sha256,
              let target, let computer = client.computerID,
              let text = DocumentReading.of(
                  mime: payload.mime, title: payload.title, data: payload.data,
                  digest: AskDetailView.digestLine(payload)).attachmentReviewText
        else { return nil }
        return ReviewReaderModel(
            document: .attachment(artifact: artifact, ask: requestID), file: text, sha256: sha256,
            computerID: computer, target: target, client: client, services: services,
            parsedBlocks: cache.map { $0.blocks(for: text, computer: computer, artifact: artifact, sha256: sha256) })
    }
}

extension AskAttachmentRef {
    /// Where the computer serves this attachment's bytes: an inline attachment
    /// through its ask, so the ask's access check applies, and a stored one by
    /// its artifact id.
    func address(requestID: String) -> ArtifactAddress {
        switch self {
        case let .inline(index): .ask(requestID: requestID, index: index)
        case let .artifact(id): .artifact(id)
        }
    }
}

/// The lines of a source file the reader shows, and where its marked line is.
///
/// A file's text is drawn as one block, which takes longer to lay out the
/// longer it is, so a file of more than `limit` lines shows a window of
/// `limit` lines around the marked line, or its first `limit` lines, with a
/// note saying which.
struct SourceWindow: Equatable {
    /// The first line shown, counting from 1.
    let firstLine: Int
    let lines: [Substring]
    /// The marked line's place among `lines`, from 0, when it is shown.
    let markedIndex: Int?
    /// Says which lines are shown, when not all of them are.
    let note: String?

    static let limit = 4_000

    init(text: String, line: Int?, limit: Int = SourceWindow.limit, toolFile: Bool = false) {
        let all = toolFile ? Self.fileLines(text) : text.split(separator: "\n", omittingEmptySubsequences: false)
        let count = all.count
        let marked = line.flatMap { $0 > 0 && $0 <= count ? $0 : nil }
        guard count > limit else {
            firstLine = 1
            lines = all
            markedIndex = marked.map { $0 - 1 }
            note = nil
            return
        }
        // Around the marked line, a little more after it than before, since a
        // linked line usually starts what the reader came to read.
        let start = marked.map { min(max(1, $0 - limit / 4), count - limit + 1) } ?? 1
        firstLine = start
        lines = Array(all[(start - 1)..<(start - 1 + limit)])
        markedIndex = marked.map { $0 - start }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        func number(_ value: Int) -> String { formatter.string(from: NSNumber(value: value)) ?? String(value) }
        note = String(localized: .Asks.attachmentLineRange(first: number(start), last: number(start + limit - 1), total: number(count)))
    }

    /// File tools number LF and CRLF lines alike and do not count a line
    /// ending at EOF as another line.
    private static func fileLines(_ text: String) -> [Substring] {
        guard !text.isEmpty else { return [] }
        let endsLine: (Character) -> Bool = { $0 == "\n" || $0 == "\r\n" }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: endsLine)
        if let last = text.last, endsLine(last) { lines.removeLast() }
        return lines
    }

    static func locate(in text: String, line: Int?, foundText: String?) -> (line: Int?, changed: Bool, count: Int) {
        let lines = fileLines(text)
        guard let line, line > 0 else { return (nil, false, lines.count) }
        let fallback = lines.isEmpty ? nil : min(line, lines.count)
        guard let foundText else { return (fallback, false, lines.count) }
        let expected = trimmedEnd(foundText[...]).utf8
        func matches(_ line: Int) -> Bool {
            line > 0 && line <= lines.count && trimmedEnd(lines[line - 1]).utf8.elementsEqual(expected)
        }
        if matches(line) { return (line, false, lines.count) }
        for distance in 1...200 {
            // Read in file order when two copies are equally close.
            if line > distance, matches(line - distance) { return (line - distance, false, lines.count) }
            if line <= Int.max - distance, matches(line + distance) { return (line + distance, false, lines.count) }
        }
        return (fallback, true, lines.count)
    }

    private static func trimmedEnd(_ text: Substring) -> Substring {
        guard let end = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return text[...end]
    }

    /// The line numbers, one per line, right-aligned to the widest.
    var numbers: String {
        let last = firstLine + lines.count - 1
        let width = String(last).count
        return (firstLine...max(firstLine, last)).prefix(lines.count).map {
            String(repeating: " ", count: width - String($0).count) + String($0)
        }.joined(separator: "\n")
    }
}

final class ZoomingImageScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // At the fitted scale the image view follows the reader's size; once
        // zoomed, the scroll view's transform owns its frame.
        if zoomScale == minimumZoomScale {
            imageView.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    var horizontalOffsetRange: ClosedRange<CGFloat> {
        let first = -adjustedContentInset.left
        let last = max(first, contentSize.width - bounds.width + adjustedContentInset.right)
        return first...last
    }

    private var attachmentPager: AttachmentPagingScrollView? {
        var ancestor = superview
        while let view = ancestor {
            if let pager = view as? AttachmentPagingScrollView { return pager }
            ancestor = view.superview
        }
        return nil
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        if direction == .left || direction == .right, let attachmentPager {
            return attachmentPager.accessibilityScroll(direction)
        }
        return super.accessibilityScroll(direction)
    }

    @objc private func doubleTapped() {
        setZoomScale(zoomScale > minimumZoomScale ? minimumZoomScale : 2.5, animated: true)
    }
}

/// Full-screen reader with a stationary header and a bounded neighbourhood of pages.
final class AskAttachmentReaderController: UIViewController {
    private let reader: AskAttachmentReaderState
    private let selectionChanged: (AskAttachmentRef) -> Void
    let close: () -> Void
    private lazy var header = AskAttachmentHeader(close: close)
    private var prefetch: Task<Void, Never>?
    private var videoLoad: Task<Void, Never>?
    private var lastSelection: Int?
    private var active = false
    private lazy var pager = AttachmentPagerController(count: reader.items.count, selection: reader.index,
        select: { [weak self] in self?.select($0) }, images: reader.nearbyImages) { [reader] index in
        AskAttachmentPageController(reader: reader, index: index)
    }

    convenience init(model: AskListViewModel, requestID: String, item: OpenAskAttachment, reviewTarget: ReviewTarget? = nil,
                     items: [OpenAskAttachment] = [], computerName: String? = nil, goesWithAnswer: Bool = false,
                     selectionChanged: @escaping (AskAttachmentRef) -> Void = { _ in },
                     close: @escaping () -> Void) {
        let reader = AskAttachmentReaderState(model: model, requestID: requestID, items: items.isEmpty ? [item] : items,
                                              opening: item.ref, reviewTarget: reviewTarget, computerName: computerName)
        reader.goesWithAnswer = goesWithAnswer
        self.init(reader: reader, selectionChanged: selectionChanged, close: close)
    }

    init(reader: AskAttachmentReaderState, selectionChanged: @escaping (AskAttachmentRef) -> Void = { _ in },
         close: @escaping () -> Void = {}) {
        self.reader = reader
        self.selectionChanged = selectionChanged
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.addSubview(header)
        addChild(pager)
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !active else { return }
        active = true
        observeImages()
        updateSelection()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covering sheets belong to the reader; only removal ends its fetches.
        guard isBeingDismissed || isMovingFromParent || view.window == nil && presentingViewController == nil else { return }
        active = false
        prefetch?.cancel()
        videoLoad?.cancel()
        reader.close()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        header.frame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: 58)
        pager.view.frame = CGRect(x: safe.minX, y: header.frame.maxY, width: safe.width,
                                  height: max(0, safe.maxY - header.frame.maxY))
    }

    private func select(_ index: Int) {
        reader.select(index)
        if active { pager.update(images: reader.nearbyImages) }
        updateSelection()
    }

    private func updateSelection() {
        let index = reader.index
        guard index != lastSelection else { return }
        lastSelection = index
        header.show(reader.current, position: reader.position, move: { [weak self] distance in
            guard let self else { return false }
            return pager.move(to: reader.index + distance, animated: true)
        })
        selectionChanged(reader.current.ref)
        prefetch?.cancel()
        prefetch = Task { [reader] in await reader.prefetch() }
        videoLoad?.cancel()
        let owned = reader.page(at: index)
        let item = reader.items[index]
        if VideoPlayerModel.isVideo(mime: item.mime, title: item.title) {
            videoLoad = Task { [reader] in await owned.loadVideo { reader.index == index } }
        } else {
            owned.openDocument()
            // A current page and its neighbours share the same in-flight fetch.
            // Opening a previously failed current page still tries again.
            Task { [reader] in await reader.fetch(index) }
        }
    }

    private func observeImages() {
        guard active else { return }
        let images = withObservationTracking { reader.nearbyImages } onChange: { [weak self] in
            Task { @MainActor in self?.observeImages() }
        }
        pager.update(images: images)
    }
}
