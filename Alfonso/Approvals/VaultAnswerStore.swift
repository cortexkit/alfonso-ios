import CryptoKit
import Foundation
import SignedKit

/// What the person has signed and what is still on its way (`VaultAnswers`), on this phone's disk: answers to a vault, and from there to their
/// request, and records of lasting permissions.
///
/// Requests never go to disk on this phone, with this one exception. When a vault's answer is lost, the permission may be there already, and
/// only the same bytes once more can say so. So what was signed has to outlive the app, or the page would offer a no that takes nothing back.
/// Each file goes as soon as its answer has an end. iOS keeps the files encrypted until the first unlock after a start, and no backup has them.
struct VaultAnswerStore: Sendable {
    typealias Rules = SignedAnswers

    let folder: URL

    struct Found {
        /// Oldest first.
        var vaults: [Rules.VaultLine] = []
        var cards: [Rules.CardLine] = []
        /// Oldest first.
        var records: [Rules.RecordsLine] = []

        var computers: Set<String> { Set(vaults.flatMap { [$0.card.computer, $0.vault] } + cards.map(\.card.computer) + records.map(\.computer)) }
    }

    private enum Kind: String { case vault, card, records }

    /// Throws while the phone hasn't been unlocked since its start. "Nothing is there" would be wrong then.
    func found() throws -> Found {
        var found = Found()
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return found }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }) where file.pathExtension == "json" {
            let data = try Data(contentsOf: file)
            switch Kind(rawValue: file.deletingPathExtension().pathExtension) {
            case .vault: if let line = try? JSONDecoder().decode(Rules.VaultLine.self, from: data) { found.vaults.append(line) }
            case .card: if let line = try? JSONDecoder().decode(Rules.CardLine.self, from: data) { found.cards.append(line) }
            case .records: if let line = try? JSONDecoder().decode(Rules.RecordsLine.self, from: data) { found.records.append(line) }
            case nil: break
            }
        }
        return found
    }

    func write(_ line: Rules.Line) throws {
        let (data, file) = switch line {
        case let .yes(line): (try JSONEncoder().encode(line), self.file(.vault, line.card))
        case let .card(line): (try JSONEncoder().encode(line), self.file(.card, line.card))
        case let .records(line): (try JSONEncoder().encode(line), recordsFile(line.computer, line.key))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var url = file
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func deleteVaultLine(of card: Rules.Card) throws { try delete(file(.vault, card)) }
    func deleteCardLine(of card: Rules.Card) throws { try delete(file(.card, card)) }
    func deleteRecords(on computer: String, _ key: String) throws { try delete(recordsFile(computer, key)) }

    /// What is waiting when this phone leaves its account.
    func forgetAll() { try? FileManager.default.removeItem(at: folder) }

    private func delete(_ file: URL) throws {
        do { try FileManager.default.removeItem(at: file) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    /// Named by a hash, because an id can be any text and of any length.
    private func file(_ kind: Kind, _ card: Rules.Card) -> URL { file(kind, "\(card.computer)\n\(card.round)\n\(card.id)") }
    private func recordsFile(_ computer: String, _ key: String) -> URL { file(.records, "\(computer)\n\(key)") }

    private func file(_ kind: Kind, _ about: String) -> URL {
        let name = SHA256.hash(data: Data(about.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name).appendingPathExtension(kind.rawValue).appendingPathExtension("json")
    }
}
