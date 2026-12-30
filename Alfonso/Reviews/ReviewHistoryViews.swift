import CryptoKit
import Observation
import UIKit

/// The words and rows the document history shows, worked out from the
/// history and the texts alone so the views only draw.
enum ReviewHistoryPresentation {
    /// A version's name in the strip: "Now" for the version shown, otherwise
    /// when its notes were sent, "Your notes · 17:16", with the day when it
    /// isn't today ("Your notes · 24 Oct at 17:16" in British English). A
    /// version whose time isn't a millisecond timestamp is named by its round.
    static func label(
        _ version: ReviewHistory.Version, isCurrent: Bool, now: Date,
        calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        if isCurrent { return String(localized: .Reviews.versionNow) }
        guard case let .milliseconds(ms) = version.createdAtMs else { return String(localized: .Reviews.versionRound(number: version.id)) }
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000)
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        style = calendar.isDate(date, inSameDayAs: now)
            ? style.hour().minute()
            : style.day().month(.abbreviated).hour().minute()
        return String(localized: .Reviews.versionYours(time: date.formatted(style)))
    }

    /// One row of a version's text or of its changes.
    enum Row: Equatable, Sendable, Identifiable {
        /// A line. `number` is its line number in the text the row belongs to:
        /// the older text for a removed line, the newer one otherwise.
        case line(kind: ReviewLineDiff.Run.Kind, number: Int, text: String)
        /// Unchanged lines left out of the changes view, `count` of them,
        /// starting at line `first` of the newer text.
        case folded(first: Int, count: Int)

        var id: String {
            switch self {
            case let .line(kind, number, _): "\(kind)-\(number)"
            case let .folded(first, count): "fold-\(first)-\(count)"
            }
        }
    }

    /// A version's text as numbered lines, split exactly as the notes' line
    /// numbers count them; nil when the text has too many lines to show.
    static func lines(of text: String) -> [Row]? {
        guard case let .compared(runs) = ReviewLineDiff.compare(text, text) else { return nil }
        return rows(runs, context: nil)
    }

    /// The changes from an older text to a newer one. Unchanged stretches
    /// keep `context` lines next to each change and fold the rest into one
    /// row. Nil when either text has too many lines to compare.
    static func changes(from older: String, to newer: String, context: Int = 3) -> [Row]? {
        guard case let .compared(runs) = ReviewLineDiff.compare(older, newer) else { return nil }
        return rows(runs, context: context)
    }

    private static func rows(_ runs: [ReviewLineDiff.Run], context: Int?) -> [Row] {
        var rows: [Row] = []
        for (index, run) in runs.enumerated() {
            let numbers = run.kind == .removed ? run.oldLines : run.newLines
            let lines = zip(numbers, run.lines).map { Row.line(kind: run.kind, number: $0, text: shortened($1.text)) }
            guard let context, run.kind == .unchanged else {
                rows += lines
                continue
            }
            // An unchanged stretch keeps lines next to a change only: none
            // before the first change, none after the last.
            let keepHead = index == 0 ? 0 : context
            let keepTail = index == runs.count - 1 ? 0 : context
            guard lines.count > keepHead + keepTail + 1 else {
                rows += lines
                continue
            }
            rows += lines.prefix(keepHead)
            let folded = lines.count - keepHead - keepTail
            rows.append(.folded(first: numbers.lowerBound + keepHead, count: folded))
            rows += lines.suffix(keepTail)
        }
        return rows
    }

    /// A line without the data of the pictures and fonts inside it, which can be megabytes. Their size and the start of their digest stand
    /// there, so another picture of the same size still shows as a change.
    static func shortened(_ line: String) -> String {
        guard line.utf8.count > 200 else { return line }
        let ends = Array("\"')<>".utf8)
        var short = "", rest = line[...]
        while let mark = rest.range(of: ";base64,") {
            // The data ends where the address ends in the page: at a quote, a bracket or a space.
            let data = rest.utf8[mark.upperBound...].prefix { $0 > 32 && $0 < 127 && !ends.contains($0) }
            short += rest[..<mark.upperBound]
            rest = rest[data.endIndex...]
            guard data.count > 100 else {
                short += String(Substring(data))
                continue
            }
            let bytes = data.count / 4 * 3 - data.suffix(2).filter { Unicode.Scalar($0) == "=" }.count
            let digest = SHA256.hash(data: Data(data)).prefix(3).map { String(format: "%02x", $0) }.joined()
            short += "…(\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)), \(digest))"
        }
        return short + rest
    }

    /// Whether prefrontal recorded a copy of the version that can be read. A stored
    /// copy can still fail its checks when read, which its page then says.
    static func hasCopy(_ version: ReviewHistory.Version) -> Bool {
        if case .stored = version.snapshot { return true }
        return false
    }

    /// Whether any row adds or removes a line.
    static func hasChanges(_ rows: [Row]) -> Bool {
        rows.contains { row in
            if case let .line(kind, _, _) = row { return kind != .unchanged }
            return false
        }
    }

    /// The numbered dot each placed note gets on its version, in the order
    /// the history lists them, keyed by the note's first line.
    static func markers(_ notes: [ReviewVersionNote]) -> [Int: [Int]] {
        var markers: [Int: [Int]] = [:]
        for (index, note) in notes.enumerated() {
            guard case let .placed(_, lines) = note.placement else { continue }
            markers[lines.lowerBound, default: []].append(index + 1)
        }
        return markers
    }

    /// The lines any placed note covers, to wash them amber.
    static func notedLines(_ notes: [ReviewVersionNote]) -> Set<Int> {
        var lines: Set<Int> = []
        for note in notes {
            if case let .placed(_, range) = note.placement { lines.formUnion(range) }
        }
        return lines
    }
}

