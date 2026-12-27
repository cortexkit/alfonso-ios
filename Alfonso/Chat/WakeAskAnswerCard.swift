import UIKit

@MainActor
class TwoLineWakeCard: UIControl {
    static let inset: CGFloat = 12
    static let verticalInset: CGFloat = 10
    private static let headerHeight = CreatureImageView.markedSide
    private static let gap: CGFloat = 6
    private static let questionFont = UIFont.systemFont(ofSize: 14)
    private static var questionHeight: CGFloat { ceil(questionFont.lineHeight) }

    private let mark: UIView
    private let headline = UILabel()
    private let question = UILabel()

    init(mark: UIView, title: String, detail: String, identifier: String, hint: String?) {
        self.mark = mark
        super.init(frame: .zero)
        headline.text = Self.singleLine(title)
        headline.font = .systemFont(ofSize: 15, weight: .semibold)
        headline.textColor = AgentPagePalette.UIColors.ink
        question.text = Self.singleLine(detail)
        question.font = Self.questionFont
        question.textColor = AgentPagePalette.UIColors.inkSoft
        for label in [headline, question] {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        [mark, headline, question].forEach(addSubview)
        Self.styleFrame(self)
        isAccessibilityElement = true
        isUserInteractionEnabled = hint != nil
        accessibilityTraits = hint == nil ? .staticText : .button
        accessibilityIdentifier = identifier
        accessibilityLabel = "\(title), \(detail)"
        accessibilityHint = hint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button) else { return false }
        sendActions(for: .touchUpInside)
        return true
    }

    static var height: CGFloat { verticalInset * 2 + headerHeight + gap + questionHeight }

    static func styleFrame(_ view: UIView) {
        view.backgroundColor = AgentPagePalette.UIColors.transcriptCard
        view.layer.cornerRadius = 12
        view.layer.borderWidth = 0.5
    }

    static func updateFrameBorder(_ view: UIView) {
        view.layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: view.traitCollection).cgColor
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        Self.updateFrameBorder(self)
        let inset = Self.inset, top = Self.verticalInset, header = Self.headerHeight, gap = Self.gap
        let width = max(1, bounds.width - inset * 2)
        mark.frame = CGRect(x: inset, y: top, width: header, height: header)
        headline.frame = CGRect(x: inset + header + gap, y: top,
                                width: max(0, width - header - gap), height: header)
        question.frame = CGRect(x: inset, y: top + header + gap, width: width, height: Self.questionHeight)
    }
}

@MainActor
final class WakeAskAnswerCard: TwoLineWakeCard {
    init(answer: WakeAskAnswer) {
        let person = answer.by == .person
        let mark = UIImageView(image: UIImage(systemName: person ? "checkmark" : "circle.fill", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: person ? 13 : 6, weight: .semibold)))
        mark.contentMode = .center
        mark.tintColor = person ? .systemGreen : .systemGray
        super.init(mark: mark, title: answer.headline, detail: answer.question,
                   identifier: "transcript-wake-ask-answer", hint: String(localized: .Chat.wakeOpensAsk))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

@MainActor
final class WakeNoticeCard: TwoLineWakeCard {
    init(notice: WakeNotice, roomTitle: String? = nil, open: (() -> Void)? = nil) {
        let title: String
        let symbol: String
        let destinationHint: String?
        switch notice.content {
        case let .room(_, _, count):
            if let roomTitle, !roomTitle.isEmpty {
                title = count == 1 ? String(localized: .Chat.wakeRoom(room: roomTitle))
                    : "\(String(localized: .Chat.wakeRoom(room: roomTitle))) · \(String(localized: .Chat.wakePosts(number: String(count), count: Int(clamping: count))))"
            } else {
                title = String(localized: .Chat.wakeARoom)
            }
            symbol = "bubble.left.and.bubble.right"
            destinationHint = String(localized: .Chat.wakeOpensRoom)
        case .workerQuestion:
            (title, symbol, destinationHint) = (String(localized: .Chat.wakeWorkerAsks), "person.crop.circle.badge.questionmark", nil)
        case .workResult:
            (title, symbol, destinationHint) = (String(localized: .Chat.wakeWorkerFinished), "checklist", String(localized: .Chat.wakeOpensWork))
        case .sidekickAnswer:
            (title, symbol, destinationHint) = (String(localized: .Chat.wakeSidekick), "magnifyingglass", nil)
        case .approvalCard:
            (title, symbol, destinationHint) = (String(localized: .Chat.wakeApproval), "checkmark.shield", nil)
        case let .notice(titleText):
            (title, symbol, destinationHint) = (titleText, "bell", nil)
        }
        let mark = UIImageView(image: UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        mark.contentMode = .center
        mark.tintColor = AgentPagePalette.UIColors.inkSoft
        mark.backgroundColor = AgentPagePalette.UIColors.paper
        mark.layer.cornerRadius = CreatureImageView.markedSide * CreatureImageView.transcriptCornerRatio
        mark.layer.cornerCurve = .continuous
        super.init(mark: mark, title: title, detail: notice.excerpt,
                   identifier: "transcript-wake-notice", hint: open == nil ? nil : destinationHint)
        if let open, destinationHint != nil {
            addAction(UIAction { _ in open() }, for: .touchUpInside)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? AgentPagePalette.UIColors.paper : AgentPagePalette.UIColors.transcriptCard }
    }
}
