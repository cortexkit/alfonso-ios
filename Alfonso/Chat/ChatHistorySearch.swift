import Foundation

extension MagicContextReads {
    static func searchParams(
        query: String, runner: String, harness: String, session: String,
        sources: [String]? = nil, cursor: String? = nil
    ) -> [String: any Sendable] {
        var params: [String: any Sendable] = [
            "query": query,
            "scope": ["session": sessionParams(runner: runner, harness: harness, session: session)],
        ]
        if let sources { params["sources"] = sources }
        if let cursor { params["cursor"] = cursor }
        return params
    }

    static func search(_ data: Data) throws -> ChatSearchReply {
        try JSONDecoder().decode(ChatSearchReply.self, from: data)
    }
}

struct ChatSearchReply: Decodable, Sendable {
    let hits: [ChatSearchHit]
    let nextCursor: String?
    /// False when some old messages of the chat can't be searched, now and later. Searching again finds no more.
    let complete: Bool?
    let cause: SummarizerState.Cause?
    enum CodingKeys: String, CodingKey { case hits, nextCursor = "next_cursor", complete, cause }

    /// What the person has to know of messages that weren't searched.
    var gap: String? { complete == false ? cause?.said ?? String(localized: .Chat.searchIncomplete) : nil }
}

struct ChatSearchHit: Decodable, Identifiable, Equatable, Sendable {
    struct Chat: Decodable, Equatable, Sendable {
        let runner: String
        let harness: String
        let session: String
    }
    let session: Chat
    let messageID: String?
    let role: String?
    let atMs: Int64?
    let snippet: String
    let matchRanges: [[Int]]
    let source: String

    var id: String { [session.runner, session.harness, session.session, source, messageID ?? snippet].joined(separator: "\u{0}") }
    enum CodingKeys: String, CodingKey {
        case session, messageID = "message_id", role, atMs = "at_ms", snippet
        case matchRanges = "match_ranges", source
    }

    /// Search offsets count UTF-8 bytes, not Swift characters or UTF-16 units.
    /// Reject partial scalars and partial graphemes rather than rounding them.
    var highlightRanges: [Range<String.Index>] {
        let bytes = snippet.utf8
        return matchRanges.compactMap { offsets in
            guard offsets.count == 2, offsets[0] >= 0, offsets[1] > offsets[0],
                  offsets[1] <= bytes.count,
                  let lower = String.Index(bytes.index(bytes.startIndex, offsetBy: offsets[0]), within: snippet),
                  let upper = String.Index(bytes.index(bytes.startIndex, offsetBy: offsets[1]), within: snippet),
                  (lower == snippet.endIndex || snippet.indices.contains(lower)),
                  (upper == snippet.endIndex || snippet.indices.contains(upper))
            else { return nil }
            return lower..<upper
        }
    }

    func author(agentName: String) -> String { role == "user" ? String(localized: .Chat.searchYou) : agentName }
    func when(now: Date = .now) -> String {
        guard let atMs else { return String(localized: .Chat.searchNoTime) }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: Date(timeIntervalSince1970: Double(atMs) / 1000), relativeTo: now)
    }
}

/// One eligibility read per chat opening. Unknown is deliberately not available.
/// The same read's breakdown is kept for the creature panel, so the panel's
/// first opening is already the height the context section gives it.
@MainActor @Observable
final class ChatSearchAvailability {
    private(set) var offered: Bool?
    private(set) var managed: Bool?
    /// What the breakdown said about the chat's context, or `.loading` while
    /// no reply carried a row.
    private(set) var context: SessionContextReads.Breakdown = .loading
    private var readTask: Task<Void, Never>?
    var didChange: (() -> Void)?
    var isVisible: Bool { Self.isVisible(offered: offered, managed: managed) }

    static func isVisible(offered: Bool?, managed: Bool?) -> Bool { offered == true && managed == true }

    func read(client: any ManagementClient, runner: String, harness: String, session: String) async {
        if let readTask { await readTask.value; return }
        let task = Task { [weak self] in
            async let offersSearch = client.isOperationAvailable(FedOperation.contextSearch.rawValue)
            let breakdown = try? await client.magicContextTokenBreakdown(runner: runner, harness: harness, session: session)
            guard !Task.isCancelled else { return }
            self?.managed = breakdown?.row?.managed.value
            if let row = breakdown?.row { self?.context = row.isManaged ? .managed(row) : .unmanaged }
            self?.offered = await offersSearch
        }
        readTask = task
        await task.value
    }

    func hideUnmanaged() { managed = false; didChange?() }
}

@MainActor @Observable
final class ChatHistorySearch {
    enum State: Equatable { case idle, loading, ready, failed, unavailable }
    private(set) var state: State = .idle
    private(set) var hits: [ChatSearchHit] = []
    private(set) var nextCursor: String?
    /// Why the results may not be all. The same on every page.
    private(set) var gap: String?
    private(set) var query = ""
    private var generation = 0
    private var loadingCursor: String?
    let client: any ManagementClient
    let runner: String
    let harness: String
    let session: String
    let availability: ChatSearchAvailability

    init(client: any ManagementClient, runner: String, harness: String, session: String, availability: ChatSearchAvailability) {
        self.client = client
        self.runner = runner
        self.harness = harness
        self.session = session
        self.availability = availability
    }

    func search(_ query: String) async {
        generation += 1
        self.query = query
        hits = []
        nextCursor = nil
        gap = nil
        loadingCursor = nil
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { state = .idle; return }
        await fetch(cursor: nil, generation: generation)
    }

    func more() async {
        guard let nextCursor, loadingCursor == nil else { return }
        await fetch(cursor: nextCursor, generation: generation)
    }

    func retry() async {
        if hits.isEmpty { await search(query) } else { await more() }
    }

    private func fetch(cursor: String?, generation: Int) async {
        state = .loading
        loadingCursor = cursor ?? loadingCursor
        do {
            let data = try await client.call(
                method: FedOperation.contextSearch.rawValue,
                params: MagicContextReads.searchParams(
                    query: query, runner: runner, harness: harness, session: session, sources: ["message"], cursor: cursor))
            let reply = try MagicContextReads.search(data)
            guard generation == self.generation, !Task.isCancelled else { return }
            var seen = Set(hits.map(\.id))
            // Scope is part of the request, but never open a foreign chat if a
            // stale or malformed reply includes one anyway.
            hits += reply.hits.filter {
                $0.session.runner == runner && $0.session.harness == harness && $0.session.session == session &&
                    $0.source == "message" && seen.insert($0.id).inserted
            }
            nextCursor = reply.nextCursor == cursor ? nil : reply.nextCursor
            gap = reply.gap
            state = .ready
        } catch {
            guard generation == self.generation, !Task.isCancelled, !error.isCancellation else { return }
            if error.managementCode == "session_not_found" {
                availability.hideUnmanaged()
                hits = []
                nextCursor = nil
                state = .unavailable
            } else if cursor != nil, error.managementCode == "cursor_invalid" {
                await fetch(cursor: nil, generation: generation)
            } else { state = .failed }
        }
        if generation == self.generation { loadingCursor = nil }
    }
}
