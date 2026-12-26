import UIKit
import UniformTypeIdentifiers

@MainActor
final class VaultRecoveryPage: SettingsMenuSurfacePage, UIDocumentPickerDelegate {
    private let passkey: any RecoveryPasskeyAuthorizing
    private var opening: Task<Void, Never>?
    private var failure: RecoveryFileFailure?

    init(passkey: any RecoveryPasskeyAuthorizing = SystemRecoveryPasskeyAuthorizer(), close: @escaping () -> Void) {
        self.passkey = passkey
        super.init(title: "Vault recovery", onBack: close)
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 28 }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            opening?.cancel()
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let body = PaperText.font(.body, category: category)
        let introduction = "Your recovery file holds your recovery key, not your vault. Open it here to see your 24 recovery words. If you lose every computer, you'll also need a vault backup."
        let copy = SettingsRows.text(introduction, font: body, color: PaperPalette.ink, width: width - 32)
            .inset(x: 16, top: 16, bottom: 16, width: width).card(SettingsRows.cardStyle)
        let button = RecoveryPageLayout.button("Open a recovery file", symbol: "folder", width: width, category: category) {
            [weak self] in self?.pickFile()
        }
        var rows = [copy, button.inset(top: 20)]
        if let failure {
            let message = switch failure {
            case .invalidFile: "This isn't a recovery file."
            case .invalidInput: "This file doesn't open with your passkeys."
            }
            rows.append(RecoveryPageLayout.note(message, symbol: "exclamationmark.triangle", width: width,
                                                category: category, style: SettingsRows.cardStyle).inset(top: 16))
        }
        return rows
    }

    private func pickFile() {
        guard opening == nil, presentedViewController == nil else { return }
        failure = nil
        refresh()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let file = Result { () throws(RecoveryFileFailure) in try RecoveryPasskeyFile.readImportedCopy(at: url) }
        controller.dismiss(animated: true) { [weak self] in
            self?.open(file)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        controller.dismiss(animated: true)
    }

    @discardableResult
    func open(_ result: Result<RecoveryPasskeyFile, RecoveryFileFailure>) -> Task<Void, Never>? {
        guard opening == nil, let anchor = viewIfLoaded?.window else { return nil }
        failure = nil
        refresh()
        switch result {
        case .failure(let failure):
            showFailure(failure)
            return nil
        case .success(let file):
            let task = Task { [weak self, passkey] in
                defer { self?.opening = nil }
                do {
                    guard let output = try await passkey.output(credentialID: file.credentialID, input: file.prfInput,
                                                                anchor: anchor) else {
                        throw RecoveryFileFailure.invalidInput
                    }
                    try Task.checkCancellation()
                    var key = try file.open(prfOutput: output)
                    defer { key.resetBytes(in: key.startIndex..<key.endIndex) }
                    let words = try RecoveryWordEncoding.words(for: key)
                    self?.showWords(words, keyID: file.recoveryKeyID)
                } catch is CancellationError {
                    // Closing the system sheet is not a failed attempt.
                } catch {
                    if !Task.isCancelled { self?.showFailure(.invalidInput) }
                }
            }
            opening = task
            return task
        }
    }

    private func showFailure(_ failure: RecoveryFileFailure) {
        self.failure = failure
        refresh()
    }

    private func showWords(_ words: [String], keyID: Data) {
        guard let navigationController, navigationController.topViewController === self else { return }
        navigationController.pushViewController(RecoveryWordsPage(words: words, keyID: keyID), animated: true)
    }
}
