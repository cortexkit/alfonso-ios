import CryptoKit
import Foundation

/// Approvals of secret use, by an agent or by a flow being installed, that
/// aren't finished: the vault's answer was lost, or the vault granted access
/// and the card isn't answered yet. Kept on disk until neither is so.
///
/// Consent records never go to disk on this phone. This journal is a
/// deliberate, minimal exception. When a signed `secret.approve` loses its
/// answer, the vault may hold the grant, and only the transport's record of
/// that call can say. The card must then be answered with the very envelope
/// the vault was sent, so the envelope has to outlive the app. The same holds
/// once the vault has granted access: a card opened after a relaunch would
/// offer Decline again, which doesn't take that access back. Each entry
/// therefore holds only what that needs: the transport's effect id for the
/// call, the key of the computer it went to, the card's id, the exact
/// envelope bytes, with their signature when it also covers the card's records,
/// and the ids of the requests the vault granted, once it has said so.
/// The envelope names requests by id and statement hash, and
/// carries no statement text and no secret's name. An entry is deleted as
/// soon as nothing more needs it (`SecretVaultSession.forget(_:)`), and
/// entries older than the transport keeps outcomes for are dropped unread.
///
/// The computer an approval went to is the one whose vault serves the grant
/// (the statement's `member_id`), and its transport is where the call's
/// outcome is read back. For a request another computer forwarded to that
/// vault, the card was filed by the other computer, so the entry also keeps
/// that computer's key.
final class SecretApprovalJournal: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// The call's effect id as SubcFed saves it (`FedEffectID.persistentString`),
        /// or a name of the entry's own when `granted` is known, since the
        /// transport is then never asked.
        let effect: String
        /// The paired computer the approval went to (`PairedComputer.id`),
        /// whose transport recorded the call.
        let computerKey: String
        /// The card's id as its computer serves it (`elicitationID`).
        let cardID: String
        /// The exact envelope bytes the vault was sent.
        let envelope: Data
        /// The paired computer that filed the card, when it isn't
        /// `computerKey`; absent for a card filed by the computer the
        /// approval went to, as every entry an older build saved is.
        var cardComputerKey: String? = nil
        /// Absent in journals saved before cards could reopen.
        var round: UInt64? = nil
        /// The signature over the list of the card's records and this
        /// envelope. The list isn't kept: it is made again from the card, so an
        /// entry whose card changed no longer verifies and is never used.
        var listSignature: Data? = nil
        /// The requests the vault granted, by their ids; absent while its
        /// answer isn't known. A request of the envelope that is missing here
        /// was refused.
        var granted: [String]? = nil

        /// The paired computer that filed the card.
        var cardComputer: String { cardComputerKey ?? computerKey }
    }

    /// How long an entry is worth keeping: SubcFed keeps a tracked call's
    /// outcome for at most seven days after it settles, so an older entry can
    /// never be resolved. A card doesn't wait for an answer longer than that
    /// either.
    static let retention: TimeInterval = 7 * 86_400

    /// The app's journal, in its own Application Support folder.
    static var device: SecretApprovalJournal { AppStores.current.secretApprovals }

    let folder: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    /// A journal kept in `folder`. A new journal over the same folder, as
    /// after a relaunch, reads the entries an earlier one saved.
    init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.now = now
    }

    /// Saves `entry`, replacing one with the same effect id. Written before
    /// the card says the approval couldn't be confirmed, so a relaunch can
    /// still resolve it.
    func save(_ entry: Entry) throws {
        let data = try JSONEncoder().encode(entry)
        try lock.withLock {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = file(for: entry.effect)
            // Readable after the first unlock, so a relaunch in the
            // background can resolve it; and never put in a backup.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// Every entry still worth resolving. Unreadable files and entries past
    /// `retention` are deleted on the way.
    func entries() -> [Entry] {
        lock.withLock {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            var found: [Entry] = []
            for url in files where url.pathExtension == "json" {
                let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard let saved, now().timeIntervalSince(saved) <= Self.retention,
                      let data = try? Data(contentsOf: url),
                      let entry = try? JSONDecoder().decode(Entry.self, from: data)
                else {
                    try? FileManager.default.removeItem(at: url)
                    continue
                }
                found.append(entry)
            }
            return found.sorted { $0.effect < $1.effect }
        }
    }

    /// The entry for one card whose approval went to the computer
    /// `computerKey`, if any. `cardComputerKey` is the computer that filed
    /// the card, or nil when that is `computerKey` itself.
    func entry(computerKey: String, cardID: String, cardComputerKey: String? = nil) -> Entry? {
        entries().first {
            $0.computerKey == computerKey && $0.cardID == cardID
                && $0.cardComputer == (cardComputerKey ?? computerKey)
        }
    }

    /// Deletes the entry with `effect`, if there is one.
    func remove(effect: String) {
        lock.withLock {
            try? FileManager.default.removeItem(at: file(for: effect))
        }
    }

    func forgetAll() {
        lock.withLock { _ = try? FileManager.default.removeItem(at: folder) }
    }

    /// One file per entry, named by a hash of its effect id so the name is
    /// fixed-length and safe whatever the id's text.
    private func file(for effect: String) -> URL {
        let name = SHA256.hash(data: Data(effect.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension("json")
    }
}

/// A card with an approval in the journal: its id, and the key of the
/// computer that filed it.
struct SecretJournaledCard: Equatable, Sendable {
    let cardID: String
    let cardComputerKey: String
}
