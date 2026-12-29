import OSLog
import UIKit

/// Asks what is wrong with words that a Fonso wrote, and sends them to
/// CortexKit. The person marked the words, and sees them here once more exactly
/// as they leave. Nothing waits in the background: a report that can't be sent
/// stays open with everything in it.
final class WordsReportSheet: ReviewFormSheetController, GuardedPageDismissal {
    typealias Send = @Sendable (WordsReport) async throws -> Void

    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "words-report")

    private let words: String
    /// Nil in the demo, which sends nothing.
    private let send: Send?
    private let field = ReviewPlainField(String(localized: .Reports.reportNote), text: "", font: .systemFont(ofSize: 17), lines: 2...8)
    private let fieldCard = ReviewCard(radius: 14, border: 0.75)
    private(set) var reason: WordsReport.Reason?
    private(set) var problem: String?
    private(set) var isSent = false
    private var isSending = false
    /// The last report that was tried. The same one goes again under its own
    /// name, so that the service doesn't take it twice; a changed one is another.
    private var tried: WordsReport?
    private lazy var unsaved = UnsavedForm(self) { [weak self] in
        guard let self else { return false }
        return !isSent && !note.isEmpty
    }

    private var note: String {
        WordsReport.cut(WordsReport.readable(field.text).trimmingCharacters(in: .whitespacesAndNewlines), to: WordsReport.maxNote)
    }

    /// `marked` are the words as the person marked them. Nil when there is nothing in them to report.
    init?(marked: String, send: Send?) {
        guard let words = WordsReport.words(from: marked) else { return nil }
        self.words = words
        self.send = send
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "words-report"
        spacing = 12
        field.accessibilityIdentifier = "words-report-note"
        fieldCard.addSubview(field)
        field.onChange = { [weak self] _ in
            self?.unsaved.update()
            self?.view.setNeedsLayout()
        }
        draw()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsaved.update(busy: isSending)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        field.frame = fieldCard.bounds.insetBy(dx: 14, dy: 12)
    }

    // MARK: What it shows

    private func draw() {
        guard !isSent else { return drawThanks() }
        setBar(title: String(localized: .Reports.reportTitle),
               leading: .init(title: String(localized: .Reports.reportCancel)) { [weak self] in self?.unsaved.close() },
               trailing: .init(title: isSending ? String(localized: .Reports.reportSending) : String(localized: .Reports.reportSend),
                               style: .init(kind: .primary)) { [weak self] in self?.sendTapped() })
        var items: [ReviewRow] = [
            .label(words, font: { PaperText.font(.subheadline, category: $0) }, color: PaperPalette.inkSoft)
                .inset(UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)).card(fill: PaperPalette.hairline.withAlphaComponent(0.35), radius: 14),
            .label(String(localized: .Reports.reportQuestion), font: { PaperText.font(.subheadline, category: $0, weight: .semibold) }, header: true),
            choices,
            .existing(fieldCard) { [field] width, _ in field.height(width - 28) + 24 },
        ]
        if let problem {
            items.append(.label(problem, font: { PaperText.font(.footnote, category: $0, weight: .semibold) },
                                color: send == nil ? PaperPalette.inkSoft : PaperPalette.brick))
        }
        items.append(.label(String(localized: .Reports.reportWhatGoes), font: { PaperText.font(.footnote, category: $0) }, color: PaperPalette.inkSoft))
        setFields(items)
        field.isEditable = !isSending
    }

    private var choices: ReviewRow {
        func box(_ width: CGFloat, _ category: UIContentSizeCategory) -> MenuBox {
            let rows = WordsReport.Reason.allCases.enumerated().map { index, reason in
                row(reason, isFirst: index == 0, width: width, category: category)
            }
            return MenuBox.column(rows, gap: 0, width: width).card(.paper)
        }
        return ReviewRow(measure: { box($0, $1).size.height }) { width, category in
            let content = box(width, category), view = content.make()
            view.frame.size = content.size
            return view
        }
    }

    private func row(_ reason: WordsReport.Reason, isFirst: Bool, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let isChosen = reason == self.reason
        let mark = MenuBox.icon(isChosen ? "largecircle.fill.circle" : "circle", size: PaperText.font(.title3, category: category).pointSize,
                                color: isChosen ? PaperPalette.ink : PaperPalette.inkFaint)
        let inside = max(1, width - 32)
        let words = MenuBox.text(reason.title, PaperText.font(.subheadline, category: category), PaperPalette.ink,
                                 width: max(1, inside - mark.size.width - 12))
        let button = MenuBox.line([mark, words], gap: 12).inset(x: 16, top: 12, bottom: 12, width: width)
            .action(reason.title) { [weak self] in self?.choose(reason) }
        return MenuBox(size: button.size) {
            let view = button.make()
            if isChosen { view.accessibilityTraits.insert(.selected) }
            guard !isFirst else { return view }
            let line = UIView(frame: CGRect(x: 16, y: 0, width: inside, height: 1 / max(1, UITraitCollection.current.displayScale)))
            line.backgroundColor = PaperPalette.hairline.withAlphaComponent(0.55)
            line.isUserInteractionEnabled = false
            view.addSubview(line)
            return view
        }
    }

    private func drawThanks() {
        setBar(title: String(localized: .Reports.reportThanks), leading: .init(title: String(localized: .Reports.reportClose)) { [weak self] in
            self?.dismiss(animated: true)
        })
        setFields([.label(String(localized: .Reports.reportThanksText), font: { PaperText.font(.subheadline, category: $0) })])
        sheetPresentationController?.animateChanges {
            sheetPresentationController?.detents = [.medium()]
        }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    // MARK: What the person does

    func choose(_ reason: WordsReport.Reason) {
        guard !isSending, self.reason != reason else { return }
        self.reason = reason
        problem = nil
        draw()
    }

    private func sendTapped() { Task { await sendReport() } }

    func sendReport() async {
        guard !isSending, !isSent else { return }
        field.resignFirstResponder()
        guard let reason else { return show(String(localized: .Reports.reportChooseFirst)) }
        guard let send else { return show(String(localized: .Reports.reportInDemo)) }
        var report = WordsReport(reason: reason, words: words, note: note)
        if let tried, tried.reason == reason, tried.note == report.note { report = tried }
        tried = report
        isSending = true
        problem = nil
        unsaved.update(busy: true)
        draw()
        do {
            try await send(report)
            isSent = true
        } catch {
            // The code only. What the person wrote stays out of the log.
            let code = (error as? EnrollmentError)?.refusalCode ?? String(describing: type(of: error))
            Self.logger.error("report not sent: \(code, privacy: .public)")
            problem = (error as? WordsReportProblem ?? .notSent).sentence
        }
        isSending = false
        unsaved.update()
        draw()
        if let problem { UIAccessibility.post(notification: .announcement, argument: problem) }
    }

    private func show(_ sentence: String) {
        problem = sentence
        draw()
        UIAccessibility.post(notification: .announcement, argument: sentence)
    }

    func attemptedGuardedDismissal() { unsaved.close() }

    override func accessibilityPerformEscape() -> Bool {
        guard !isSending else { return false }
        unsaved.close()
        return true
    }
}

extension WordsReportSheet {
    /// Opens it over `presenter`, unless something stands over that already.
    static func present(_ marked: String, from presenter: UIViewController) {
        let send: Send = { report in try await AccountClient().report(report) }
        guard presenter.presentedViewController == nil,
              let sheet = WordsReportSheet(marked: marked, send: AppStores.current.reachesOutside ? send : nil) else { return }
        presenter.present(sheet, animated: true)
    }
}
