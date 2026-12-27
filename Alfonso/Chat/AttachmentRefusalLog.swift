import Foundation

/// Counts attachments this device refused to send, and why.
///
/// A refusal is shown to the reader as a sentence and then forgotten, so nothing
/// downstream can learn that it happened: a file the daemon would have accepted, or
/// a limit that is wrong for a model, leaves no trace anywhere. This is the record
/// that makes such a case answerable in one screen rather than reconstructed.
///
/// Deliberately LOCAL and manual. The population is one device, so this answers "did
/// this ever happen, and to which model" when someone looks, rather than monitoring
/// continuously — and a wire operation whose only purpose is to report a non-event
/// would be a worse trade for the same answer.
///
/// Written to disk, because the question it answers is asked LATER. A refusal
/// happens, the reader carries on, and someone looks days afterwards — while iOS
/// terminates a backgrounded app freely, so an in-memory record would almost always
/// be empty by the time anyone read it, and an empty record reads as "this never
/// happened".
actor AttachmentRefusalLog {
    static var shared: AttachmentRefusalLog { AppStores.current.attachmentRefusals }

    private let fileURL: URL
    /// Loaded once on first use rather than on every read: the file is small and the
    /// screen that shows it can be opened repeatedly.
    private var loaded = false

    init(directory: URL? = nil) {
        let base = directory ?? AppStores.current.places.own
        self.fileURL = base.appendingPathComponent("attachment-refusals.json")
    }

    /// One refused attempt, described rather than stored.
    ///
    /// No filename and no bytes: the reason, the type and the model are what make a
    /// pattern legible, and a refused file's contents are the reader's business.
    struct Entry: Codable, Equatable, Sendable {
        let at: Date
        /// The refusal's own vocabulary, not its rendered sentence — a sentence can
        /// be reworded and would silently split one cause into two counts.
        let reason: String
        let mime: String
        /// What the session reported accepting, so a refusal can be read against the
        /// claim it contradicts.
        let acceptedTypes: [String]
    }

    private var entries: [Entry] = []

    /// Keeps the newest refusals only.
    ///
    /// A refusal is a rare event on one device, so this bound exists to stop an
    /// unnoticed loop growing without limit rather than to manage volume.
    static let limit = 50

    /// The bound, readable by anything reasoning about what a recorded refusal does
    /// to the log's size. Exposed because a caller that assumes the log only ever
    /// grows is wrong once it is full, and that assumption is invisible until the
    /// day it fires.
    static var entryLimit: Int { limit }

    func record(_ refusal: AttachmentRefusal, mime: String, acceptedTypes: [String]) {
        load()
        entries.append(Entry(at: Date(), reason: refusal.vocabulary, mime: mime,
                             acceptedTypes: acceptedTypes))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        save()
    }

    func forgetAll() {
        loaded = true
        entries = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    func all() -> [Entry] {
        load()
        return entries
    }

    /// Reads the record once per process.
    ///
    /// A read failure leaves the record empty rather than throwing: this is a
    /// diagnostic, and refusing to show a screen because its history is unreadable
    /// would be a worse outcome than showing an incomplete history.
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    /// A write failure is swallowed for the same reason the send path swallows one:
    /// the refusal itself has already been reported to the reader, and failing here
    /// would turn a lost diagnostic into a visible error about something else.
    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// A reading for the connection screen: what was refused, and how often.
    ///
    /// Empty means no attachment has ever been refused on this device, which is the
    /// answer worth being able to state plainly — the alternative is inferring it
    /// from an absence of complaints.
    func summary() -> String {
        load()
        guard !entries.isEmpty else { return String(localized: .Chat.attachmentsNoneRefused) }
        var counts: [String: Int] = [:]
        for entry in entries { counts["\(entry.reason) · \(entry.mime)", default: 0] += 1 }
        return counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { "\($0.value)× \($0.key)" }
            .joined(separator: "\n")
    }
}

extension AttachmentRefusal {
    /// A stable identifier for the CAUSE, independent of its wording.
    var vocabulary: String {
        switch self {
        case .notSupported: return "not-supported"
        case .wrongType: return "wrong-type"
        case .tooLarge: return "too-large"
        case .tooMany, .allowanceFull: return "too-many"
        }
    }
}
