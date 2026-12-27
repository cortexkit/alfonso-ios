import UIKit

@MainActor
final class ReceivedPeerMessageCard: UIControl {
    private static let inset: CGFloat = 12
    private static let verticalInset: CGFloat = 10
    private static let headerHeight = CreatureImageView.markedSide
    private static let gap: CGFloat = 6
    private let creature = CreatureImageView(side: headerHeight, shape: .transcript)
    private let title = UILabel()
    private let time = UILabel()
    private let excerpt: UILabel

    init(message: ReceivedPeerMessage) {
        excerpt = Self.preview(message.excerpt)
        super.init(frame: .zero)
        let agent = AgentCreatureDirectory.shared.entry(agentID: message.sender.id)
        creature.image = agent?.creature ?? UIImage(systemName: "person.crop.circle.fill")
        AgentCreatureImages.follow(creature, agentID: message.sender.id) { view, image in
            if view.image !== image { view.image = image }
        }
        creature.tintColor = AgentPagePalette.UIColors.inkSoft
        title.text = String(localized: .Chat.messageFrom(name: agent?.name ?? message.sender.displayName))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = AgentPagePalette.UIColors.ink
        title.lineBreakMode = .byTruncatingTail
        time.text = PeerMessageTime.label(message.arrivedAt)
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        time.textColor = AgentPagePalette.UIColors.inkSoft
        time.textAlignment = .right
        [creature, title, time, excerpt].forEach(addSubview)
        backgroundColor = AgentPagePalette.UIColors.transcriptCard
        layer.cornerRadius = 12
        layer.borderWidth = 0.5
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "transcript-received-peer-message"
        accessibilityLabel = [title.text, time.text, excerpt.attributedText?.string].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = String(localized: .Chat.messageOpensThread)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchUpInside)
        return true
    }

    static func height(for message: ReceivedPeerMessage, width: CGFloat) -> CGFloat {
        verticalInset * 2 + headerHeight + (message.excerpt.isEmpty ? 0 : gap + previewHeight(preview(message.excerpt), width: width))
    }

    private static func preview(_ text: String) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 3
        let ink = AgentPagePalette.UIColors.ink
        let attributed = NSMutableAttributedString(attributedString: MarkdownAttributedText.inline(
            text, font: .systemFont(ofSize: 14), lineSpacing: 0, color: ink))
        attributed.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: attributed.length))
        label.attributedText = attributed
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private static func previewHeight(_ label: UILabel, width: CGFloat) -> CGFloat {
        let size = CGSize(width: max(1, width - inset * 2), height: .greatestFiniteMagnitude)
        return ceil(label.sizeThatFits(size).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        let inset = Self.inset, y = Self.verticalInset, header = Self.headerHeight, gap = Self.gap
        let contentWidth = max(1, bounds.width - inset * 2)
        let timeWidth = min(ceil(time.intrinsicContentSize.width), contentWidth / 2)
        creature.frame = CGRect(x: inset, y: y, width: header, height: header)
        title.frame = CGRect(x: inset + header + gap, y: y,
                             width: max(0, contentWidth - header - gap * 2 - timeWidth), height: header)
        time.frame = CGRect(x: bounds.width - inset - timeWidth, y: y, width: timeWidth, height: header)
        excerpt.frame = CGRect(x: inset, y: y + header + gap, width: contentWidth,
                               height: excerpt.attributedText?.length == 0 ? 0 : Self.previewHeight(excerpt, width: bounds.width))
    }
}

enum PeerMessageTime {
    static func label(_ milliseconds: Int64) -> String {
        SentenceValues().time(Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }
}