/// Supplies the wall time and cancellable wait independently, so tests can cross a boundary without waiting a minute.
@MainActor
struct ReviewMinuteClock {
    var now: () -> Date = Date.init
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static func intervalToBoundary(from date: Date) -> Duration {
        let seconds = date.timeIntervalSince1970
        return .seconds((floor(seconds / 60) + 1) * 60 - seconds)
    }
}

/// The current file and earlier versions, newest first. Missing copies open to their recorded notes.
final class ReviewVersionStrip: UIScrollView {
    private let clock: ReviewMinuteClock
    private let open: (ReviewHistory.Version) -> Void
    private var history: ReviewHistory?
    private var chips: [ReviewVersionChip] = []
    private var minuteTask: Task<Void, Never>?
    private(set) var minuteDraws = 0
    private(set) var configurations = 0
    static let height: CGFloat = 28

    init(clock: ReviewMinuteClock = .init(), open: @escaping (ReviewHistory.Version) -> Void) {
        self.clock = clock
        self.open = open
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { minuteTask?.cancel() }

    func apply(_ history: ReviewHistory) {
        guard self.history != history else { return }
        self.history = history
        draw(at: clock.now())
    }

    func start() {
        guard minuteTask == nil else { return }
        draw(at: clock.now())
        minuteTask = Task { [weak self, clock] in
            while !Task.isCancelled {
                let delay = ReviewMinuteClock.intervalToBoundary(from: clock.now())
                do { try await clock.sleep(delay) } catch { break }
                guard !Task.isCancelled, let self else { return }
                minuteDraws += 1
                draw(at: clock.now())
            }
        }
    }

    func stop() {
        minuteTask?.cancel()
        minuteTask = nil
    }

    private func draw(at now: Date) {
        guard let history else { return }
        let items = history.versions.reversed().map { version in
            let isCurrent = version.id == history.current?.id
            return ReviewVersionChip.Input(version: version, current: isCurrent,
                faded: !isCurrent && !ReviewHistoryPresentation.hasCopy(version),
                title: ReviewHistoryPresentation.label(version, isCurrent: isCurrent, now: now))
        }
        guard chips.map(\.input) != items else { return }
        configurations += 1
        chips.forEach { $0.removeFromSuperview() }
        let open = open
        chips = items.map { item in ReviewVersionChip(input: item) { open(item.version) } }
        chips.forEach(addSubview)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 0
        let scale = max(1, traitCollection.displayScale)
        for chip in chips {
            let width = ceil(chip.titleWidth * scale) / scale + 24
            chip.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + 8
        }
        contentSize = CGSize(width: max(0, x - 8), height: bounds.height)
    }
}

private final class ReviewVersionChip: ReviewControl {
    struct Input: Equatable {
        let version: ReviewHistory.Version
        let current: Bool
        let faded: Bool
        let title: String
    }

