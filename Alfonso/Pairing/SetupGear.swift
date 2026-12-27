import UIKit

/// The gear above the setup pages, where a page's top bar would have its action. It belongs to none of them, so it stands still while
/// they change. Home's menu leads to Settings later, but there's no home without a computer.
@MainActor
final class SetupGear: UIButton {
    static let side = PaperPageTopBar.buttonSide

    init(open: @escaping () -> Void) {
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: Self.side, height: Self.side)))
        var glass = UIButton.Configuration.glass()
        glass.contentInsets = .zero
        glass.cornerStyle = .capsule
        glass.baseForegroundColor = PaperPalette.ink
        glass.image = UIImage(systemName: "gearshape",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold, scale: .small))
        configuration = glass
        accessibilityLabel = String(localized: .Settings.menuSettings)
        addAction(UIAction { _ in open() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }
}
