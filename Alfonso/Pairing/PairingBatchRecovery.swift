import UIKit

/// A lost batch answer is checked on its target, never through a new offer.
@MainActor final class PairingBatchRecovery {
    private let receipt: PairingBatchReceipt
    private let batches: PairingBatchCoordinator
    private weak var sheet: PairingBatchSheet?
    private var checking = false

    init(receipt: PairingBatchReceipt, batches: PairingBatchCoordinator) {
        self.receipt = receipt
        self.batches = batches
    }

    func present(from presenter: UIViewController) {
        let sheet = PairingBatchSheet(copy: copy(.resultUnknown), checking: [receipt.key]) { action in
            switch action {
            case .done: self.sheet?.dismiss(animated: true)
            case .check: self.check()
            case .accept, .decline: break
            }
        }
        self.sheet = sheet
        sheet.present(from: presenter, animated: true) { [weak self] in self?.check() }
    }

    private func check() {
        guard !checking else { return }
        checking = true
        sheet?.update(copy: copy(.resultUnknown), checking: [receipt.key])
        Task {
            let result = await batches.check(receipt)
            checking = false
            sheet?.update(copy: copy(result), checking: [])
        }
    }

    private func copy(_ state: PairingBatchSnapshot.Target.State) -> PairingBatchCopy {
        let target = PairingBatchSnapshot.Target(key: receipt.key, fingerprint: receipt.fingerprint,
                                                 name: receipt.name, offeredName: nil, state: state)
        return PairingBatchCopy(snapshot: .init(id: "receipt", phase: .finished, targets: [target], offerEndsBy: .distantPast),
                                confirmer: receipt.confirmer)
    }
}
