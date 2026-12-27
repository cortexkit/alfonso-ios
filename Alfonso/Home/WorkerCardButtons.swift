import SignedKit
import UIKit

/// Which buttons the card of a piece of work shows, and how they stand.
struct WorkerCardButtons: Equatable {
    enum Filled: Equatable { case transcript, resume }
    enum Small: Equatable, CaseIterable { case transcript, pause, stop }

    /// The large button at the top.
    let filled: Filled?
    /// Those that share the row below it.
    let small: [Small]
    /// Whether that row takes its room, also while it's empty.
    let keepsRow: Bool
    /// How many share the row's width. While the answer is awaited beside a pale "Resume", there's room for the button that will probably
    /// come, so the transcript's button keeps its place then.
    let columns: Int
    /// The actions that can be pressed now.
    let ready: [WorkerRules.Action]
    let sending: WorkerRules.Action?
    /// The way to the transcript, or nil if there is none.
    let opening: AgentHistoryPresentation.Opening?
    let notice: String?
    /// The execution that these buttons are for.
    let mark: UInt64

    /// `isAnswered` says whether the computer has answered what can be done now, and `isPaused` what the card's head says.
    init(view: WorkerRules.View, isAnswered: Bool, isPaused: Bool, opening: AgentHistoryPresentation.Opening?, notice: String?) {
        func has(_ action: WorkerRules.Action) -> Bool { view.actions.contains(action) || view.sending == action }
        // On paused work "Resume" has its place from the beginning, pale until the computer offers it. Otherwise it would come to where
        // the person is about to open the transcript.
        let mayStillResume = view.reserves && isPaused && !isAnswered && !Self.rulesOutResume(view.notice)
        let resumes = has(.resume) || mayStillResume
        filled = resumes ? .resume : opening == nil ? nil : .transcript
        small = [resumes && opening != nil ? .transcript : nil, has(.pause) ? .pause : nil, has(.cancel) ? .stop : nil].compactMap(\.self)
        columns = mayStillResume ? 2 : max(1, small.count)
        keepsRow = view.reserves || !small.isEmpty
        ready = view.sending == nil ? view.actions : []
        sending = view.sending
        self.opening = opening
        self.notice = notice
        mark = view.mark
    }

    private static func rulesOutResume(_ notice: WorkerRules.Notice?) -> Bool {
        switch notice {
        case .onlyFonso?, .notFound?, .onlyLooks?, .campaign?, .campaignPaused?: true
        case .busy?, .pauseUnsupported?, .refused?, .noAnswer?, nil: false
        }
    }

    var isEmpty: Bool { filled == nil && !keepsRow && notice == nil }
}

/// The buttons in the head of a work card: the transcript, and what can be done with the worker. The same views stay while the card is
/// open, so a button that changes its words or becomes strong keeps its place and VoiceOver's focus.
final class WorkerCardButtonsView: UIStackView {
    /// How long a tap does nothing after "Resume" has taken the transcript's place, in milliseconds.
    static let settles: Int64 = 500

    private let large: WorkCardLargeButton
    private let row = WorkerSmallButtonRow()
    private let notice = PaperText.label("", color: PaperPalette.inkSoft)
    private let now: () -> Int64
    private var shown: WorkerCardButtons?
    private var resumeCameAt: Int64?
    var openTranscript: () -> Void = {}
    var press: (_ action: WorkerRules.Action, _ mark: UInt64) -> Void = { _, _ in }

