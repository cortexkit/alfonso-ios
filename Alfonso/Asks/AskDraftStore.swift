import CryptoKit
import Foundation
import Observation
import os

/// Only the reader's unsent words and the question that identifies them, never the ask record.
struct PreservedDraft: Codable, Equatable {
    let question: String
    var clarification: String?
    var answer: String?
    /// The time `clarification` was sent with, while its reply hadn't come. A
    /// question in the ask's thread with this time and text is the draft's.
    var clarificationSentAtMs: Int64?

    var text: String { [clarification, answer].compactMap { $0 }.joined(separator: "\n\n") }
}

@MainActor @Observable
final class AskDraftStore {
    struct Key: Hashable, Codable {
        let computerID: String
        let requestID: String

        fileprivate var filename: String {
            let identity = "\(computerID.utf8.count):\(computerID)\(requestID)"
            return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        }
    }

    private struct Entry: Codable {
        let key: Key
        let draft: PreservedDraft
    }

    static var standard: AskDraftStore { AppStores.current.askDrafts }

    private static let log = Logger(subsystem: "com.cortexkit.alfonso", category: "AskDraftStore")
    private let directory: URL?
    private var drafts: [Key: PreservedDraft] = [:]

    init(directory: URL? = nil) {
        self.directory = directory
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return }
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.key.filename == file.lastPathComponent else { continue }
            drafts[entry.key] = entry.draft
        }
    }

    func draft(for key: Key) -> PreservedDraft? { drafts[key] }

    func save(_ draft: PreservedDraft, for key: Key) {
        guard drafts[key] != draft else { return }
        drafts[key] = draft
        // A draft without a computer identity never writes to disk.
        guard var directory, !key.computerID.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try? directory.setResourceValues(resources)
            let data = try JSONEncoder().encode(Entry(key: key, draft: draft))
            try data.write(to: directory.appendingPathComponent(key.filename),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Self.log.error("Could not save an ask draft to disk")
        }
    }

    /// Takes the words kept for a question along to the computer that lists it
    /// now: a question keeps its id when its Fonso moves to another computer.
    /// Words already kept there stay as they are.
    func follow(_ requestID: String, to computerID: String) {
        guard !drafts.isEmpty, !computerID.isEmpty else { return }
        let new = Key(computerID: computerID, requestID: requestID)
        guard drafts[new] == nil, let old = drafts.first(where: { $0.key.requestID == requestID }) else { return }
        save(old.value, for: new)
        discard(old.key)
    }

    /// Every half-written answer or question, by the question it belongs to.
    var all: [Key: PreservedDraft] { drafts }

    func forgetAll() {
        drafts = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    @discardableResult
    func discard(_ key: Key) -> Bool {
        if let directory, !key.computerID.isEmpty {
            do {
                try FileManager.default.removeItem(at: directory.appendingPathComponent(key.filename))
            } catch CocoaError.fileNoSuchFile {
                // A draft that couldn't be saved to disk can still be discarded.
            } catch {
                Self.log.error("Could not discard an ask draft from disk")
                return false
            }
        }
        drafts[key] = nil
        return true
    }
}