    let input: Input
    private let title = UILabel()
    private let edge = CAShapeLayer()

    init(input: Input, open: @escaping () -> Void) {
        self.input = input
        super.init(label: input.title, action: open)
        isEnabled = !input.current
        alpha = input.current ? 0.5 : 1
        accessibilityHint = input.current ? nil : input.faded
            ? String(localized: .Reviews.versionOpensNotes) : String(localized: .Reviews.versionOpensFile)
        title.text = input.title
        title.font = PaperText.font(13, weight: input.current ? .semibold : .medium, design: .rounded)
        title.textAlignment = .center
        title.textColor = input.current ? PaperPalette.onAmber : input.faded ? PaperPalette.inkFaint : PaperPalette.ink
        title.isAccessibilityElement = false
        backgroundColor = input.current ? PaperPalette.amber : PaperPalette.card
        addSubview(title)
        edge.fillColor = UIColor.clear.cgColor
        edge.lineWidth = input.current ? 0 : 1
        edge.lineDashPattern = input.faded ? [3, 3] : nil
        layer.addSublayer(edge)
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.colorEdge() }
        colorEdge()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var titleWidth: CGFloat { title.intrinsicContentSize.width }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        title.frame = bounds.insetBy(dx: 12, dy: 0)
        edge.frame = bounds
        edge.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: layer.cornerRadius - 0.5).cgPath
    }

    private func colorEdge() {
        edge.strokeColor = input.current ? nil : PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
    }
}

/// An earlier copy or the changes from it to the document now shown in the reader.
final class ReviewVersionPage: ReviewSheetController {
    enum Mode: Hashable { case asItWas, changes }

    let model: ReviewReaderModel
    private let versionID: Int
    private let focus: ClosedRange<Int>?
    private let close: () -> Void
    private let clock: ReviewMinuteClock
    private var mode: Mode
    private var text: String?
    private var problem: ReviewVersionTextError?
    private var history: ReviewHistory?
    private var started = false
    private var loadTask: Task<Void, Never>?
    private var pendingFocus: IndexPath?
    private var barTitle: String?

    init(model: ReviewReaderModel, versionID: Int, focus: ClosedRange<Int>?, close: @escaping () -> Void,
         initialMode: Mode = .asItWas, clock: ReviewMinuteClock = .init()) {
        self.model = model
        self.versionID = versionID
        self.focus = focus
        self.close = close
        self.mode = initialMode
        self.clock = clock
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    private var version: ReviewHistory.Version? { history?.versions.first { $0.id == versionID } }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        startLoad()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { loadTask?.cancel() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let pendingFocus, rows.numberOfItems(inSection: 0) > pendingFocus.item, rows.bounds.height > 0 {
            self.pendingFocus = nil
            rows.layoutIfNeeded()
            rows.scrollToItem(at: pendingFocus, at: .centeredVertically, animated: false)
        }
    }

    private func refresh() {
        let updated = withObservationTracking { model.history } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        guard barTitle == nil || history != updated else { return }
        history = updated
        render()
    }

    private func startLoad() {
        guard let version else { return }
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            await load(version)
        }
    }

    private func load(_ version: ReviewHistory.Version) async {
        problem = nil
        render()
        if version.sha256 == model.sha256 {
            text = model.file
        } else {
            do { text = try await model.versionTexts.text(of: version) }
            catch let error as ReviewVersionTextError { problem = error }
            catch { problem = .interrupted }
        }
        if !Task.isCancelled { render(focusOnOpen: true) }
    }