    /// `now` is in milliseconds of a clock that never jumps.
    init(tint: UIColor, now: @escaping () -> Int64) {
        large = WorkCardLargeButton(tint: tint)
        self.now = now
        super.init(frame: .zero)
        axis = .vertical
        spacing = 10
        addArrangedSubview(large)
        addArrangedSubview(row)
        addArrangedSubview(notice)
        notice.accessibilityIdentifier = "worker-notice"
        large.addAction(UIAction { [weak self] _ in self?.largePressed() }, for: .touchUpInside)
        row.press = { [weak self] button in self?.pressed(button) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    /// Draws the buttons. `afresh` also when they are the same, as for another text size.
    func show(_ buttons: WorkerCardButtons, afresh: Bool = false) {
        guard afresh || buttons != shown else { return }
        if shown?.filled == .transcript, buttons.filled == .resume { resumeCameAt = now() }
        if buttons.filled != .resume { resumeCameAt = nil }
        shown = buttons
        let category = traitCollection.preferredContentSizeCategory
        // Beside the small buttons the large one grows with the text as they do.
        let font = buttons.keepsRow ? PaperButton.font(category, style: .init()) : PaperText.font(15, weight: .semibold, design: .rounded)
        large.isHidden = buttons.filled == nil
        switch buttons.filled {
        case .transcript?:
            large.show(buttons.opening?.title ?? "", symbol: buttons.opening?.symbol, font: font)
        case .resume?:
            let isWorking = buttons.sending == .resume
            large.show(isWorking ? String(localized: .Home.workResumeSent) : String(localized: .Home.workResume),
                       spoken: isWorking ? nil : String(localized: .Home.workResumeSpoken), font: font,
                       isEnabled: isWorking || buttons.ready.contains(.resume), isWorking: isWorking)
        case nil: break
        }
        row.isHidden = !buttons.keepsRow
        row.show(buttons)
        notice.isHidden = buttons.notice == nil
        notice.text = buttons.notice
        notice.font = PaperText.font(.footnote, category: category)
    }

    private func largePressed() {
        guard let shown else { return }
        switch shown.filled {
        case .transcript?: openTranscript()
        case .resume?:
            if let resumeCameAt, now() - resumeCameAt < Self.settles { return }
            press(.resume, shown.mark)
        case nil: break
        }
    }

    private func pressed(_ button: WorkerCardButtons.Small) {
        guard let shown else { return }
        switch button {
        case .transcript: openTranscript()
        case .pause: press(.pause, shown.mark)
        case .stop: press(.cancel, shown.mark)
        }
    }
}

/// The row below the large button. It's as tall as its tallest button would be, whichever it shows, so nothing on the card moves when they
/// come and go.
final class WorkerSmallButtonRow: UIView {
    private static let gap: CGFloat = 10
    private var buttons: [WorkerCardButtons.Small: PaperButton] = [:]
    private var order: [WorkerCardButtons.Small] = []
    private var columns = 1
    private var measuredWidth: CGFloat = 0
    var press: (WorkerCardButtons.Small) -> Void = { _ in }

    private static var titles: [String] {
        [String(localized: .Home.workTranscript), String(localized: .Home.workPause), String(localized: .Home.workPausing),
         String(localized: .Home.workStop)]
    }

    fileprivate func show(_ shown: WorkerCardButtons) {
        order = shown.small
        columns = shown.columns
        for (kind, button) in buttons where !order.contains(kind) {
            button.removeFromSuperview()
            buttons[kind] = nil
        }
        for kind in order {
            let button = buttons[kind] ?? PaperButton("") { [weak self] in self?.press(kind) }
            if buttons[kind] == nil {
                buttons[kind] = button
                addSubview(button)
            }
            switch kind {
            case .transcript:
                button.title = String(localized: .Home.workTranscript)
                button.accessibilityLabel = shown.opening?.title
            case .pause:
                button.isWorking = shown.sending == .pause
                button.isEnabled = button.isWorking || shown.ready.contains(.pause)
                button.title = button.isWorking ? String(localized: .Home.workPausing) : String(localized: .Home.workPause)
                button.accessibilityLabel = button.isWorking ? button.title : String(localized: .Home.workPauseSpoken)
            case .stop:
                button.isWorking = shown.sending == .cancel
                button.isEnabled = button.isWorking || shown.ready.contains(.cancel)
                button.title = String(localized: .Home.workStop)
                button.accessibilityLabel = String(localized: .Home.workStopSpoken)
            }
        }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// At the largest text sizes the buttons stand below one another, because half a card is too narrow for their words.
    private var stacks: Bool { traitCollection.preferredContentSizeCategory.isAccessibilityCategory }

    private func buttonHeight(width: CGFloat) -> CGFloat {
        let category = traitCollection.preferredContentSizeCategory
        let width = stacks ? width : (width - Self.gap) / 2
        return Self.titles.reduce(WorkCardLargeButton.least(scale: traitCollection.displayScale)) {
            max($0, PaperButton.height(for: $1, width: width, category: category))
        }
    }

    override var intrinsicContentSize: CGSize {
        let height = buttonHeight(width: measuredWidth > 0 ? measuredWidth : 10_000)
        return CGSize(width: UIView.noIntrinsicMetric, height: stacks ? 2 * height + Self.gap : height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if measuredWidth != bounds.width {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        let height = buttonHeight(width: bounds.width)
        let count = CGFloat(columns)
        let width = stacks ? bounds.width : (bounds.width - Self.gap * (count - 1)) / count
        let isMirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, kind) in order.enumerated() {
            let place = CGFloat(index) * ((stacks ? height : width) + Self.gap)
            buttons[kind]?.frame = stacks ? CGRect(x: 0, y: place, width: width, height: height)
                : CGRect(x: isMirrored ? bounds.width - place - width : place, y: 0, width: width, height: height)
        }
    }
}

/// The filled button of a work card, in the Fonso's colour.
final class WorkCardLargeButton: UIButton {
    private let symbolView = UIImageView()
    private let label = PaperText.label("", color: AgentPagePalette.UIColors.onAmber)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let line = UIStackView()
    private lazy var tallEnough = heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
    private lazy var spinnerWidth = spinner.widthAnchor.constraint(equalToConstant: 0)
    private lazy var spinnerHeight = spinner.heightAnchor.constraint(equalToConstant: 0)

    /// Fits the transcript's symbol, which extends a little beyond the text's line box.
    static func least(scale: CGFloat) -> CGFloat { PaperText.drawingWidth(42.6, scale: scale) }

    init(tint: UIColor) {
        super.init(frame: .zero)
        for part in [spinner, symbolView, label] { line.addArrangedSubview(part) }
        line.axis = .horizontal
        line.spacing = 6
        line.alignment = .center
        line.isUserInteractionEnabled = false
        symbolView.tintColor = AgentPagePalette.UIColors.onAmber
        spinner.color = AgentPagePalette.UIColors.onAmber
        spinner.isAccessibilityElement = false
        spinner.isHidden = true
        label.textAlignment = .center
        backgroundColor = tint
        addSubview(line)
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: centerXAnchor),
            line.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            line.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            line.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            tallEnough, spinnerWidth, spinnerHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// `spoken` is VoiceOver's name for it where the title alone says too little.
    func show(_ title: String, spoken: String? = nil, symbol: String? = nil, font: UIFont, isEnabled: Bool = true, isWorking: Bool = false) {
        label.text = title
        label.font = font
        symbolView.image = symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font)) }
        symbolView.isHidden = symbolView.image == nil
        // As tall as a line of the words, so that the button keeps its height.
        let side = min(20, PaperText.lineHeight(font))
        spinnerWidth.constant = side
        spinnerHeight.constant = side
        spinner.isHidden = !isWorking
        if isWorking { spinner.startAnimating() } else { spinner.stopAnimating() }
        accessibilityLabel = spoken ?? title
        self.isEnabled = isEnabled
        alpha = isEnabled ? 1 : 0.35
        isUserInteractionEnabled = !isWorking
        if isEnabled, !isWorking { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) }
        let least = Self.least(scale: traitCollection.displayScale)
        tallEnough.constant = least
        layer.cornerRadius = least / 2
    }
}
