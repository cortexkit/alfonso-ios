import Foundation
import Observation

struct PeerThreadMessage: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let fromAgentId: String
    let toAgentId: String
    let body: String
    let sentAt: Int64
    let read: Bool
    let readAt: Int64?
    let replyToId: String?
    let urgency: String?

    var urgencyLabel: String? {
        switch urgency {
        case "urgent", "high": "Urgent"
        case "normal": "Normal priority"
        case "low": "Low priority"
        default: nil
        }
    }
}

struct PeerThreadReply: Decodable, Equatable, Sendable {
    let messages: [PeerThreadMessage]
    /// Toward the oldest message, and toward the newest. Nil at that end.
    let next, newer: String?

    private struct Envelope: Decodable {
        let result: PeerThreadReply?
        let code: String?
        let message: String?
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(Envelope.self, from: data)
        if let reply = envelope.result { return reply }
        if let code = envelope.code { throw ManagementCallError(message: envelope.message ?? "", code: code) }
        return try decoder.decode(Self.self, from: data)
    }
}

/// Where a page of a conversation begins.
enum PeerThreadPlace: Sendable {
    case newest
    /// With this message in the middle.
    case around(String)
    case before(String), after(String)
}

extension ManagementClient {
    func peerThread(agent: String, other: String, at place: PeerThreadPlace = .newest, limit: Int = 50) async throws -> PeerThreadReply {
        var params: [String: any Sendable] = ["agent_a": agent, "agent_b": other, "limit": min(max(limit, 1), 200)]
        switch place {
        case .newest: break
        case let .around(message): params["around"] = message
        case let .before(cursor): params["before"] = cursor
        case let .after(cursor): params["after"] = cursor
        }
        let data = try await call(method: FedOperation.peerThread.rawValue, params: params)
        return try PeerThreadReply.decode(data)
    }
}

@MainActor @Observable
final class PeerThreadModel {
    enum Problem: Equatable {
        case refused, unavailable

        var explanation: String {
            switch self {
            case .refused: "The computer didn’t allow this conversation to open."
            case .unavailable: "Couldn’t load the conversation."
            }
        }
    }

    /// Oldest first.
    private(set) var messages: [PeerThreadMessage] = []
    private(set) var loading = false
    private(set) var problem: Problem?
    private(set) var hasRead = false
    /// Where the older messages go on.
    private(set) var next: String?
    /// Where the newer ones do. Nil once the newest one is here.
    private(set) var newer: String?
    private var isLoadingNewer = false
    private var seenIDs = Set<String>()
    private var usedCursors = Set<String>()
    private let client: (any ManagementClient)?
    let agent: String
    let other: String
    private let limit: Int

    init(client: (any ManagementClient)?, agent: String, other: String, limit: Int = 50) {
        self.client = client
        self.agent = agent
        self.other = other
        self.limit = limit
    }

    /// Opens the conversation with `target` in the middle, or at its end without one. After that each call brings older messages.
    func load(at target: String? = nil) async {
        guard !loading, !hasRead || next != nil else { return }
        guard let client else { problem = .unavailable; return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let opens = !hasRead
            let reply = if let next { try await page(.before(next), client) } else { try await opening(at: target, client) }
            try Task.checkCancellation()
            next = unused(reply.next)
            if opens { newer = unused(reply.newer) }
            messages.insert(contentsOf: new(in: reply), at: 0)
            hasRead = true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            problem = error.managementCode != nil || ToolDisplayWire.unavailable(error) ? .refused : .unavailable
        }
    }

    /// Brings newer messages, if the conversation was opened in the middle. A failure says nothing, and the next call tries again.
    func loadNewer() async {
        guard let client, let newer, !isLoadingNewer else { return }
        isLoadingNewer = true
        defer { isLoadingNewer = false }
        guard let reply = try? await page(.after(newer), client), !Task.isCancelled else { return }
        self.newer = unused(reply.newer)
        messages += new(in: reply)
    }

    private func page(_ place: PeerThreadPlace, _ client: any ManagementClient) async throws -> PeerThreadReply {
        try await client.peerThread(agent: agent, other: other, at: place, limit: limit)
    }

    /// A message that isn't there any more doesn't keep the conversation shut.
    private func opening(at target: String?, _ client: any ManagementClient) async throws -> PeerThreadReply {
        guard let target else { return try await page(.newest, client) }
        do { return try await page(.around(target), client) } catch let error where ["not_found", "invalid_request"].contains(error.managementCode) {
            return try await page(.newest, client)
        }
    }

    /// A cursor that comes a second time would lead around in a circle.
    private func unused(_ cursor: String?) -> String? {
        cursor.flatMap { usedCursors.insert($0).inserted ? $0 : nil }
    }

    /// The messages between these two that aren't here yet, oldest first.
    private func new(in reply: PeerThreadReply) -> [PeerThreadMessage] {
        reply.messages.reversed().filter {
            (($0.fromAgentId == agent && $0.toAgentId == other) || ($0.fromAgentId == other && $0.toAgentId == agent))
                && seenIDs.insert($0.id).inserted
        }
    }
}