    private func render(focusOnOpen: Bool = false) {
        let title = version.map { ReviewHistoryPresentation.label($0, isCurrent: false, now: clock.now()) } ?? String(localized: .Reviews.versionEarlier)
        if barTitle != title {
            barTitle = title
            setBar(title: title, leading: .init(title: String(localized: .Reviews.reviewPageClose), perform: close), wrappedTitleLineSpacing: 1.75)
        }
        modePicker = nil
        notice = nil
        rows.rowInsets = .zero
        var content: [ReviewRow] = []
        if let version, let text {
            modePicker = ReviewVersionPicker(mode: mode) { [weak self] mode in
                guard let self, self.mode != mode else { return }
                self.mode = mode
                rows.setContentOffset(.zero, animated: false)
                render()
            }
            content = mode == .asItWas ? original(version, text: text, focusOnOpen: focusOnOpen) : changes(text)
        } else if let problem, let version {
            let notes = model.history?.notesAsRecorded(on: version) ?? []
            let retry: (() -> Void)? = problem.canRetry ? { [weak self] in self?.startLoad() } : nil
            let message = ReviewHistoryNotice.row(problem.sentence(computerName: model.computerName), retry: retry)
            content = [message.inset { category in
                // The enlarged multiline notice sits closer to the wrapped sheet heading.
                let top: CGFloat = notes.isEmpty ? 160 : category.isAccessibilityCategory ? 39.5 : 40
                return UIEdgeInsets(top: top, left: 0, bottom: 18, right: 0)
            }]
            if !notes.isEmpty { content += noteRows(notes) }
            rows.rowInsets.bottom = 24
        } else if version == nil {
            notice = ReviewHistoryNotice(title: String(localized: .Reviews.versionNotListed), retry: nil)
        } else {
            notice = ReviewHistoryLoading()
        }
        rows.install(content)
        view.setNeedsLayout()
    }

    private var tooLarge: ReviewRow {
        .label(String(localized: .Reviews.versionTooLong), font: reviewMetaFont, color: PaperPalette.inkSoft)
            .inset(UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24))
    }

    private func original(_ version: ReviewHistory.Version, text: String, focusOnOpen: Bool) -> [ReviewRow] {
        let notes = history?.notes(on: version, text: text) ?? []
        let unplaced = notes.filter { $0.placement == .notFoundOnItsVersion }.count
        var content: [ReviewRow]
        if let lines = ReviewHistoryPresentation.lines(of: text) {
            let noted = ReviewHistoryPresentation.notedLines(notes)
            let markers = ReviewHistoryPresentation.markers(notes)
            content = lines.map { lineRow($0, noted: noted, markers: markers) }
            if focusOnOpen, let focus, let index = lines.firstIndex(where: { $0.id == "unchanged-\(focus.lowerBound)" }) {
                pendingFocus = IndexPath(item: index, section: 0)
            }
        } else { content = [tooLarge] }
        rows.rowInsets = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        if !notes.isEmpty { content += [.spacer(14)] + noteRows(notes) }
        if unplaced > 0 {
            let message = String(localized: .Reviews.versionNotesUnplaced(count: unplaced))
            content.append(.label(message, font: reviewMetaFont, color: PaperPalette.inkSoft)
                .inset(UIEdgeInsets(top: 14, left: 18, bottom: 0, right: 18)))
        }
        return content
    }

    private func changes(_ older: String) -> [ReviewRow] {
        guard let lines = ReviewHistoryPresentation.changes(from: older, to: model.file) else { return [tooLarge] }
        guard ReviewHistoryPresentation.hasChanges(lines) else {
            return [.label(String(localized: .Reviews.versionSame), font: reviewMetaFont, color: PaperPalette.inkSoft, centered: true)
                .inset(UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24))]
        }
        rows.rowInsets = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        return lines.map { lineRow($0, noted: [], markers: [:]) }
    }

    private func noteRows(_ notes: [ReviewVersionNote]) -> [ReviewRow] {
        let title = String(localized: .Reviews.versionNotesCaption)
        let section = ReviewRow { width, category in
            PaperSectionHeader.height(for: title, width: width, category: category)
        } make: { width, category in
            let label = PaperSectionHeader(title)
            label.frame.size = PaperSectionHeader.size(for: title, width: width, category: category)
            return label
        }.inset(UIEdgeInsets(top: 0, left: 20, bottom: 10, right: 18))
        return [section] + notes.enumerated().map { index, note in
            versionNote(index + 1, note).inset(UIEdgeInsets(top: 0, left: 18, bottom: index == notes.count - 1 ? 0 : 10, right: 18))
        }
    }
}

