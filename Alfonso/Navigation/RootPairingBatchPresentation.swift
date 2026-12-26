import Observation
import PhotosUI
import UIKit

/// A pairing sheet sits above the root's existing presentation, not in place of it.
@MainActor final class RootPairingBatchPresentation {
    private let batches: PairingBatchCoordinator
    private weak var root: UIViewController?
    private let isReady: () -> Bool
    private var running = false
    private var retry: Task<Void, Never>?
    private var sheet: PairingBatchSheet?
    private var sheetID: PairingBatchCoordinator.ID?
    private var transitioning = false
    private var deferred: [() -> Void] = []

    init(batches: PairingBatchCoordinator, root: UIViewController, isReady: @escaping () -> Bool) {
        self.batches = batches
        self.root = root
        self.isReady = isReady
    }

    func start() {
        guard !running else { return }
        running = true
        observe()
        refresh()
    }

    func stop() {
        running = false
        retry?.cancel()
        retry = nil
        deferred = []
    }

    func afterDismissal(_ operation: @escaping () -> Void) -> Bool {
        guard sheet != nil else { return false }
        deferred.append(operation)
        return true
    }

    private func observe() {
        guard running else { return }
        withObservationTracking { _ = batches.current } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard running, !transitioning else { return }
        batches.expirePending()
        let current = batches.current
        if let sheet {
            if let current, current.id == sheetID {
                sheet.update(copy: copy(for: current), checking: current.checking)
                return
            }
            transitioning = true
            sheet.dismiss(animated: true) { [weak self] in
                guard let self else { return }
                self.sheet = nil
                sheetID = nil
                transitioning = false
                let operations = deferred
                deferred.removeAll()
                for operation in operations { operation() }
                refresh()
            }
            return
        }
        guard let current, current.snapshot.phase == .offered || current.snapshot.phase == .noEligible else { return }
        guard isReady(), let root, let presenter = Self.topPresenter(from: root) else {
            retryWhenUncovered()
            return
        }
        retry?.cancel()
        retry = nil
        let id = current.id
        let sheet = PairingBatchSheet(copy: copy(for: current), checking: current.checking) { [weak batches] action in
            guard let batches else { return }
            switch action {
            case let .accept(keys): batches.accept(id, displayedKeys: keys)
            case .decline: batches.decline(id)
            case .done: batches.done(id)
            case let .check(receipt): Task { await batches.check(receipt) }
            }
        }
        self.sheet = sheet
        sheetID = id
        transitioning = true
        batches.markPresented(id)
        sheet.present(from: presenter, animated: true) { [weak self] in
            self?.transitioning = false
            self?.refresh()
        }
    }

    private func copy(for presentation: PairingBatchCoordinator.Presentation) -> PairingBatchCopy {
        PairingBatchCopy(snapshot: presentation.snapshot, confirmer: presentation.confirmer,
                         attemptedCount: presentation.attemptedCount, pinnedKeys: presentation.pinnedKeys)
    }

    private func retryWhenUncovered() {
        guard retry == nil else { return }
        // UIKit does not report other controllers' dismissals to the root.
        // Check again only while there is an offer waiting to be presented.
        retry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            retry = nil
            refresh()
        }
    }

    static func topPresenter(from controller: UIViewController) -> UIViewController? {
        if controller.isBeingDismissed || controller.isBeingPresented { return nil }
        if controller is UIAlertController || controller is UIActivityViewController
            || controller is PHPickerViewController || controller is UIDocumentPickerViewController
            || controller is UIImagePickerController || controller is QRPairingController {
            return nil
        }
        if let presented = controller.presentedViewController { return topPresenter(from: presented) }
        if let navigation = controller as? UINavigationController,
           let visible = navigation.topViewController,
           let presented = visible.presentedViewController { return topPresenter(from: presented) }
        if let tabs = controller as? UITabBarController,
           let presented = tabs.selectedViewController?.presentedViewController { return topPresenter(from: presented) }
        for child in controller.children where child.viewIfLoaded?.window != nil {
            if let presented = child.presentedViewController { return topPresenter(from: presented) }
        }
        guard controller.viewIfLoaded?.window != nil, controller.transitionCoordinator == nil else { return nil }
        return controller
    }
}
