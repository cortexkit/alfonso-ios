import UIKit

/// Why the older messages of a chat can't be read, though they are there. After somebody has undone an update of CortexKit on a computer, only
/// the newer version can read what it had written.
enum OlderMessagesMissing: Equatable, Sendable {
    case needsUpdate
    /// Another cause, also one that this app doesn't know. Nobody knows then what would help, so the words give no advice.
    case other

    static let needsUpdateCause = "sealed_history_not_requested"

    /// `said` is what the chat's own entry says about them. It says something only while there are such messages, so words that this app can't
    /// read still mean that they are there.
    init?(_ said: Any?) {
        guard let said, !(said is NSNull) else { return nil }
        self = (said as? [String: Any])?["cause"] as? String == Self.needsUpdateCause ? .needsUpdate : .other
    }

    func sentence(computerName: String?) -> String {
        switch self {
        case .needsUpdate: String(localized: .Chat.olderNeedUpdate(computer: computerName))
        case .other: String(localized: .Chat.olderUnavailable)
        }
    }
}

/// The quiet first line of such a chat, above its oldest message. It has no time, no sender and nothing to tap.
final class OlderMessagesMissingView: UIView {
    private static let side: CGFloat = 20
    private let words: UILabel

    private static func label(_ sentence: String, _ category: UIContentSizeCategory) -> UILabel {
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        let label = AskPageUI.text(sentence, .preferredFont(forTextStyle: .footnote, compatibleWith: traits), AgentPagePalette.UIColors.inkSoft)
        label.textAlignment = .center
        return label
    }

    static func height(for sentence: String, width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        ceil(label(sentence, category).sizeThatFits(CGSize(width: max(1, width - 2 * side), height: .greatestFiniteMagnitude)).height)
    }

    init(_ sentence: String, category: UIContentSizeCategory) {
        words = Self.label(sentence, category)
        super.init(frame: .zero)
        words.accessibilityIdentifier = "transcript-older-missing"
        addSubview(words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        words.frame = bounds.insetBy(dx: Self.side, dy: 0)
    }
}
