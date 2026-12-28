import Testing
import UIKit
@testable import Alfonso

@MainActor
final class ConnectionsPageHost {
    let window: UIWindow
    private weak var previous: UIWindow?

    init(_ root: UIViewController, category: UIContentSizeCategory = .large) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        // Hiding starts dismissal. Leave the root attached until the window
        // goes away so UIKit can finish its appearance callbacks.
        window.isHidden = true
        previous?.makeKey()
    }

    private func readyView() -> UIView? {
        var top = window.rootViewController
        while let current = top {
            if let presented = current.presentedViewController { top = presented }
            else if let navigation = current as? UINavigationController { top = navigation.topViewController }
            else { break }
        }
        (top as? MenuScrollPage)?.refresh()
        window.layoutIfNeeded()
        top?.view.layoutIfNeeded()
        return top?.view
    }

    func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    func texts() -> [String] {
        guard let root = readyView() else { return [] }
        return descendants(root).flatMap { view in
            [(view as? UILabel)?.text, (view as? UITextField)?.text, view.accessibilityLabel, view.accessibilityValue].compactMap { $0 }
        }
    }

    func view(_ id: String) -> UIView? { readyView().flatMap { descendants($0).first { $0.accessibilityIdentifier == id } } }

    func view(label: String) -> UIView? {
        readyView().flatMap { descendants($0).first { $0 is UIControl && $0.accessibilityLabel == label } }
    }

    func control<T: UIControl>(_ id: String, as type: T.Type) throws -> T {
        try #require(view(id) as? T, "Missing control \(id)")
    }

    func hit(_ target: UIControl) throws {
        var container = target.superview
        while let view = container, !(view is UIScrollView) { container = view.superview }
        if let scroll = container as? UIScrollView {
            scroll.scrollRectToVisible(target.convert(target.bounds.insetBy(dx: 0, dy: -10), to: scroll), animated: false)
            scroll.layoutIfNeeded()
        }
        let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: window)
        let hit = try #require(window.hitTest(point, with: nil), "No hit for \(target.accessibilityIdentifier ?? target.accessibilityLabel ?? "control")")
        try #require(hit === target || hit.isDescendant(of: target),
                     "Hit \(type(of: hit)) at \(point) instead of \(target.accessibilityIdentifier ?? target.accessibilityLabel ?? "control")")
    }

    func tap(_ id: String) throws {
        let button = try control(id, as: UIControl.self)
        try hit(button)
        #expect(button.isEnabled)
        UIView.performWithoutAnimation { button.sendActions(for: .touchUpInside) }
    }

    func tap(label: String) throws {
        let button = try #require(view(label: label) as? UIControl, "Missing button \(label)")
        try hit(button)
        #expect(button.isEnabled)
        UIView.performWithoutAnimation { button.sendActions(for: .touchUpInside) }
    }

    /// Presses Cancel in a form that holds something, and gives it up in the question that follows.
    func cancelAndDiscard(from page: UIViewController) async throws {
        try tap(label: "Cancel")
        try await readTestProgress("the question before the form closes did not appear") {
            let question = page.presentedViewController?.presentedViewController
            return question is PaperConfirmationController && question?.viewIfLoaded?.window != nil && question?.isBeingPresented == false
        }
        try tap(label: "Discard")
    }

    func choose(_ title: String, on id: String) throws {
        let button = try control(id, as: UIButton.self)
        try hit(button)
        #expect(button.isEnabled && button.showsMenuAsPrimaryAction)
        let choice = try #require(button.menu?.children.first { $0.title == title } as? UIAction)
        #expect(!choice.attributes.contains(.disabled))
        button.sendAction(choice)
    }

    func setSwitch(_ id: String, on: Bool) throws {
        let toggle = try control(id, as: UISwitch.self)
        try hit(toggle)
        #expect(toggle.isEnabled)
        toggle.setOn(on, animated: false)
        toggle.sendActions(for: .valueChanged)
    }
}
