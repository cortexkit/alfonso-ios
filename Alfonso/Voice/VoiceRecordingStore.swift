import Foundation
import Synchronization

/// Where a voice message's recording waits while its text is checked.
///
/// A recording is kept only until it is no longer needed: once the text made
/// from it is sent (accepted into the outbox), once the reader discards that
/// text, or once it has waited 24 hours unsent. It is never kept for playback.
///
/// The recording's start time is part of its file name, so its age is read
/// from the name rather than from file dates, which a restore from backup or a
/// copy can change.
final class VoiceRecordingStore: @unchecked Sendable {
    static var shared: VoiceRecordingStore { AppStores.current.voiceRecordings }

    /// How long an unsent recording is kept.
    static let unsentLifetime: TimeInterval = 24 * 60 * 60

    let directory: URL
    /// The recordings of this run that have no text yet, by their ids. One left
    /// by an earlier run can't be reached by anybody and isn't among them.
    private let withoutText = Synchronization.Mutex<Set<String>>([])
    private let now: () -> Date
    private let fileManager = FileManager.default

    init(directory: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.directory = directory ?? AppStores.current.places.voiceRecordings
        self.now = now
    }

    /// A fresh place to record into. Nothing is written until the recorder writes.
    func newRecording(fileExtension: String) -> VoiceRecording {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        // A recording is short-lived and personal; it has no place in a backup.
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let started = now()
        let millis = Int64((started.timeIntervalSince1970 * 1000).rounded())
        let id = "\(millis)-\(UUID().uuidString)"
        withoutText.withLock { _ = $0.insert(id) }
        return VoiceRecording(
            id: id, url: directory.appendingPathComponent("\(id).\(fileExtension)"), startedAt: started)
    }

    /// Deletes one recording. Safe to call for one already gone.
    func delete(_ recording: VoiceRecording) {
        withoutText.withLock { _ = $0.remove(recording.id) }
        try? fileManager.removeItem(at: recording.url)
    }

    /// The recording's text is in the message field now, so its words are kept
    /// there.
    func gotText(_ recording: VoiceRecording) {
        withoutText.withLock { _ = $0.remove(recording.id) }
    }

    /// How many recordings would be lost as the only copy of what was said.
    var countWithoutText: Int { withoutText.withLock { $0.count } }

    func forgetAll() {
        withoutText.withLock { $0 = [] }
        try? fileManager.removeItem(at: directory)
    }

    /// Deletes every recording older than `unsentLifetime`, and anything in
    /// the folder whose name doesn't carry a start time. One that still waits
    /// for its text in this run stays: its age goes by the phone's clock, and
    /// setting that forward must not delete the only copy of what was said.
    @discardableResult
    func deleteExpired() -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let cutoff = now().addingTimeInterval(-Self.unsentLifetime)
        let waiting = withoutText.withLock { $0 }
        var deleted = 0
        for name in names {
            let started = Self.startTime(ofFileNamed: name)
            if waiting.contains((name as NSString).deletingPathExtension) { continue }
            if started == nil || started! < cutoff {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
                deleted += 1
            }
        }
        return deleted
    }

    /// The recordings still held, for tests and diagnostics.
    func heldFileNames() -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    static func startTime(ofFileNamed name: String) -> Date? {
        guard let prefix = name.split(separator: "-").first, let millis = Int64(prefix) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    }
}

/// One recording on disk.
struct VoiceRecording: Equatable, Sendable {
    let id: String
    let url: URL
    let startedAt: Date

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
}
