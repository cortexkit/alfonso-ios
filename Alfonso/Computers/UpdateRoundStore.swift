import CryptoKit
import Foundation

/// Keeps what the shared rules remember of a round of updates, until the round is over.
///
/// The computers can't say all of it again. So it doesn't lie in the caches, which iOS may empty while the app is closed: the phone would have
/// forgotten that a computer was told to start, and the next one could begin beside it.
final class UpdateRoundStore: Sendable {
    enum Kept: Equatable {
        case nothing, round(String)
        /// There's something, and it couldn't be read. That's not the same as no round.
        case unreadable
    }

    private let folder: URL
    /// Everything happens in the order of the calls.
    private let queue = DispatchQueue(label: "io.cortexkit.alfonso.update-rounds", qos: .userInitiated)

    init(folder: URL) { self.folder = folder }

    func kept(account: String) async -> Kept {
        await withCheckedContinuation { waiter in
            queue.async { [self] in
                do {
                    waiter.resume(returning: .round(String(decoding: try Data(contentsOf: file(account)), as: UTF8.self)))
                } catch CocoaError.fileReadNoSuchFile {
                    waiter.resume(returning: .nothing)
                } catch {
                    waiter.resume(returning: .unreadable)
                }
            }
        }
    }

    /// `stored` gets false if it couldn't be stored. Nil takes away what is there.
    func keep(_ round: String?, account: String, whileCurrent: @escaping @Sendable () -> Bool, stored: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard whileCurrent() else { return stored(false) }
            let place = file(account)
            guard let round else {
                try? FileManager.default.removeItem(at: place)
                return stored(!FileManager.default.fileExists(atPath: place.path))
            }
            stored((try? store(Data(round.utf8), at: place)) != nil)
        }
    }

    /// For leaving the account.
    func clear() { queue.sync { try? FileManager.default.removeItem(at: folder) } }

    private func store(_ bytes: Data, at place: URL) throws {
        var location = folder
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        try bytes.write(to: place, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func file(_ account: String) -> URL {
        let name = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).round", directoryHint: .notDirectory)
    }
}

extension AppStores {
    var updateRounds: UpdateRoundStore { store { UpdateRoundStore(folder: places.updateRounds) } }
}
