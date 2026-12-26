import Foundation

/// The room posts the share sheet sent through its own share session without
/// an answer that settles them: each may already be in its room. None is ever
/// posted again. The person edits one into a new post, which gets a new
/// `sendId`, or deletes it.
///
/// A message to an agent in the same position is held by the outbox instead,
/// in its conversation (`MessageOutbox.adoptUnknownShare`); rooms have no
/// outbox, so their shares wait here, on disk, for the room screen to list.
@MainActor
final class UnknownRoomShares {
    static var shared: UnknownRoomShares { AppStores.current.unknownRoomShares }

    struct Share: Codable, Equatable, Sendable, Identifiable {
        /// The share's id in the share session.
        var shareId: String
        var roomId: String
        /// The paired computer whose prefrontal keeps the room (`PairedComputer.id`).
        var computer: String
        var text: String
        /// The post's `sendId`, which is the share's id.
        var sendId: String
        var sharedAt: Date
        /// Why it is listed, worded like any message that may have arrived.
        var problem: SendProblem
        var id: String { shareId }
    }

    private let file: URL
    private var shares: [Share]

    init(file: URL) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        shares = (try? Data(contentsOf: file))
            .flatMap { try? decoder.decode([Share].self, from: $0) } ?? []
    }

    /// Adds a share once; adding the same share id again changes nothing.
    /// Throws when the list can't be saved, so the caller keeps its own copy.
    func add(_ share: Share) throws {
        guard !shares.contains(where: { $0.shareId == share.shareId }) else { return }
        try save(shares + [share])
    }

    /// The room's listed shares, oldest first.
    func shares(inRoom roomId: String, computer: String) -> [Share] {
        shares.filter { $0.roomId == roomId && $0.computer == computer }
            .sorted { $0.sharedAt < $1.sharedAt }
    }

    /// Every listed share, oldest first.
    var all: [Share] { shares.sorted { $0.sharedAt < $1.sharedAt } }

    /// Removes a share and returns its words, for the room's composer to send
    /// as a new post. Nil when it isn't listed.
    func takeForEditing(shareId: String) -> String? {
        guard let share = shares.first(where: { $0.shareId == shareId }) else { return nil }
        delete(shareId: shareId)
        return share.text
    }

    func delete(shareId: String) {
        try? save(shares.filter { $0.shareId != shareId })
    }

    func forgetAll() {
        shares = []
        try? FileManager.default.removeItem(at: file)
    }

    private func save(_ next: [Share]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(next).write(to: file, options: .atomic)
        shares = next
    }
}
