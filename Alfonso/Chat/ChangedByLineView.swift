import AlfonsoBase
import UIKit

/// The small line under a message of the person's that modules changed before
/// the model got it: "Changed by Hide phones". Its bubble already shows the
/// changed words. Those the person typed are kept nowhere.
final class ChangedByLineView: UIView {
    private static let font = UIFont.systemFont(ofSize: 13)
    private let label = UILabel()

    init(modules: [String]) {
        super.init(frame: .zero)
        label.text = Self.text(modules)
        label.font = Self.font
        label.textAlignment = .right
        label.numberOfLines = 0
        label.textColor = AgentPagePalette.UIColors.inkSoft
        addSubview(label)
        accessibilityIdentifier = "transcript-changed-by"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// `modules` are ids, in the order in which the modules changed the message.
    /// They're named like the sender of a notice.
    static func text(_ modules: [String]) -> String {
        String(localized: .Chat.changedBy(modules: modules.map(ModuleNames.name).formatted(.list(type: .and).locale(SentenceValues().numbers))))
    }

    static func height(_ modules: [String], width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return ceil((text(modules) as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }
}