private extension ReviewRow {
    static func spacer(_ height: CGFloat) -> Self { Self(measure: { _, _ in height }, make: { _, _ in UIView() }) }
}

private final class ReviewHistorySpinner: UIActivityIndicatorView {
    override var accessibilityLabel: String? { get { nil } set { } }
}

private final class ReviewHistoryLoading: UIView {
    private let spinner = ReviewHistorySpinner(style: .medium)

    init() {
        super.init(frame: .zero)
        spinner.accessibilityTraits = .updatesFrequently
        spinner.startAnimating()
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let pointSize = PaperText.font(.body, category: traitCollection.preferredContentSizeCategory).pointSize
        let side = max(20, pointSize - PaperText.font(.body, category: .large).pointSize + 20)
        return CGSize(width: side, height: side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        spinner.transform = CGAffineTransform(scaleX: bounds.width / 20, y: bounds.height / 20)
    }
}

private final class ReviewVersionPicker: UIView {
    private let group: PaperChipGroup
    private let divider = UIView()

    init(mode: ReviewVersionPage.Mode, select: @escaping (ReviewVersionPage.Mode) -> Void) {
        group = PaperChipGroup(label: String(localized: .Reviews.projectShow), chips: [
            PaperChip(String(localized: .Reviews.versionAsItWas), selected: mode == .asItWas) { select(.asItWas) },
            PaperChip(String(localized: .Reviews.versionChanges), selected: mode == .changes) { select(.changes) },
        ])
        super.init(frame: .zero)
        addSubview(group)
        divider.backgroundColor = PaperPalette.hairline
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: PaperChipGroup.height(titles: [String(localized: .Reviews.versionAsItWas), String(localized: .Reviews.versionChanges)],
            width: size.width - 36, category: traitCollection.preferredContentSizeCategory) + 21)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        group.frame = CGRect(x: 18, y: 10, width: bounds.width - 36, height: bounds.height - 21)
        divider.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
}

private final class ReviewHistoryNotice: UIView {
    private let title: String
    private let retry: Bool
    private let message: AskAttachmentMessage

