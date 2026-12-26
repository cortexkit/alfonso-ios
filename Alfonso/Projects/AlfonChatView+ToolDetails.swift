import UIKit

extension AlfonChatViewController {
    var showsToolDetails: Bool {
        guard let values = levelWiring.values else { return false }
        return values.tokens || values.seal
    }

    private var canReadToolDetails: Bool {
        showsToolDetails && toolDetailsPageVisible && isInView && isViewLoaded && view.window != nil
            && isForeground() && routeIsActive && sessionRoute != nil && !readsHaveMoved
    }

    func updateToolDetailsVisibility() {
        guard canReadToolDetails else { toolContextDetails.cancel(); return }
        collectionController.reportToolDetailsViewport()
    }

    func readVisibleToolDetails(page: Int, messageIDs: [String]) {
        guard let sessionRunner else { return }
        toolContextDetails.update(enabled: showsToolDetails, onScreen: canReadToolDetails,
                                  page: page, visibleIDs: messageIDs) { [weak self, client, harness, session] ids, version in
            // Chat detail can turn off tokens and the drop mark before the
            // queued read is cancelled.
            guard self?.canReadToolDetails == true else {
                self?.toolContextDetails.cancel()
                throw CancellationError()
            }
            defer {
                if self?.canReadToolDetails != true { self?.toolContextDetails.cancel() }
            }
            return try await client.magicContextToolStates(
                runner: sessionRunner, harness: harness, session: session, messageIDs: ids, ifVersion: version)
        }
    }
}
