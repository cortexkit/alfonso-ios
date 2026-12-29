import Observation
import UIKit

/// Review content shared by the document page and the attachment pager. The parent owns the reader chrome.
final class ReviewReaderSurface: UIViewController, UIScrollViewDelegate {
    private enum Sheet {
        case compose(ReviewNoteDraft)
        case list
        case thread(String)
        case version(Int, focus: ClosedRange<Int>?)
    }

    /// What the document shows of a draft. Its words aren't shown there, so
    /// typing in a note never redraws the page behind it.
    private struct DraftMark: Equatable {
        let id: String
        let kind: ReviewNoteKind
        let anchor: ReviewAnchor?

        init(_ draft: ReviewNoteDraft) {
            id = draft.clientNoteId
            kind = draft.kind
            anchor = draft.anchor
        }
    }

    private struct Input: Equatable {
        let notes: [ReviewNote]
        let drafts: [DraftMark]
        let edits: ReviewThreadEdits
        let issue: ReviewDraftIssue?
        let history: ReviewHistory?
        let phase: ReviewReaderModel.Phase
        let sending: ReviewReaderModel.Sending
    }

    let model: ReviewReaderModel
    private let source: Bool
    private let clock: ReviewMinuteClock
    private lazy var markdown = ReviewMarkdownGeometry(blocks: model.blocks, text: model.file) { [weak self] item, width, height, category in
        guard let self else { return UIView() }
        return ReviewableMarkdownRows(model: model, marks: marks, note: { [weak self] in self?.write($0, $1) },
                                      openMark: { [weak self] in self?.open($0) })
            .draw(item, width: width, height: height, category: category)
    }
    private let literal = UIScrollView()
    private let literalContent = UIView()
    private var literalText: ReviewableSourceView?
    /// A note's number beside the source, where its passage begins in the text,
    /// and the paper behind it that keeps it readable over long lines.
    private struct SourceNumber {
        let dot: ReviewNoteDot
        let paper: UIView
        let start: Int
    }
    private var sourceNumbers: [SourceNumber] = []
    private var historyStrip: ReviewVersionStrip?
    private var notice: ReviewRow?
    private var noticeView: UIView?
    private var noticeWidth: CGFloat?
    private var noticeCategory: UIContentSizeCategory?
    private var literalCenteredOffset: CGFloat = 0
    private var notesBar: ReviewNotesBar?
    private var chromeChanged = true
    private var chromeWidth: CGFloat?
    private var chromeCategory: UIContentSizeCategory?
    private var marksChanged = false
    private var marks: [ReviewMark] = []
    private var input: Input?
    private var opening: Task<Void, Never>?
    private weak var shownSheet: UIViewController?
    private var visible = false
    private var appActive = false

    var snapshotsApplied: Int { source ? 0 : markdown.list.snapshotsApplied }
    var cellsConfigured: Int { source ? 0 : markdown.list.rowsConfigured }
    private(set) var viewsConfigured = 0
    #if DEBUG
    var markdownLayoutComplete: Bool { !source && markdown.complete }
    var markdownFirstRowsMeasured: Int { source ? 0 : markdown.firstRowsMeasured }
    #endif

    init(model: ReviewReaderModel, source: Bool, clock: ReviewMinuteClock = .init()) {
        self.model = model
        self.source = source
        self.clock = clock
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { opening?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        if source {
            literal.contentInsetAdjustmentBehavior = .never
            literal.delegate = self
            literal.addSubview(literalContent)
            view.addSubview(literal)
        } else {
            view.addSubview(markdown.list)
        }
        // Both readers measure their rows and notice at the text size.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: ReviewReaderSurface, _) in
            controller.view.setNeedsLayout()
        }
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutReader()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !visible else { return }
        visible = true
        appActive = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        updatePresentation()
        openReview()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard visible else { return }
        visible = false
        NotificationCenter.default.removeObserver(self)
        opening?.cancel()
        opening = nil
        updatePresentation()
        try? model.finishSaving()
    }

    @objc private func didBecomeActive() { appActive = true; updatePresentation() }
    @objc private func willResignActive() { appActive = false; updatePresentation() }
    @objc private func didEnterBackground() { try? model.finishSaving() }

    private func updatePresentation() {
        model.setPresentation(visible: visible, active: appActive)
        if visible && appActive { historyStrip?.start() }
        else { historyStrip?.stop() }
    }

    private func openReview() {
        opening?.cancel()
        opening = Task { [model] in await model.open() }
    }

