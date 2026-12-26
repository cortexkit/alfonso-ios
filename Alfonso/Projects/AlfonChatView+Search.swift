import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    func confirmSessionRunner(_ runner: String?) {
        if sessionRunner != runner { toolContextDetails.reset() }
        sessionRunner = runner
        updateToolDetailsVisibility()
        if isViewLoaded && isInView { readSearchAvailability() }
    }

    func readSearchAvailability() {
        guard routeIsActive, sessionRoute != nil else { return }
        guard !chatNotReadable else { return }
        searchAvailability.didChange = { [weak self] in self?.onSearchAvailabilityChanged?() }
        guard let sessionRunner else { return }
        Task { [weak self] in
            guard let self else { return }
            await searchAvailability.read(client: client, runner: sessionRunner, harness: harness, session: session)
            guard routeIsActive else { return }
            creaturePanelModel?.seedContext(searchAvailability.context)
            onSearchAvailabilityChanged?()
        }
    }

    func openHistorySearch() {
        guard !chatNotReadable else { return }
        guard searchAvailability.isVisible, routeIsActive, sessionRoute != nil, let sessionRunner else { return }
        view.endEditing(true)
        let search = ChatHistorySearch(client: client, runner: sessionRunner, harness: harness, session: session, availability: searchAvailability)
        let host = ChatHistorySearchScreen(search: search, agentName: agentLabel) { [weak self] in
            self?.dismiss(animated: true) { [weak self] in
                Task { [weak self] in
                    guard let self, routeIsActive else { return }
                    jumpTapped()
                }
            }
        }
        present(host, animated: true)
    }
}
