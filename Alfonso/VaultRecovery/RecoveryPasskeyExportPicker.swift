import UIKit

@MainActor
final class RecoveryPasskeyExportPicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private let temp: TempFile
    private let done: (Bool) -> Void
    private var finished = false

    init(_ file: RecoveryPasskeyExport, onFinish: @escaping (Bool) -> Void) throws {
        temp = try TempFile(file)
        done = onFinish
    }

    func present(from page: UIViewController) {
        let picker = UIDocumentPickerViewController(forExporting: [temp.url], asCopy: true)
        picker.delegate = self
        picker.presentationController?.delegate = self
        page.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(saved: !urls.isEmpty)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(saved: false) }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(saved: false) }

    private func finish(saved: Bool) {
        guard !finished else { return }
        finished = true
        temp.remove()
        done(saved)
    }

    final class TempFile {
        private static let folder = "vault-recovery-exports"
        let directory: URL
        let url: URL

        init(_ file: RecoveryPasskeyExport, root: URL = FileManager.default.temporaryDirectory) throws {
            directory = Self.exportDirectory(in: root).appendingPathComponent(UUID().uuidString, isDirectory: true)
            url = directory.appendingPathComponent(file.name, isDirectory: false)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                try file.bytes.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }

        deinit { remove() }

        func remove() { try? FileManager.default.removeItem(at: directory) }

        static func removeAbandonedExports(root: URL = FileManager.default.temporaryDirectory) {
            try? FileManager.default.removeItem(at: exportDirectory(in: root))
        }

        private static func exportDirectory(in root: URL) -> URL { root.appendingPathComponent(folder, isDirectory: true) }
    }
}