    func refresh() {
        let fresh = withObservationTracking {
            Input(notes: model.review?.notes ?? [], drafts: model.drafts.map(DraftMark.init), edits: model.threadEdits, issue: model.itemIssue,
                  history: model.history, phase: model.phase, sending: model.sending)
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        guard fresh != input else { return }
        let previous = input
        input = fresh
        let notesChanged = previous?.notes != fresh.notes || previous?.drafts != fresh.drafts
        if notesChanged {
            marks = ReviewReaderModel.marks(file: model.file, notes: fresh.notes, drafts: model.drafts)
            updatePassages()
        }
        let historyWasShown = historyStrip != nil
        if previous?.history != fresh.history { updateHistory(fresh.history) }
        if previous?.phase != fresh.phase {
            let hadNotice = notice != nil
            notice = noticeRow(fresh.phase)
            chromeChanged = chromeChanged || hadNotice || notice != nil
            noticeWidth = nil
            noticeCategory = nil
            noticeView?.removeFromSuperview()
            noticeView = nil
        }
        chromeChanged = chromeChanged || historyWasShown != (historyStrip != nil)
        if notesChanged || previous?.sending != fresh.sending || previous?.edits != fresh.edits || previous?.issue != fresh.issue {
            notesBar?.removeFromSuperview()
            notesBar = nil
            if !marks.isEmpty || !fresh.edits.isEmpty || fresh.sending != .idle {
                let bar = ReviewNotesBar(model: model, marks: marks, sending: fresh.sending) { [weak self] in self?.open(.list) }
                notesBar = bar
                view.addSubview(bar)
            }
            viewsConfigured += 1
        }
        view.setNeedsLayout()
    }

    private func updatePassages() {
        let write: (ReviewNoteKind, MarkdownAnchor) -> Void = { [weak self] in self?.write($0, $1) }
        if source {
            if let literalText {
                let selection = literalText.selectedRange
                literalText.attributedText = ReviewableSourceView.drawn(file: model.file, marks: marks)
                literalText.selectedRange = selection
            } else {
                let text = ReviewableSourceView(model: model, marks: marks, note: write)
                literalText = text
                literalContent.addSubview(text)
            }
            drawSourceNumbers()
            viewsConfigured += 1
        } else {
            marksChanged = true
        }
    }

    private func drawSourceNumbers() {
        for number in sourceNumbers {
            number.paper.removeFromSuperview()
            number.dot.removeFromSuperview()
        }
        sourceNumbers = marks.compactMap { mark in
            guard let bytes = mark.byteRange, let range = ReviewableSourceView.textRange(bytes: bytes, file: model.file) else { return nil }
            let paper = UIView(frame: CGRect(x: 0, y: 0, width: ReviewNoteMargin.side + 2, height: ReviewNoteMargin.side + 2))
            paper.backgroundColor = PaperPalette.paper
            paper.layer.cornerRadius = paper.bounds.width / 2
            paper.isUserInteractionEnabled = false
            let dot = ReviewNoteDot(mark: mark, size: ReviewNoteMargin.side) { [weak self] in self?.open(mark) }
            literalContent.addSubview(paper)
            literalContent.addSubview(dot)
            return SourceNumber(dot: dot, paper: paper, start: range.location)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { keepSourceNumbersInView() }

    private func updateHistory(_ history: ReviewHistory?) {
        if let history, history.versions.count > 1 {
            if historyStrip == nil {
                let strip = ReviewVersionStrip(clock: clock) { [weak self] version in self?.open(.version(version.id, focus: nil)) }
                historyStrip = strip
                if source { literalContent.addSubview(strip) }
                if visible && appActive { strip.start() }
            }
            historyStrip?.apply(history)
        } else {
            historyStrip?.stop()
            historyStrip?.removeFromSuperview()
            historyStrip = nil
        }
    }
}

private extension ReviewReaderSurface {
    func layoutReader() {
        let bounds = view.bounds
        let barWidth = max(1, bounds.width - 32)
        let bottom = notesBar.map { $0.height(at: barWidth, category: traitCollection.preferredContentSizeCategory) + 8 } ?? 0
        notesBar?.frame = CGRect(x: 16, y: bounds.height - bottom, width: barWidth, height: bottom - 8)
        if source {
            literal.frame = bounds
            literal.contentInset.bottom = bottom
            literal.verticalScrollIndicatorInsets.bottom = bottom
            layoutLiteral()
        } else {
            let list = markdown.list
            list.setFrameKeepingBounce(bounds)
            list.contentInset.bottom = bottom
            list.verticalScrollIndicatorInsets.bottom = bottom
            let category = traitCollection.preferredContentSizeCategory
            let width = bounds.width
            let replace = width > 40 && (chromeChanged || chromeWidth != width || chromeCategory != category)
            if replace {
                chromeWidth = width
                chromeCategory = category
                chromeChanged = false
                markdown.setChrome(markdownChrome(width: width, category: category))
            }
            markdown.updateViewport()
            if marksChanged, !replace {
                let visible = list.indexPathsForVisibleItems
                if !visible.isEmpty { UIView.performWithoutAnimation { list.reloadItems(at: visible) } }
            }
            marksChanged = false
        }
    }

    func markdownChrome(width: CGFloat, category: UIContentSizeCategory) -> [ChatSideRow] {
        let margin = ReviewableMarkdownRows.margin
        let insets = UIEdgeInsets(top: 0, left: margin, bottom: 0, right: margin)
        var rows = [ChatSideRow(id: "review-top", height: 8, makeView: nil)]
        if let historyStrip {
            let row = ReviewRow { _, _ in ReviewVersionStrip.height } make: { _, _ in historyStrip }.inset(insets)
            rows.append(ChatSideRow(id: "review-history", height: ReviewVersionStrip.height) { row.make(width, category) })
        }
        if let notice {
            let row = notice.inset(insets)
            rows.append(ChatSideRow(id: "review-notice", height: row.measure(width, category)) { row.make(width, category) })
        }
        return rows
    }

    func layoutLiteral() {
        let margin = ReviewableMarkdownRows.margin
        let width = ReviewableSourceView.width(file: model.file, atLeast: max(320, literalNoticeWidth()))
        let category = traitCollection.preferredContentSizeCategory
        var y: CGFloat = 18
        if let historyStrip {
            historyStrip.frame = CGRect(x: margin, y: y, width: width, height: ReviewVersionStrip.height)
            y += ReviewVersionStrip.height + 12
        }
        if let notice {
            // The notice's view is built for one width and text size.
            if noticeWidth != width || noticeCategory != category {
                noticeView?.removeFromSuperview()
                let content = notice.make(width, category)
                literalContent.addSubview(content)
                noticeView = content
                noticeWidth = width
                noticeCategory = category
            }
            let height = notice.measure(width, category)
            noticeView?.frame = CGRect(x: margin, y: y, width: width, height: height)
            y += height + 12
        }
        if let literalText {
            let height = ceil(literalText.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            literalText.frame = CGRect(x: margin, y: y, width: width, height: height)
            let lines = sourceNumbers.map { y + (literalText.middle(ofLineAt: $0.start) ?? ReviewNoteMargin.top) }
            for (number, top) in zip(sourceNumbers, ReviewNoteMargin.places(beside: lines)) { number.dot.frame.origin.y = top }
            y += height
        }
        literalContent.accessibilityElements = [historyStrip as UIView?, noticeView].compactMap { $0 } + sourceNumbers.map(\.dot)
            + [literalText as UIView?].compactMap { $0 }
        let content = CGSize(width: width + 2 * margin, height: y + 18)
        let available = CGSize(width: literal.bounds.width,
            height: literal.bounds.height - literal.contentInset.bottom - (notesBar == nil ? 0 : 8))
        let x = max(0, (available.width - content.width) / 2)
        let top = max(0, (available.height - content.height) / 2)
        // Lines a little wider than the screen would push the numbers onto the
        // text, so such a page starts at its left edge once it has notes.
        let overflow = max(0, (content.width - available.width) / 2)
        let centeredOffset = sourceNumbers.isEmpty || overflow > margin ? overflow : 0
        let wasCentered = abs(literal.contentOffset.x - literalCenteredOffset) < 1
        literalContent.frame = CGRect(origin: CGPoint(x: x, y: top), size: content)
        literal.contentSize = CGSize(width: max(available.width, content.width), height: max(available.height, content.height))
        // A short source page starts centered. If a wide notice arrives, keep
        // it centered too, unless the reader already moved sideways.
        if wasCentered && literal.contentOffset.x != centeredOffset { literal.contentOffset.x = centeredOffset }
        literalCenteredOffset = centeredOffset
        keepSourceNumbersInView()
    }

    /// Source lines run past the screen, so the numbers stay at its left edge
    /// while the text moves sideways under them.
    func keepSourceNumbersInView() {
        let x = max(0, literal.contentOffset.x - literalContent.frame.minX) + 2
        for number in sourceNumbers {
            number.dot.frame.origin.x = x
            number.paper.center = number.dot.center
        }
    }

    var retryFont: UIFont { PaperText.font(12, weight: .semibold, design: .rounded, monoDigits: true) }

    func failedCopy(_ reason: String) -> String { String(localized: .Reviews.notesNotChecked) + " " + reason }

    func literalNoticeWidth() -> CGFloat {
        func width(_ text: String, font: UIFont = reviewMetaFont) -> CGFloat {
            PaperText.size(text, font: font, width: .greatestFiniteMagnitude, wraps: false).width
        }
        switch model.phase {
        case let .failed(reason): return width(failedCopy(reason)) + 8 + width(String(localized: .Reviews.tryAgain), font: retryFont)
        case let .declined(reason): return width(reason)
        case .unavailable: return width(String(localized: .Reviews.notesUnreadable))
        case .checking, .ready: return 0
        }
    }

    func noticeRow(_ phase: ReviewReaderModel.Phase) -> ReviewRow? {
        switch phase {
        case let .failed(reason):
            let message = ReviewRow.label(failedCopy(reason), font: reviewMetaFont, color: PaperPalette.inkSoft)
            let font = retryFont
            let widthOfButton = PaperText.size(String(localized: .Reviews.tryAgain), font: font, width: .greatestFiniteMagnitude).width
            let retry = ReviewActionRow.inline(String(localized: .Reviews.tryAgain), font: font) { [weak self] in self?.openReview() }
            return ReviewRow { width, category in
                max(message.measure(width - widthOfButton - 8, category), retry.measure(widthOfButton, category))
            } make: { width, category in
                let container = UIView()
                let label = message.make(width - widthOfButton - 8, category)
                let button = retry.make(widthOfButton + 1, category)
                label.frame.origin.y = max(0, (button.frame.height - label.frame.height) / 2)
                button.frame.origin = CGPoint(x: label.frame.maxX + 8, y: max(0, (label.frame.height - button.frame.height) / 2))
                container.addSubview(label)
                container.addSubview(button)
                return container
            }
        case .unavailable:
            return .label(String(localized: .Reviews.notesUnreadable), font: reviewMetaFont, color: PaperPalette.inkSoft)
        case let .declined(reason):
            return .label(reason, font: reviewMetaFont, color: PaperPalette.inkSoft)
        case .checking, .ready:
            return nil
        }
    }

    func write(_ kind: ReviewNoteKind, _ anchor: MarkdownAnchor) {
        guard model.canWrite, let fileAnchor = try? ReviewAnchor(file: anchor) else { return }
        var draft = ReviewNoteDraft(kind: kind)
        draft.anchor = fileAnchor
        if kind == .change { draft.replacement = anchor.exact }
        open(.compose(draft))
    }

    func open(_ mark: ReviewMark) {
        switch mark.source {
        case let .draft(drawn):
            // The page's marks aren't redrawn as a note's words change, so the
            // words come from the model.
            let draft = model.drafts.first { $0.clientNoteId == drawn.clientNoteId } ?? drawn
            open(model.canWrite ? .compose(draft) : .list)
        case let .sent(note): open(.thread(note.id))
        }
    }

    private func open(_ sheet: Sheet) {
        if shownSheet?.presentingViewController == nil { shownSheet = nil }
        guard view.window != nil, shownSheet == nil else { return }
        let close: () -> Void = { [weak self] in self?.shownSheet?.dismiss(animated: true) }
        let controller: UIViewController
        let detents: [UISheetPresentationController.Detent]
        switch sheet {
        case let .compose(draft):
            controller = ReviewNoteComposer(model: model, draft: draft, close: close)
            detents = [.medium(), .large()]
        case .list:
            controller = ReviewNotesList(model: model, openMark: { [weak self] mark in
                self?.followSheet { $0.open(mark) }
            }, close: close)
            detents = [.large()]
        case let .thread(note):
            controller = ReviewNoteThread(model: model, noteID: note, close: close, showOrigin: { [weak self] origin in
                self?.followSheet { $0.open(.version(origin.version.id, focus: origin.lines)) }
            })
            detents = [.large()]
        case let .version(id, focus):
            controller = ReviewVersionPage(model: model, versionID: id, focus: focus, close: close, clock: clock)
            detents = [.large()]
        }
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = detents
        shownSheet = controller
        present(controller, animated: true)
    }

    /// Closes the sheet and does `action` once it's gone. UIKit shows no new
    /// sheet before that, and on a busy phone the closing takes longer than
    /// its animation.
    func followSheet(_ action: @escaping (ReviewReaderSurface) -> Void) {
        guard let shownSheet, let presenter = shownSheet.presentingViewController else { return action(self) }
        guard !shownSheet.isBeingDismissed else { return }
        presenter.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            // UIKit can retain the dismissed controller after its animation ends.
            self.shownSheet = nil
            action(self)
        }
    }
}
