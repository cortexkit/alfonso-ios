import Observation
import UIKit

/// The optional facts line reserves the same space under a chip or a tool row.
@MainActor
final class ToolDetailsLineView: UIView {
    static let reservedHeight: CGFloat = 18

    let call: AgentToolCall?
    let messageID: String?
    private let line = UILabel()
    private let pill = UILabel()
    private let pillBackground = UIView()

    init(call: AgentToolCall?, messageID: String?, store: ToolContextDetailsStore) {
        self.call = call
        self.messageID = messageID
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(line)
        addSubview(pillBackground)
        pillBackground.addSubview(pill)
        line.font = .systemFont(ofSize: 12)
        line.textColor = .secondaryLabel
        line.lineBreakMode = .byTruncatingTail
        pill.text = String(localized: .Chat.chipStamped)
        pill.font = .systemFont(ofSize: 11, weight: .semibold)
        pill.textColor = UIColor { $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.58, green: 0.30, blue: 0, alpha: 1) }
        pillBackground.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.15)
        pillBackground.layer.cornerRadius = 7
        observe(store)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func observe(_ store: ToolContextDetailsStore) {
        let details = withObservationTracking {
            guard let call, let messageID else { return nil as ToolContextDetails? }
            return store.details(for: call, messageID: messageID)
        } onChange: { [weak self, weak store] in
            Task { @MainActor in
                guard let store else { return }
                self?.observe(store)
            }
        }
        let duration = call.flatMap { ToolDetailsView.duration($0) }
        // A part the model never received has no meaningful token count;
        // naming that replaces the count instead of printing "0 tokens".
        let tokens: String?
        if details?.notSent == true {
            tokens = String(localized: .Chat.stepNotSent)
        } else {
            tokens = details?.tokens.map {
                String(localized: .Chat.stepTokens(number: SessionDiagnosticsPresentation.tokens($0), count: Int(clamping: $0)))
            }
        }
        line.text = [duration, tokens].compactMap(\.self).joined(separator: " · ")
        line.isHidden = line.text?.isEmpty != false
        pillBackground.isHidden = details?.isStamped != true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = min(ToolChipView.horizontalPadding, bounds.width)
        let textSize = line.intrinsicContentSize
        let pillSize = pill.intrinsicContentSize
        let pillWidth = pillBackground.isHidden ? 0 : min(pillSize.width + 10, bounds.width - inset)
        let gap: CGFloat = pillWidth > 0 && !line.isHidden ? 5 : 0
        let textWidth = line.isHidden ? 0 : min(textSize.width, max(0, bounds.width - inset - gap - pillWidth))
        line.frame = CGRect(x: inset, y: 0, width: textWidth, height: Self.reservedHeight)
        pillBackground.frame = CGRect(x: inset + textWidth + gap, y: 2, width: pillWidth, height: 14)
        pill.frame = pillBackground.bounds.insetBy(dx: min(5, pillWidth / 2), dy: 0)
    }
}

@MainActor
final class ToolDetailsView: UIView {
    static let reservedHeight = ToolDetailsLineView.reservedHeight
    static let minimumWidth: CGFloat = 180

    let chip: ToolChipView
    var messageID: String? { detailsLine.messageID }
    private let detailsLine: ToolDetailsLineView

    init(chip: ToolChipView, messageID: String?, store: ToolContextDetailsStore) {
        self.chip = chip
        detailsLine = ToolDetailsLineView(call: chip.call, messageID: messageID, store: store)
        super.init(frame: .zero)
        addSubview(chip)
        addSubview(detailsLine)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func duration(_ call: AgentToolCall, locale: Locale = .current) -> String? {
        guard call.phase != .running, let start = call.startedAtMs, let finish = call.finishedAtMs else { return nil }
        let (ms, overflow) = finish.subtractingReportingOverflow(start)
        guard !overflow, ms >= 0 else { return nil }
        if ms >= 60_000 {
            let seconds = ms / 1000
            return String(localized: .Chat.countdownMinutesSeconds(minutes: String(seconds / 60), seconds: String(seconds % 60)))
        }
        return String(localized: .Chat.countdownSeconds(
            count: SentenceValues(locale: locale).number(Double(ms) / 1000, decimals: 0...1)))
    }

    static func size(chip natural: CGSize, width: CGFloat) -> CGSize {
        return CGSize(width: min(width, max(natural.width, minimumWidth)), height: natural.height + reservedHeight)
    }

    override var intrinsicContentSize: CGSize { Self.size(chip: chip.intrinsicContentSize, width: .greatestFiniteMagnitude) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let chipSize = chip.size(fitting: bounds.width)
        chip.frame = CGRect(origin: .zero, size: chipSize)
        detailsLine.frame = CGRect(x: 0, y: chipSize.height, width: bounds.width, height: Self.reservedHeight)
    }
}
