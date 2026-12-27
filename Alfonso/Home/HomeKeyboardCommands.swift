import UIKit

/// Builds the home screen's keyboard commands once, for both the phone-width
/// layout and the wide iPad layout. The closures read the current agent order
/// when a key arrives, so a fleet refresh never leaves a command pointing at
/// an old order.
@MainActor
final class HomeKeyboardCommandTarget: NSObject {
    private let agentIDs: () -> [String]
    private let focusedAgentID: () -> String?
    private let openAgent: (String) -> Void
    private let openGrid: (() -> Void)?
    private let openBell: () -> Void

    init(
        agentIDs: @escaping () -> [String],
        focusedAgentID: @escaping () -> String?,
        openAgent: @escaping (String) -> Void,
        openGrid: (() -> Void)? = nil,
        openBell: @escaping () -> Void
    ) {
        self.agentIDs = agentIDs
        self.focusedAgentID = focusedAgentID
        self.openAgent = openAgent
        self.openGrid = openGrid
        self.openBell = openBell
        super.init()
    }

    var commands: [UIKeyCommand] {
        let agents = (1...9).map { number in
            UIKeyCommand(
                input: String(number), modifierFlags: .command,
                action: #selector(openNumberedAgent(_:)),
                discoverabilityTitle: String(localized: .Home.keyFonsoNumber(number: number)))
        }
        let navigation = [
            UIKeyCommand(
                input: "[", modifierFlags: .command, action: #selector(moveAgent(_:)),
                discoverabilityTitle: String(localized: .Home.keyPreviousFonso)),
            UIKeyCommand(
                input: "]", modifierFlags: .command, action: #selector(moveAgent(_:)),
                discoverabilityTitle: String(localized: .Home.keyNextFonso)),
            UIKeyCommand(
                input: "b", modifierFlags: .command, action: #selector(openNeedsYou),
                discoverabilityTitle: String(localized: .Home.bellTitle)),
        ]
        guard openGrid != nil else { return agents + navigation }
        return agents + navigation + [UIKeyCommand(
            input: "0", modifierFlags: .command, action: #selector(openAllAgents),
            discoverabilityTitle: String(localized: .Home.deskAllFonsos))]
    }

    @objc private func openNumberedAgent(_ command: UIKeyCommand) {
        guard let input = command.input, let number = Int(input), number > 0 else { return }
        let ids = agentIDs()
        guard number <= ids.count else { return }
        openAgent(ids[number - 1])
    }

    @objc private func moveAgent(_ command: UIKeyCommand) {
        let ids = agentIDs()
        guard let focused = focusedAgentID(), let current = ids.firstIndex(of: focused) else { return }
        let offset = command.input == "[" ? -1 : 1
        let next = current + offset
        // The ends are deliberate stops: a reader can hold a direction without
        // unexpectedly jumping back to the other end of the fleet.
        guard ids.indices.contains(next) else { return }
        openAgent(ids[next])
    }

    @objc private func openAllAgents() { openGrid?() }
    @objc private func openNeedsYou() { openBell() }
}

/// Escape follows UIKit's visible navigation rather than home's state: a pushed
/// page goes back one page, and a sheet closes from whichever controller
/// presented it. Handling it in the app delegate also covers routes pushed by
/// the SwiftUI stack, where the home controller is no longer on screen.
@MainActor
enum HomeKeyboardEscape {
    static func command(target: AnyObject, action: Selector) -> UIKeyCommand {
        UIKeyCommand(
            input: UIKeyCommand.inputEscape, modifierFlags: [], action: action,
            discoverabilityTitle: String(localized: .Home.keyBack))
    }

    static func close(in window: UIWindow?) {
        guard let root = window?.rootViewController else { return }
        var visible = root
        while let presented = visible.presentedViewController, !presented.isBeingDismissed {
            visible = presented
        }
        let page = (visible as? UINavigationController)?.topViewController ?? visible
        guard !page.isModalInPresentation else {
            (page as? GuardedPageDismissal)?.attemptedGuardedDismissal()
            return
        }
        if let navigation = visible as? UINavigationController,
           navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
            return
        }
        if visible.presentingViewController != nil {
            dismissSheet(visible)
            return
        }
        if let navigation = visible.navigationController,
           navigation.viewControllers.count > 1 {
            navigation.popViewController(animated: true)
        }
    }

    private static func dismissSheet(_ controller: UIViewController) {
        guard !controller.isModalInPresentation else { return }
        guard let presentation = controller.presentationController else {
            controller.dismiss(animated: true)
            return
        }
        let delegate = presentation.delegate
        if delegate?.presentationControllerShouldDismiss?(presentation) == false { return }
        // UIKit sends these for a swipe-down but not for a programmatic dismiss.
        // Mirror the swipe so SwiftUI bindings and the app's own sheet state are
        // settled before the same screen tries to present again.
        delegate?.presentationControllerWillDismiss?(presentation)
        controller.dismiss(animated: true) {
            delegate?.presentationControllerDidDismiss?(presentation)
        }
    }
}
