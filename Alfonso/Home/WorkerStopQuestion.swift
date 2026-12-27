import SignedKit
import UIKit

/// Asks before a worker is stopped, over its card, and says what would be lost. A press answers exactly the question that this sheet shows;
/// if the computer has said more by then, the sheet shows that and asks again.
final class WorkerStopQuestion: UIViewController, UIAdaptivePresentationControllerDelegate {
    private(set) var shown: WorkerRules.Question
    private let onStop: (WorkerRules.Question) -> Void
    private let onClose: () -> Void
    private let scroll = UIScrollView()
    private let heading = PaperText.label(String(localized: .Home.workStopQuestion), header: true)
    private let lost = PaperText.label("", color: PaperPalette.inkSoft)
    private let told: UILabel
    private lazy var stop = PaperButton(WorkerControlWords.stopButton(shown.loss), style: .init(kind: .stop)) { [weak self] in
        guard let self else { return }
        onStop(shown)
    }
    private lazy var goOn = PaperButton(String(localized: .Home.workDontStop)) { [weak self] in self?.onClose() }
    private var measuredHeight: CGFloat = 300

    /// `onClose` is called for "Don't stop", a swipe down and a tap beside the sheet. Whoever presents the sheet also takes it away.
    init(_ question: WorkerRules.Question, fonso: String?, onStop: @escaping (WorkerRules.Question) -> Void, onClose: @escaping () -> Void) {
        shown = question
        self.onStop = onStop
        self.onClose = onClose
        told = PaperText.label(String(localized: .Home.workStopTold(name: fonso)), color: PaperPalette.inkSoft)
        super.init(nibName: nil, bundle: nil)
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 300 }])
        presentationController?.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ question: WorkerRules.Question) {
        guard question != shown else { return }
        shown = question
        view.setNeedsLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.accessibilityIdentifier = "worker-stop-question"
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        for part in [heading, lost, told, stop, goOn] { scroll.addSubview(part) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (sheet: Self, _) in sheet.view.setNeedsLayout() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        UIAccessibility.post(notification: .screenChanged, argument: heading)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.setFrameKeepingBounce(view.safeAreaLayoutGuide.layoutFrame)
        guard scroll.bounds.width > 0 else { return }
        let height = lay(width: scroll.bounds.width)
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: height)
        if abs(measuredHeight - height) > 0.5 {
            measuredHeight = height
            sheetPresentationController?.invalidateDetents()
        }
    }

    /// Puts everything below one another and gives back how tall it is.
    private func lay(width: CGFloat) -> CGFloat {
        let category = traitCollection.preferredContentSizeCategory
        let side: CGFloat = 20
        let inside = max(1, width - 2 * side)
        var y: CGFloat = 28
        func place(_ label: UILabel, gap: CGFloat) {
            let height = label.sizeThatFits(CGSize(width: inside, height: .greatestFiniteMagnitude)).height
            label.frame = CGRect(x: side, y: y, width: inside, height: ceil(height))
            y += ceil(height) + gap
        }
        func placeButton(_ button: PaperButton, gap: CGFloat) {
            let height = button.measuredSize(width: inside, category: category).height
            button.frame = CGRect(x: side, y: y, width: inside, height: height)
            y += height + gap
        }
        heading.font = PaperSheetStyle.titleFont(category)
        place(heading, gap: 14)
        let font = PaperText.font(.subheadline, category: category)
        let sentence = WorkerControlWords.lost(shown.loss)
        lost.isHidden = sentence == nil
        if let sentence {
            lost.attributedText = WorkerControlWords.emphasized(
                sentence, font: font, bold: PaperText.font(.subheadline, category: category, weight: .bold), color: PaperPalette.inkSoft)
            place(lost, gap: 14)
        }
        told.font = font
        place(told, gap: 22)
        stop.title = WorkerControlWords.stopButton(shown.loss)
        stop.isEnabled = shown.ready
        placeButton(stop, gap: 10)
        placeButton(goOn, gap: 16)
        return y
    }

    // MARK: Closing

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    @objc private func close() { onClose() }

    override func accessibilityPerformEscape() -> Bool {
        onClose()
        return true
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onClose() }
}
