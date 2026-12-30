import CryptoKit
import Foundation

/// The last lists of a page, in the form that its shared rules have made, so that the page has something to show at the next start. The rules
/// leave out what doesn't belong on the disk, such as a mail address.
final class KeptLists: Sendable {
    private let folder: URL
    /// Writes one after the other, so an older list never comes to stand over a newer one.
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.kept-lists", qos: .utility)

    init(folder: URL) { self.folder = folder }

    /// What there is under these names. All others go, and with them whatever an older build has left here.
    func found(_ wanted: [String]) async -> [(name: String, bytes: Data)] {
        await withCheckedContinuation { waiting in
            queue.async { [self] in
                // Without any name the list of the computers couldn't be read, and that says nothing about one.
                let names = Dictionary(wanted.map { (file(for: $0).lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                let files = names.isEmpty ? [] : (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for file in files where names[file.lastPathComponent] == nil { try? FileManager.default.removeItem(at: file) }
                waiting.resume(returning: wanted.compactMap { name in (try? Data(contentsOf: file(for: name))).map { (name, $0) } })
            }
        }
    }

    /// Without bytes, what is there goes.
    func keep(_ bytes: Data?, for name: String) {
        queue.async { [self] in
            guard let bytes else {
                try? FileManager.default.removeItem(at: file(for: name))
                return
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? bytes.write(to: file(for: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// For leaving the account.
    func clear() { queue.sync { try? FileManager.default.removeItem(at: folder) } }

    private func file(for list: String) -> URL {
        let name = SHA256.hash(data: Data(list.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).list", directoryHint: .notDirectory)
    }
}
