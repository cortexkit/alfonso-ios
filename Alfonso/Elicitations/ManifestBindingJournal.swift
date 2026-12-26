import CryptoKit
import Foundation

/// Keeps only the envelope and routing facts needed to finish a repository
/// approval after relaunch. No repository, permissions, or statement is stored.
@MainActor final class ManifestBindingJournal {
    struct Entry: Codable, Equatable {
        let cardComputerKey: String
        let cardID: String
        let vaultComputerKey: String
        let envelope: Data
        var round: UInt64? = nil
        var effect: String?
        var approved: Bool
        var answerStarted: Bool = false
        var answerEffect: String? = nil
        var proposalID: String? {
            (try? JSONSerialization.jsonObject(with: envelope) as? [String: Any])?["proposal_id"] as? String
        }
    }

    static var device: ManifestBindingJournal { AppStores.current.manifestBindings }

    let folder: URL
    init(folder: URL) { self.folder = folder }

    func entry(cardComputerKey: String, cardID: String) -> Entry? {
        entries().first { $0.cardComputerKey == cardComputerKey && $0.cardID == cardID }
    }

    private(set) var unreadable = false
    func entries() -> [Entry] {
        do {
            let files: [URL]
            do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
            return try files.filter { $0.pathExtension == "json" }.map { url in
                let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: url))
                guard url.lastPathComponent == file(entry.cardComputerKey, entry.cardID).lastPathComponent,
                      entry.proposalID != nil else { throw CocoaError(.fileReadCorruptFile) }
                return entry
            }
        } catch {
            // A missing or damaged approval must never become permission to
            // approve again. Retain the fault for this journal's lifetime.
            unreadable = true
            return []
        }
    }

    func blocks(proposalID: String, exceptComputer: String, cardID: String) -> Bool {
        let entries = entries()
        return unreadable || entries.contains {
            $0.proposalID == proposalID && ($0.cardComputerKey != exceptComputer || $0.cardID != cardID)
        }
    }

    func save(_ entry: Entry) throws {
        if let held = self.entry(cardComputerKey: entry.cardComputerKey, cardID: entry.cardID),
           (held.round ?? 0) > (entry.round ?? 0) { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = file(entry.cardComputerKey, entry.cardID)
        try JSONEncoder().encode(entry).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    func remove(_ entry: Entry) {
        guard self.entry(cardComputerKey: entry.cardComputerKey, cardID: entry.cardID)?.round == entry.round else { return }
        try? FileManager.default.removeItem(at: file(entry.cardComputerKey, entry.cardID))
    }

    /// The fault that `unreadable` keeps goes too: with the entries gone there is
    /// no approval left that could be given twice.
    func forgetAll() {
        unreadable = false
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ computer: String, _ card: String) -> URL {
        let name = Hex.lowercase(Data(SHA256.hash(data: Data((computer + "\n" + card).utf8))))
        return folder.appendingPathComponent(name + ".json")
    }
}
