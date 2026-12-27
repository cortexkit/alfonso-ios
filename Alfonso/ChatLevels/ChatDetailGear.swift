import Observation
import UIKit

/// Keeps each chat's gear in step with its wiring, including agent IDs that arrive after mounting.
@MainActor
final class ChatDetailGear {
    static let accessibilityLabel = String(localized: .ChatLevels.chatDetail)
    static let symbol = "gearshape"

    private weak var button: UIButton?
    private weak var barItem: UIBarButtonItem?
    private weak var host: UIViewController?
    private weak var chat: AlfonChatViewController?
    private var generation = 0

    init(button: UIButton, host: UIViewController, barItem: UIBarButtonItem? = nil) {
        self.button = button
        self.barItem = barItem
        self.host = host
        button.accessibilityLabel = Self.accessibilityLabel
        button.accessibilityIdentifier = "chat-detail.gear"
        button.addAction(UIAction { [weak self] _ in self?.open() }, for: .touchUpInside)
    }

    func follow(_ chat: AlfonChatViewController?) {
        self.chat = chat
        generation += 1
        observe(generation)
    }

    private func observe(_ generation: Int) {
        let enabled = withObservationTracking {
            chat?.levelWiring.gearEnabled == true
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.observe(generation)
            }
        }
        // A navigation bar can copy its item's enabled state onto the custom button.
        barItem?.isEnabled = enabled
        button?.isEnabled = enabled
    }

    private func open() {
        guard let button, button.isEnabled, !button.isHidden, button.window != nil,
              let host, let chat, let sheet = chat.levelWiring.makeSheet(agentName: chat.agentLabel) else { return }
        // The container replaces the home shell when the width class changes.
        // Present from it so it can dismiss the sheet before removing the old gear.
        let presenter = (host.parent as? HomeShellContainerViewController) ?? host
        guard presenter.presentedViewController == nil else { return }
        sheet.present(from: presenter, anchoredTo: button)
    }

    static func dismiss(from host: UIViewController) {
        (host.presentedViewController as? ChatDetailSheet)?.dismiss(animated: false)
    }
}
