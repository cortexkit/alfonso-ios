import Foundation
import Observation

extension MagicContextReads {
    static func contextStatesParams(
        runner: String, harness: String, session: String, messageIDs: [String], ifVersion: String? = nil
    ) -> [String: any Sendable] {
        var params: [String: any Sendable] = [
            "session": sessionParams(runner: runner, harness: harness, session: session),
            "message_ids": messageIDs,
        ]
        if let ifVersion { params["if_version"] = ifVersion }
        return params
    }

    static func contextStates(_ data: Data) throws -> ToolContextStatesReply {
        try JSONDecoder().decode(ToolContextStatesReply.self, from: data)
    }
}

extension ManagementClient {
    func magicContextToolStates(
        runner: String, harness: String, session: String, messageIDs: [String], ifVersion: String?
    ) async throws -> ToolContextStatesReply {
        let data = try await call(
            method: FedOperation.contextStates.rawValue,
            params: MagicContextReads.contextStatesParams(
                runner: runner, harness: harness, session: session, messageIDs: messageIDs, ifVersion: ifVersion))
        return try MagicContextReads.contextStates(data)
    }
}

struct ToolContextStatesReply: Decodable, Sendable {
    struct Message: Decodable, Sendable {
        let messageID: String
        let items: [Item]?
        /// What each dropped part took before it was dropped.
        var droppedParts: [DroppedPart]? = nil

        private enum CodingKeys: String, CodingKey {
            case messageID = "message_id", items, droppedParts = "dropped_parts"
        }
    }

    struct DroppedPart: Decodable, Sendable {
        struct Size: Decodable, Sendable {
            let tokens: Int64?
            let bytes: Int64?
        }

        let partRef: Item.PartRef?
        let size: Size?

        private enum CodingKeys: String, CodingKey { case partRef = "part_ref", size }
    }

    struct Item: Decodable, Sendable {
        struct PartRef: Decodable, Sendable {
            let partKey: String?

            private enum CodingKeys: String, CodingKey { case partKey = "part_key" }
        }

        let kind: String
        let partRef: PartRef?
        let state: String
        let tokens: Int64?
        let isEstimated: Bool
        // Present only as true on parts the model never received; absent otherwise.
        let notSent: Bool

        init(kind: String, partRef: PartRef?, state: String, tokens: Int64?, notSent: Bool = false) {
            self.kind = kind
            self.partRef = partRef
            self.state = state
            self.tokens = tokens
            self.isEstimated = false
            self.notSent = notSent
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(String.self, forKey: .kind)
            partRef = try container.decodeIfPresent(PartRef.self, forKey: .partRef)
            state = try container.decode(String.self, forKey: .state)
            tokens = try container.decodeIfPresent(Int64.self, forKey: .tokens)
            isEstimated = try container.decodeIfPresent(String.self, forKey: .source) == "estimate"
            notSent = try container.decodeIfPresent(Bool.self, forKey: .notSent) ?? false
        }

        private enum CodingKeys: String, CodingKey {
            case partRef = "part_ref", kind, state, tokens, source, notSent = "not_sent"
        }
    }

    let state: String
    let version: String?
    let messages: [Message]?
}

struct ToolContextDetails: Equatable {
    /// What a dropped piece of thinking took before it was dropped, as Magic
    /// Context measured it.
    enum DroppedSize: Equatable {
        case tokens(Int64), bytes(Int64)
    }

    let tokens: Int64?
    let isStamped: Bool
    let notSent: Bool
    let isDropped: Bool
    let isEstimated: Bool
    var droppedSize: DroppedSize? = nil

    init(tokens: Int64?, isStamped: Bool, notSent: Bool = false, isDropped: Bool = false, isEstimated: Bool = false,
         droppedSize: DroppedSize? = nil) {
        self.tokens = tokens
        self.isStamped = isStamped
        self.notSent = notSent
        self.isDropped = isDropped
        self.isEstimated = isEstimated
        self.droppedSize = droppedSize
    }

    static func partKey(for call: AgentToolCall) -> String? { call.partKey }
}

/// Owns one chat's visible tool details. Page changes let the visible messages
/// be read again; scrolling only adds messages not yet attempted on that page.
@MainActor @Observable
final class ToolContextDetailsStore {
    typealias Read = @MainActor ([String], String?) async throws -> ToolContextStatesReply
    static let maxMessages = 100

