import Foundation

/// The messages around a search hit. They are read on their own and never
/// become part of the live chat or of its kept copy.
@MainActor @Observable
final class ChatSearchAnchorReader {
    /// Something that was said. One message can be several of them, with work
    /// in between.
    struct Row: Equatable, Identifiable {
        let id: String
        let message: AgentTranscriptMessage
    }

    private enum Spot {
        case around(String), before(String), after(String), newest
    }

    private struct Unreadable: Error {}

    private(set) var rows: [Row] = []
    /// The message that was found.
    private(set) var messageID: String?
    private(set) var loading = false
    private(set) var failed = false
    /// Where the read stretch begins and what comes after it. Nil at the
    /// chat's beginning, at its end, and before the first read.
    private var top: String?
    private var bottom: String?
    private var log: String?
    private var retrySpot: Spot?
    let client: any ManagementClient
    let harness: String
    let session: String
    var hasBefore: Bool { top != nil }
    var hasAfter: Bool { bottom != nil }
    /// The row that begins the found message.
    var foundRow: String? { rows.first { $0.message.messageID == messageID }?.id }

    /// How many entries one read asks for, and how many reads may find nothing
    /// but work before the person is asked again.
    private static let entries = 40
    private static let mostReads = 5

    init(client: any ManagementClient, harness: String, session: String, messageID: String?) {
        self.client = client
        self.harness = harness
        self.session = session
        self.messageID = messageID
    }

    func around() async {
        guard let messageID else { failed = true; return }
        await read(.around(messageID))
    }
    func before() async { if let top { await read(.before(top)) } }
    func after() async { if let bottom { await read(.after(bottom)) } }
    func retry() async { if let retrySpot { await read(retrySpot) } else { await around() } }

    private func read(_ first: Spot) async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        var spot = first
        do {
            for _ in 0..<Self.mostReads {
                retrySpot = spot
                guard let next = try await take(spot) else { return }
                spot = next
            }
        } catch {
            if !Task.isCancelled && !error.isCancellation { failed = true }
        }
    }

    /// Reads one stretch. Answers where to read on when that brought nothing to
    /// show and there is more.
    private func take(_ spot: Spot) async throws -> Spot? {
        var params: [String: any Sendable] = ["harness": harness, "session": session, "view": "full", "count": Self.entries]
        switch spot {
        case .around(let id): params["around"] = id
        case .before(let place): params["before"] = place
        case .after(let place): params["after"] = place
        case .newest: break
        }
        let data = try await client.call(method: FedOperation.sessionChatRead.rawValue, params: params)
        try Task.checkCancellation()
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any], let served = answer["log"] as? String
        else { throw Unreadable() }
        if let log, served != log {
            // Places count only under one name. The history was rewritten, or
            // the chat has moved, so nothing read before can be joined to it.
            self.log = nil
            (rows, top, bottom, messageID) = ([], nil, nil, nil)
            return .newest
        }
        guard let stretch = (answer["stretches"] as? [[String: Any]])?.first,
              let entries = answer["entries"] as? [[String: Any]] else { throw Unreadable() }
        if case .around(let id) = spot, !entries.contains(where: { $0["message"] as? String == id || $0["id"] as? String == id }) {
            throw Unreadable()
        }
        log = served
        let held = Set(rows.map(\.id))
        let new = entries.compactMap(ChatListEntry.init).filter { !$0.waits }.sorted { $0.place < $1.place }
            .compactMap(Self.row).filter { !held.contains($0.id) }
        let from = stretch["from"] as? String, end = stretch["before"] as? String
        switch spot {
        case .around, .newest:
            (rows, top, bottom) = (new, from, end)
            return new.isEmpty ? from.map(Spot.before) ?? end.map(Spot.after) : nil
        case .before(let place):
            rows = new + rows
            // A place that doesn't move on would be read for ever.
            top = from == place ? nil : from
            return new.isEmpty ? top.map(Spot.before) : nil
        case .after(let place):
            rows += new
            bottom = end == place ? nil : end
            return new.isEmpty ? bottom.map(Spot.after) : nil
        }
    }

    /// What was said, without the Fonso's thoughts and calls.
    private static func row(_ entry: ChatListEntry) -> Row? {
        switch entry.kind {
        case .person, .handOff, .askAnswer, .arrival, .passage, .say: break
        default: return nil
        }
        var message = entry.message
        let words = entry.words.isEmpty ? message.text : entry.words
        guard !words.allSatisfy(\.isWhitespace) else { return nil }
        if entry.kind == .say { message.$text = .ordered([.text(words)]) }
        return Row(id: entry.id, message: message)
    }
}
