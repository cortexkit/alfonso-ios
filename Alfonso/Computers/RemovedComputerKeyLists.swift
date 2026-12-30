import Foundation
import Observation
import SignedKit

/// Keeps only the rules' names and ticks. Each tick is written before the page shows it.
@MainActor @Observable
final class RemovedComputerKeyLists {
    struct Card: Equatable {
        let id: String
        let words: RemovalRules.KeysLeft
    }

    private struct Entry {
        let id: String
        let list: String
    }

    private let file: URL
    private var entries: [Entry]?

    init(file: URL) {
        self.file = file
        _ = try? load()
    }

    func kept(_ id: String) throws -> String? {
        try load().first { $0.id == id }?.list
    }

    func save(_ list: String, for id: String) throws {
        var next = try load()
        if let index = next.firstIndex(where: { $0.id == id }) {
            next[index] = Entry(id: id, list: list)
        } else {
            next.append(Entry(id: id, list: list))
        }
        try write(next)
    }

    func list(_ id: String, languages: [String], row: Int? = nil) throws -> RemovalRules.Kept? {
        guard let json = try kept(id) else { return nil }
        let turn = try RemovalRules.keyList(json, row: row, languages: languages)
        if row != nil { try save(turn.list, for: id) }
        return turn
    }

    func cards(languages: [String]) -> [Card] {
        // A read at the start can fail while the phone is still locked.
        ((try? load()) ?? []).compactMap { entry in
            guard let kept = try? RemovalRules.keyList(entry.list, languages: languages), let left = kept.left else { return nil }
            return Card(id: entry.id, words: left)
        }
    }

    func delete(_ id: String) throws {
        let current = try load()
        let next = current.filter { $0.id != id }
        if next.count != current.count { try write(next) }
    }

    func deleteIfDone(_ id: String) throws {
        if try list(id, languages: [])?.isDone == true { try delete(id) }
    }

    func forgetInMemory() { entries = [] }

    private func load() throws -> [Entry] {
        if let entries { return entries }
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            entries = []
            return []
        }
        do {
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var ids = Set<String>()
            let decoded = try rows.map { row in
                guard let id = row["id"] as? String, ids.insert(id).inserted, let list = row["list"],
                      JSONSerialization.isValidJSONObject(list) else { throw CocoaError(.fileReadCorruptFile) }
                let json = String(decoding: try JSONSerialization.data(withJSONObject: list), as: UTF8.self)
                _ = try RemovalRules.keyList(json, languages: [])
                return Entry(id: id, list: json)
            }
            entries = decoded
            return decoded
        } catch {
            // Preserve the original bytes instead of quietly replacing a list this build cannot read.
            let aside = file.appendingPathExtension("unreadable-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: file, to: aside)
            BackupExclusion.exclude(aside)
            entries = []
            return []
        }
    }

    private func write(_ next: [Entry]) throws {
        let manager = FileManager.default
        if next.isEmpty {
            if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
        } else {
            let rows = try next.map { entry in
                ["id": entry.id, "list": try JSONSerialization.jsonObject(with: Data(entry.list.utf8))]
            }
            let data = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
            let parent = file.deletingLastPathComponent()
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            BackupExclusion.exclude(parent)
            try data.write(to: file, options: .atomic)
            BackupExclusion.exclude(file)
        }
        entries = next
    }
}

extension AppStores {
    @MainActor var removedComputerKeyLists: RemovedComputerKeyLists? {
        guard reachesOutside else { return nil }
        return mainStore { RemovedComputerKeyLists(file: places.removedComputerKeyLists) }
    }
}