    @ObservationIgnored private var details: [String: [String: ToolContextDetails]] = [:]
    private var detailsRevision = 0
    private var hidesDetails = false
    @ObservationIgnored private var failedPage: Int?
    @ObservationIgnored private var version: String?
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private var page: Int?
    @ObservationIgnored private var visibleIDs: [String] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func details(for call: AgentToolCall, messageID: String) -> ToolContextDetails? {
        guard let key = ToolContextDetails.partKey(for: call) else { return nil }
        return details(forPart: key, messageID: messageID)
    }

    /// A call's or a piece of thinking's facts, by its part key.
    func details(forPart key: String, messageID: String) -> ToolContextDetails? {
        guard !hidesDetails else { return nil }
        _ = detailsRevision
        return details[messageID]?[key]
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        visibleIDs = []
    }

    func reset() {
        cancel()
        version = nil
        failedPage = nil
        hidesDetails = false
        attempted.removeAll()
        if !details.isEmpty {
            details.removeAll()
            detailsRevision &+= 1
        }
    }

    func update(enabled: Bool, onScreen: Bool, page: Int, visibleIDs: [String], read: @escaping Read) {
        guard enabled, onScreen else { cancel(); return }
        if self.page != page {
            cancel()
            self.page = page
            attempted.removeAll(keepingCapacity: true)
        }
        self.visibleIDs = visibleIDs
        guard failedPage != page, task == nil, visibleIDs.contains(where: { !attempted.contains($0) }) else { return }
        let generation = generation
        task = Task { [weak self] in
            while let self, self.generation == generation, !Task.isCancelled {
                var seen: Set<String> = []
                var batch: [String] = []
                for id in self.visibleIDs where !self.attempted.contains(id) && seen.insert(id).inserted {
                    batch.append(id)
                    if batch.count == Self.maxMessages { break }
                }
                guard !batch.isEmpty else { self.task = nil; return }
                let reply = try? await read(batch, self.version)
                guard self.generation == generation, !Task.isCancelled else { return }
                // A refusal may mean Magic Context on this computer doesn't
                // serve this read yet. Keep the prior reply for conditional
                // reads, but show only durations until a changed page gets a
                // successful reply.
                guard let reply, reply.state == "ready" || reply.state == "unchanged" else {
                    self.hidesDetails = true
                    self.failedPage = page
                    self.task = nil
                    return
                }
                self.attempted.formUnion(batch)
                self.apply(reply, requested: batch)
                self.hidesDetails = false
            }
        }
    }

    func suspendViewport() { visibleIDs = [] }

    func apply(_ reply: ToolContextStatesReply, requested: [String]) {
        guard reply.state == "ready" else { return }
        version = reply.version
        // Compare and replace only the requested messages, not the history
        // accumulated while scrolling. Notify the visible rows once per reply.
        var updated: [String: [String: ToolContextDetails]] = [:]
        let requested = Set(requested)
        if let messages = reply.messages {
            for message in messages where requested.contains(message.messageID) {
                for item in message.items ?? [] where item.kind == "tool" || item.kind == "reasoning" {
                    guard let key = item.partRef?.partKey else { continue }
                    let dropped = item.state == "dropped"
                    // A dropped piece of thinking says what it took; a call
                    // says only that it was dropped, as the desktop does.
                    let size = item.kind == "reasoning" && dropped
                        ? message.droppedParts?.first { $0.partRef?.partKey == key }?.size : nil
                    let droppedSize: ToolContextDetails.DroppedSize? = size.flatMap { size in
                        size.tokens.map { .tokens($0) } ?? size.bytes.map { .bytes($0) }
                    }
                    updated[message.messageID, default: [:]][key] = ToolContextDetails(
                        tokens: item.tokens, isStamped: item.state == "stamped" || dropped,
                        notSent: item.notSent, isDropped: dropped, isEstimated: item.isEstimated,
                        droppedSize: droppedSize)
                }
            }
        }
        var changed = false
        for id in requested where details[id] != updated[id] {
            details[id] = updated[id]
            changed = true
        }
        if changed { detailsRevision &+= 1 }
    }
}
