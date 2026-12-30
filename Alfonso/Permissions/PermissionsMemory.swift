import CryptoKit
import Foundation

/// The last list of each computer, in the form that the shared rules for permissions have made. They leave out every row that can hold a mail
/// address.
final class PermissionsMemory: Sendable {
    private let folder: URL
    /// Writes one after the other, so an older list never comes to stand over a newer one.
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.permissions-memory", qos: .utility)

    init(folder: URL) { self.folder = folder }

    /// What there is for these computers. The lists of all others go, and with them whatever an older build has left here.
    func found(_ computers: [String]) async -> [(computer: String, bytes: Data)] {
        await withCheckedContinuation { waiting in
            queue.async { [self] in
                // Without any computer the list of them couldn't be read, and that says nothing about one.
                let names = Dictionary(computers.map { (file(for: $0).lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                let files = names.isEmpty ? [] : (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for file in files where names[file.lastPathComponent] == nil { try? FileManager.default.removeItem(at: file) }
                waiting.resume(returning: computers.compactMap { computer in (try? Data(contentsOf: file(for: computer))).map { (computer, $0) } })
            }
        }
    }

    func keep(_ bytes: Data, for computer: String) {
        queue.async { [self] in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? bytes.write(to: file(for: computer), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// For leaving the account.
    func clear() { queue.sync { try? FileManager.default.removeItem(at: folder) } }

    private func file(for computer: String) -> URL {
        let name = SHA256.hash(data: Data(computer.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).list", directoryHint: .notDirectory)
    }
}
