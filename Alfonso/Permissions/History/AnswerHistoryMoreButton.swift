import UIKit

/// The "…" in the Permissions page's bar, which offers to delete a computer's
/// history. It's there only while a history that can be deleted is shown.
final class AnswerHistoryMoreButton: UIButton {
    struct Computer: Equatable {
        let id: String
        let title: String
    }

    private let choose: (PermissionsComputer) -> Void
    private var shown: [Computer] = []

    init(choose: @escaping (PermissionsComputer) -> Void) {
        self.choose = choose
        super.init(frame: .zero)
        var style = UIButton.Configuration.glass()
        style.cornerStyle = .capsule
        style.contentInsets = .zero
        style.baseForegroundColor = PaperPalette.ink
        style.image = UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(
            pointSize: 17, weight: .semibold, scale: .small))
        configuration = style
        showsMenuAsPrimaryAction = true
        accessibilityLabel = String(localized: .Permissions.answersMore)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// With several computers each line names its own.
    static func computers(of history: AnswerHistoryModel) -> [Computer] {
        let names = history.names
        return history.computers.filter { history.deletable.contains($0.id) }.map { computer in
            Computer(id: computer.id, title: history.computers.count > 1
                ? String(localized: .Permissions.answersDeleteMenuOn(computer: names.computer(computer.id))) : String(localized: .Permissions.answersDeleteMenu))
        }
    }

    /// The bar belongs to the page's base, which knows no menus, so the button
    /// is laid over the place where a bar's own trailing button stands.
    func show(_ computers: [Computer], among paired: [PermissionsComputer], on view: UIView) {
        guard computers != shown || (superview == nil && !computers.isEmpty) else { return }
        shown = computers
        menu = UIMenu(children: computers.compactMap { row in
            guard let computer = paired.first(where: { $0.id == row.id }) else { return nil }
            return UIAction(title: row.title, image: UIImage(systemName: "trash"), attributes: .destructive) { [choose] _ in choose(computer) }
        })
        isHidden = computers.isEmpty
        if superview == nil { view.addSubview(self) }
        // Read after the bar's title and before the page.
        var elements = (view.accessibilityElements ?? []).filter { ($0 as? UIView) !== self }
        if !isHidden { elements.insert(self, at: min(1, elements.count)) }
        view.accessibilityElements = elements
        place(on: view)
    }

    func place(on view: UIView) {
        guard superview === view else { return }
        let safe = view.safeAreaLayoutGuide.layoutFrame, side = PaperPageTopBar.buttonSide
        let isRightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        frame = CGRect(x: isRightToLeft ? safe.minX + 16 : safe.maxX - 16 - side, y: safe.minY + 4, width: side, height: side)
        view.bringSubviewToFront(self)
    }
}
