import SignedKit
import UIKit

/// What the message bar shows in place of its text while a voice message is
/// recorded or turned into text.
enum VoiceStripState: Equatable {
    case hidden
    /// Recording for `elapsed` seconds. `cancelArmed` while the finger is away
    /// from the button, so releasing there cancels.
    case recording(elapsed: TimeInterval, cancelArmed: Bool)
    case transcribing
    /// The recording couldn't become text; Try again and Discard are offered. The sentence only says that, and `told` is the
    /// computer's own reason, which is too long for the strip.
    case failed(sentence: String, accessibilitySentence: String? = nil, told: RefusalReason? = nil)
    /// The recording ended before the person let go; Use it and Discard are
    /// offered.
    case stopped
    /// A plain sentence pointing to Settings, such as when the microphone is off.
    case notice(sentence: String)

    static let transcribingSentence = String(localized: .Voice.voiceWorking)
    static let releaseToCancel = String(localized: .Voice.voiceReleaseCancel)
    static let stoppedSentence = String(localized: .Voice.voiceRecordingStopped)

    static func timer(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension RefusalReason {
    /// Why a recording wasn't turned into text. It names no computer, because another one than the Fonso's may have tried.
    var voiceTrouble: Trouble? { trouble(on: nil, changes: true) }
}

/// The recording strip that stands in the message bar's capsule in place of
/// the text and the send control. The field stays where it is, invisible, so
/// the keyboard stays up through a recording.
///
/// Its actions have a hierarchy: the one the person most likely wants (Try
/// again, Settings) is a small filled capsule in the send button's ink, and
/// the way out (Cancel, Discard, OK) is quiet secondary text.
final class VoiceComposerStrip: UIView {
    var onCancelTranscription: (() -> Void)?
    var onTryAgain: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onDismissNotice: (() -> Void)?

    private(set) var state: VoiceStripState = .hidden

    private let dot = UIView()
    private let trash = UIImageView(image: UIImage(
        systemName: "trash",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
    let levelBars = VoiceLevelBarsView()
    private let label = UILabel()
    private let timer = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// The filled capsule: Try again, Settings.
    private let primary = UIButton(configuration: .filled())
    /// The quiet way out: Cancel, Discard, OK.
    private let secondary = UIButton(configuration: .plain())
    private let row = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "message-composer-voice-strip"
        tintColor = AgentPagePalette.UIColors.ink

        dot.backgroundColor = AgentPagePalette.UIColors.brick
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8),
        ])
        trash.tintColor = AgentPagePalette.UIColors.brick
        trash.contentMode = .center
        trash.setContentHuggingPriority(.required, for: .horizontal)

        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.85
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        timer.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        timer.textColor = AgentPagePalette.UIColors.ink
        timer.setContentCompressionResistancePriority(.required, for: .horizontal)
        timer.setContentHuggingPriority(.required, for: .horizontal)
        timer.accessibilityIdentifier = "message-composer-voice-timer"

        spinner.color = AgentPagePalette.UIColors.inkSoft
        spinner.hidesWhenStopped = true

        levelBars.setContentHuggingPriority(.defaultLow, for: .horizontal)
        levelBars.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        levelBars.accessibilityIdentifier = "message-composer-voice-level"

        for button in [primary, secondary] {
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        primary.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        secondary.addTarget(self, action: #selector(secondaryTapped), for: .touchUpInside)

        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        for view in [dot, trash, spinner, label, levelBars, timer, secondary, primary] as [UIView] {
            row.addArrangedSubview(view)
        }
        row.setCustomSpacing(4, after: trash)
        row.setCustomSpacing(2, after: secondary)
        row.setCustomSpacing(4, after: label)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        apply(.hidden)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// The sentence the strip shows now; for tests and VoiceOver.
    var shownText: String? { label.isHidden ? nil : label.text }
    var shownAccessibilityText: String? { label.isHidden ? nil : label.accessibilityLabel }
    var shownTimer: String? { timer.isHidden ? nil : timer.text }
    /// The actions shown, quiet one first.
    var buttonTitles: [String] {
        [secondary, primary].filter { !$0.isHidden }.compactMap { $0.configuration?.title }
    }
    /// The filled action's title, when one shows.
    var filledButtonTitle: String? { primary.isHidden ? nil : primary.configuration?.title }
    var showsTrash: Bool { !trash.isHidden }
    /// Whether the sentence fits whole in the lines it may take, at the
    /// smallest size the label may shrink to, so no ellipsis is drawn; for tests.
    var sentenceIsWhole: Bool {
        guard !label.isHidden, let text = label.text, let full = label.font, label.bounds.width > 0 else { return true }
        // The label may shrink its font this far before it would cut the text.
        let font = label.adjustsFontSizeToFitWidth ? full.withSize(full.pointSize * label.minimumScaleFactor) : full
        let needed = (text as NSString).boundingRect(
            with: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil)
        let lines = label.numberOfLines == 0 ? Int.max : label.numberOfLines
        return needed.height <= font.lineHeight * CGFloat(lines) + 0.5
    }

    private func setFilled(_ title: String) {
        var configuration = UIButton.Configuration.filled()
        configuration.title = title
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = AgentPagePalette.UIColors.ink
        configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 13, weight: .semibold)
            return attributes
        }
        primary.configuration = configuration
        primary.isHidden = false
    }

    private func setQuiet(_ title: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.baseForegroundColor = AgentPagePalette.UIColors.inkSoft
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 15, weight: .regular)
            return attributes
        }
        secondary.configuration = configuration
        secondary.isHidden = false
    }

    func apply(_ state: VoiceStripState) {
        self.state = state
        dot.isHidden = true
        trash.isHidden = true
        levelBars.isHidden = true
        timer.isHidden = true
        label.isHidden = true
        primary.isHidden = true
        secondary.isHidden = true
        spinner.stopAnimating()
        label.font = .systemFont(ofSize: 15)
        label.textColor = AgentPagePalette.UIColors.ink
        label.numberOfLines = 1
        label.accessibilityLabel = nil
        switch state {
        case .hidden:
            break
        case let .recording(elapsed, cancelArmed):
            timer.isHidden = false
            timer.text = VoiceStripState.timer(elapsed)
            if cancelArmed {
                trash.isHidden = false
                label.isHidden = false
                label.text = VoiceStripState.releaseToCancel
                label.font = .systemFont(ofSize: 15, weight: .semibold)
                label.textColor = AgentPagePalette.UIColors.brick
                timer.textColor = AgentPagePalette.UIColors.inkSoft
            } else {
                dot.isHidden = false
                levelBars.isHidden = false
                timer.textColor = AgentPagePalette.UIColors.ink
            }
            accessibilityLabel = cancelArmed
                ? VoiceStripState.releaseToCancel : String(localized: .Voice.voiceSpokenRecording(time: timer.text ?? ""))
        case .transcribing:
            spinner.startAnimating()
            label.isHidden = false
            label.text = VoiceStripState.transcribingSentence
            setQuiet(String(localized: .Voice.voiceCancel))
            accessibilityLabel = label.text
        case let .failed(sentence, accessibilitySentence, told):
            showSentence(sentence, accessibilitySentence: spokenReason(told).map { "\(sentence) \($0)" } ?? accessibilitySentence)
            setQuiet(String(localized: .Voice.voiceDiscard))
            setFilled(String(localized: .Voice.voiceTryAgain))
        case .stopped:
            showSentence(VoiceStripState.stoppedSentence)
            setQuiet(String(localized: .Voice.voiceDiscard))
            setFilled(String(localized: .Voice.voiceUseRecording))
        case let .notice(sentence):
            showSentence(sentence)
            setQuiet(String(localized: .Voice.voiceNoticeOk))
            setFilled(String(localized: .Voice.voiceMicSettings))
        }
    }

    /// Whether another place of the page shows the computer's reason. If none does, VoiceOver reads it here.
    var isReasonShownElsewhere = false {
        didSet { if isReasonShownElsewhere != oldValue, case .failed = state { apply(state) } }
    }

    private func spokenReason(_ told: RefusalReason?) -> String? {
        guard !isReasonShownElsewhere, let trouble = told?.voiceTrouble else { return nil }
        return [trouble.first.says, trouble.first.help].compactMap(\.self).map { CauseText().string($0) }.joined(separator: " ")
    }

    /// A sentence beside actions: secondary ink, and two lines when it needs them.
    private func showSentence(_ sentence: String, accessibilitySentence: String? = nil) {
        label.isHidden = false
        label.text = sentence
        label.font = .systemFont(ofSize: 14)
        label.textColor = AgentPagePalette.UIColors.inkSoft
        label.numberOfLines = 2
        label.accessibilityLabel = accessibilitySentence
        accessibilityLabel = accessibilitySentence ?? sentence
    }

    @objc private func primaryTapped() {
        switch state {
        case .failed, .stopped: onTryAgain?()
        case .notice: onOpenSettings?()
        default: break
        }
    }

    @objc private func secondaryTapped() {
        switch state {
        case .transcribing: onCancelTranscription?()
        case .failed, .stopped: onDiscard?()
        case .notice: onDismissNotice?()
        default: break
        }
    }
}