    init(title: String, retry: (() -> Void)?) {
        self.title = title
        self.retry = retry != nil
        message = AskAttachmentMessage(symbol: "clock.arrow.circlepath", symbolLabel: "clock.arrow.circlepath", title: title, retry: retry)
        super.init(frame: .zero)
        addSubview(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    static func row(_ title: String, retry: (() -> Void)?) -> ReviewRow {
        ReviewRow { width, _ in height(title, width: width, retry: retry != nil) } make: { _, _ in Self(title: title, retry: retry) }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: Self.height(title, width: size.width, retry: retry))
    }

    private static func height(_ title: String, width: CGFloat, retry: Bool) -> CGFloat {
        PaperText.size(title, font: AskPageFonts.option, width: width - 64).height + 34 + (retry ? 54 : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        message.frame = bounds
    }
}

@MainActor
private func lineRow(_ row: ReviewHistoryPresentation.Row, noted: Set<Int>, markers: [Int: [Int]]) -> ReviewRow {
    switch row {
    case let .folded(_, count):
        return ReviewRow.label(String(localized: .Reviews.versionFolded(count: count)),
            font: PaperText.font(12, weight: .medium, design: .rounded), color: PaperPalette.inkFaint)
            .inset(UIEdgeInsets(top: 6, left: 62, bottom: 6, right: 0))
            .card(fill: PaperPalette.ink.withAlphaComponent(0.03), radius: 0)
    case let .line(kind, number, string):
        let sign = switch kind { case .added: "+"; case .removed: "−"; case .unchanged: "" }
        let text = ReviewRow.selectable(string.isEmpty ? " " : string, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
            color: kind == .removed ? PaperPalette.inkSoft : PaperPalette.ink, struck: kind == .removed)
        let wash: UIColor = switch kind {
        case .added: PaperPalette.moss.withAlphaComponent(0.14)
        case .removed: PaperPalette.brick.withAlphaComponent(0.10)
        case .unchanged: noted.contains(number) ? PaperPalette.amberWash : .clear
        }
        return ReviewRow { width, category in
            text.measure(width - 76, category) + 3
        } make: { width, category in
            let content = UIView()
            content.backgroundColor = wash
            if let numbers = markers[number] {
                let dot = historyBadge(numbers.map(String.init).joined(separator: ","), size: 10, minimum: 0)
                dot.center = CGPoint(x: 11, y: 3 + dot.bounds.height / 2)
                content.addSubview(dot)
            } else if !sign.isEmpty {
                let sign = ReviewRow.label(sign, font: .monospacedSystemFont(ofSize: 12, weight: .bold),
                    color: kind == .removed ? PaperPalette.brick : PaperPalette.moss, centered: true).make(22, category)
                sign.frame.origin.y = 2.5
                content.addSubview(sign)
            }
            let number = ReviewRow.label(String(number), font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                                         color: PaperPalette.inkFaint).make(34, category)
            number.frame.origin = CGPoint(x: 56 - number.bounds.width, y: 3.5)
            content.addSubview(number)
            let copy = text.make(width - 76, category)
            copy.frame.origin = CGPoint(x: 64, y: 1.5)
            content.addSubview(copy)
            return content
        }
    }
}

@MainActor
private func historyBadge(_ title: String, size: CGFloat, minimum: CGFloat) -> UIView {
    let label = PaperText.label(title, color: PaperPalette.onAmber)
    label.font = PaperText.font(size, weight: .bold, design: .rounded)
    let fitted = label.intrinsicContentSize
    let bounds = CGSize(width: max(minimum, fitted.width + (minimum == 0 ? 10 : 0)), height: fitted.height + 2)
    let dot = UIView(frame: CGRect(origin: .zero, size: bounds))
    label.frame = CGRect(x: (bounds.width - fitted.width) / 2, y: 1, width: fitted.width, height: fitted.height)
    dot.backgroundColor = PaperPalette.amber
    dot.layer.cornerRadius = bounds.height / 2
    dot.addSubview(label)
    return dot
}

@MainActor
private func versionNote(_ number: Int, _ note: ReviewVersionNote) -> ReviewRow {
    let place = switch note.placement {
    case let .placed(_, lines), let .asRecorded(lines):
        lines.count == 1 ? String(localized: .Reviews.stepReadLine(line: String(lines.lowerBound))) : String(localized: .Reviews.stepReadLines(first: String(lines.lowerBound), last: String(lines.upperBound)))
    case .wholeDocument: String(localized: .Reviews.noteWhole)
    case .notFoundOnItsVersion: String(localized: .Reviews.noteNotPlaced)
    }
    let title = ReviewRow.label(note.note.kind.title, font: PaperText.font(13, weight: .semibold, design: .rounded))
    let origin = ReviewRow.label(place, font: reviewMetaFont, color: PaperPalette.inkFaint)
    let header = ReviewRow { width, category in title.measure(width, category) } make: { width, category in
        let headingHeight = title.measure(width, category)
        let parent = UIView()
        let badge = historyBadge(String(number), size: 11, minimum: 18)
        badge.frame.origin = CGPoint(x: 0, y: max(0, (headingHeight - badge.bounds.height) / 2))
        parent.addSubview(badge)
        let at = origin.make(width / 2, category)
        at.frame.origin = CGPoint(x: width - at.bounds.width, y: (headingHeight - at.bounds.height) / 2)
        let kind = title.make(max(1, at.frame.minX - badge.bounds.width - 16), category)
        kind.frame.origin = CGPoint(x: badge.bounds.width + 8, y: (headingHeight - kind.bounds.height) / 2)
        parent.addSubview(kind)
        parent.addSubview(at)
        return parent
    }
    var fields = [header]
    if let quote = note.note.anchor?.file?.exact {
        fields.append(.label(ReviewNotesPresentation.shortQuote(quote), font: .systemFont(ofSize: 14), color: PaperPalette.inkSoft))
    }
    fields.append(note.note.text.isEmpty ? .spacer(14) : .selectable(note.note.text, font: .systemFont(ofSize: 15)))
    return ReviewRow.column(fields, spacing: 6).inset(UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)).card(radius: 12)
}