/// The live level of a recording: rounded vertical bars, one per recent level
/// reading, the newest at the right and the rest sliding left as new ones
/// arrive. Silence draws short round dots.
final class VoiceLevelBarsView: UIView {
    static let barWidth: CGFloat = 3
    static let barGap: CGFloat = 2
    static let sampleCapacity = 120
    private(set) var levels: [CGFloat] = []
    private let bars = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(bars)
        isUserInteractionEnabled = false
        // The secondary ink changes between light and dark; the bars follow it.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: VoiceLevelBarsView, _) in
            view.redraw()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 22) }

    func push(_ level: CGFloat) {
        levels.append(max(0, min(1, level)))
        if levels.count > Self.sampleCapacity { levels.removeFirst(levels.count - Self.sampleCapacity) }
        redraw()
    }

    /// Sets every reading at once, oldest first, for renders and tests.
    func setLevels(_ values: [CGFloat]) {
        levels = Array(values.suffix(Self.sampleCapacity)).map { max(0, min(1, $0)) }
        redraw()
    }

    /// How many bars fit across the view now.
    var barCount: Int { max(0, Int((bounds.width + Self.barGap) / (Self.barWidth + Self.barGap))) }

    /// The bars' frames, newest last; for tests.
    var barFrames: [CGRect] {
        let count = min(barCount, levels.count)
        let shown = levels.suffix(count)
        let step = Self.barWidth + Self.barGap
        return shown.enumerated().map { index, level in
            let height = max(Self.barWidth, level * bounds.height)
            let x = bounds.width - CGFloat(count - index) * step + Self.barGap
            return CGRect(x: x, y: bounds.midY - height / 2, width: Self.barWidth, height: height)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bars.frame = bounds
        redraw()
    }

    private func redraw() {
        bars.fillColor = AgentPagePalette.UIColors.inkSoft.resolvedColor(with: traitCollection).cgColor
        let path = UIBezierPath()
        for frame in barFrames {
            path.append(UIBezierPath(roundedRect: frame, cornerRadius: Self.barWidth / 2))
        }
        bars.path = path.cgPath
    }
}
