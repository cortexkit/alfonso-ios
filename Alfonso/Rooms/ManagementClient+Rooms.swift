import Foundation

/// The Rooms surface's operations, expressed over the raw management call seam
/// in the same style as the ask ops in ManagementClient.swift.
///
/// Writes that append an event return a receipt that names the event to look for
/// in later list and transcript reads. In a room shared by several computers,
/// the receipt can arrive before its event reaches the room's log.
///
/// The operation names and reply shapes are the daemon's, not this app's: they
/// must match what the peer exposes, which is why they are spelled literally
/// here rather than derived.
extension ManagementClient {
    /// Every room, fleet-wide. `rooms.list_for_user` is the user-scoped
    /// projection (no membership requirement — a remote device sees the whole
    /// fleet, mirroring ask.list_pending_for_user); rows omit the caller-
    /// membership fields, which the row model already treats as optional.
    func roomsList() async throws -> [RoomsListRow] {
        try await roomsListResult().rooms
    }

    func roomsListResult() async throws -> RoomsListResult {
        let data = try await call(method: FedOperation.roomsListForUser.rawValue, params: [:])
        return try JSONDecoder().decode(RoomsListResult.self, from: data)
    }

    /// A window of the room's transcript. `sinceSeq` is always sent explicitly:
    /// omitting it makes the server default to the caller's ack cursor, which would
    /// serve an empty transcript on rejoin. 0 reads full history.
    ///
    /// `rooms.read_for_user` is the observer projection, and it is what this
    /// device must call: `rooms.read` requires the caller to be a MEMBER of the
    /// room, which a phone never is — it observes the fleet rather than joining
    /// it — so every such read is refused by the daemon while the listing beside
    /// it succeeds. The observer read also performs no member bookkeeping, so
    /// reading here cannot advance a real member's delivery cursor.
    func roomsRead(roomId: String, sinceSeq: UInt64, limit: Int = 500) async throws -> RoomsReadResult {
        let params: [String: any Sendable] = [
            "roomId": roomId, "sinceSeq": sinceSeq, "limit": limit,
        ]
        let raw = try await roomsCallValue(method: FedOperation.roomsReadForUser.rawValue, params: params)
        return try Self.roomsDecode(RoomsReadResult.self, from: raw)
    }

    /// Sends a text post. `sendId` is a client-minted idempotency key the server
    /// dedupes on, so a retried delivery can never append twice. `urgent`
    /// wakes whom the post addresses at once, even in their quiet hours; it
    /// is sent only when set.
    func roomsPost(
        roomId: String, text: String, sendId: String, urgent: Bool = false,
        rememberLostReply: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> RoomsMutationResult {
        var params: [String: any Sendable] = ["roomId": roomId, "text": text, "sendId": sendId]
        if urgent { params["urgent"] = true }
        let raw = try await roomsCallValue(method: FedOperation.roomsPost.rawValue, params: params,
                                           rememberLostReply: rememberLostReply)
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    /// Sends a participation signal (ACK_AGREE, ACK, REQUEST_STAGE, …).
    func roomsSignal(roomId: String, kind: String, seq: UInt64? = nil, sendId: String) async throws -> RoomsMutationResult {
        var params: [String: any Sendable] = ["roomId": roomId, "kind": kind, "sendId": sendId]
        if let seq { params["seq"] = seq }
        let raw = try await roomsCallValue(method: FedOperation.roomsSignal.rawValue, params: params)
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    /// Adds a registry agent to a room, named by its registry name. The app
    /// itself invites by id, because a name can go to another agent before the
    /// request arrives. The computer takes the caller from the connection, so
    /// the request names only the room and the agent. A channel seats the
    /// agent at once; a meeting invites it, and it enters once it answers.
    func roomsInvite(roomId: String, agentName: String, sendId: String? = nil) async throws -> RoomsMutationResult {
        try await roomsInvite(roomId: roomId, invitee: ["agent": agentName], sendId: sendId)
    }

    func roomsInvite(roomId: String, agentID: String, sendId: String) async throws -> RoomsMutationResult {
        try await roomsInvite(roomId: roomId, invitee: ["agent_id": agentID], sendId: sendId)
    }

    private func roomsInvite(roomId: String, invitee: [String: String], sendId: String?) async throws -> RoomsMutationResult {
        var params: [String: any Sendable] = ["roomId": roomId, "invitee": invitee]
        if let sendId { params["sendId"] = sendId }
        let raw = try await roomsCallValue(
            method: FedOperation.roomsInvite.rawValue,
            params: params)
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    func roomsCreate(title: String, joinPolicy: String? = nil,
                     invitees: [[String: String]] = [], sendId: String) async throws -> RoomsMutationResult {
        var params: [String: any Sendable] = ["title": title, "sendId": sendId]
        if let joinPolicy { params["join_policy"] = joinPolicy }
        if !invitees.isEmpty { params["invitees"] = invitees }
        let raw = try await roomsCallValue(method: FedOperation.roomsCreate.rawValue, params: params)
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    func roomsLeave(roomId: String, sendId: String) async throws -> RoomsMutationResult {
        let raw = try await roomsCallValue(method: FedOperation.roomsLeave.rawValue,
                                         params: ["roomId": roomId, "sendId": sendId])
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    func roomsAdjourn(roomId: String, sendId: String) async throws -> RoomsMutationResult {
        let raw = try await roomsCallValue(method: FedOperation.roomsAdjourn.rawValue,
                                         params: ["roomId": roomId, "sendId": sendId])
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    /// Removes an agent from a room, named by its registry id. `sendId` is
    /// minted by the phone and repeated when a request's reply was lost: the
    /// computer returns the original receipt, with its current state, on a
    /// retry. It refuses removal of the room's chair, the caller, or other
    /// human members with `forbidden`.
    func roomsRemove(roomId: String, agentID: String, sendId: String) async throws -> RoomsMutationResult {
        try await roomsRemove(roomId: roomId, member: ["agent_id": agentID], sendId: sendId)
    }

    /// Removes the agent that has the name when the request arrives. Only for
    /// a member whose id the app doesn't know.
    func roomsRemove(roomId: String, agentName: String, sendId: String) async throws -> RoomsMutationResult {
        try await roomsRemove(roomId: roomId, member: ["agent": agentName], sendId: sendId)
    }

    private func roomsRemove(roomId: String, member: [String: String], sendId: String) async throws -> RoomsMutationResult {
        let raw = try await roomsCallValue(
            method: FedOperation.roomsRemove.rawValue,
            params: ["roomId": roomId, "member": member, "sendId": sendId])
        return try Self.roomsDecode(RoomsMutationResult.self, from: raw)
    }

    /// Advances the caller's read cursor; keeps unread counts honest while a room is
    /// open. The reply carries nothing the surface needs.
    func roomsAck(roomId: String, ackSeq: UInt64) async throws {
        _ = try await roomsCallValue(method: FedOperation.roomsAck.rawValue, params: ["roomId": roomId, "ackSeq": ackSeq])
    }

    /// Marks the room read through the newest post the reader saw. The reply
    /// names the room's resulting position and its current unread and mention
    /// counts, so the list can show them without waiting for its next read.
    /// An older position than the one held succeeds without moving anything.
    func roomsMarkRead(roomId: String, throughSeq: UInt64) async throws -> RoomsMarkReadResult {
        let raw = try await roomsCallValue(
            method: FedOperation.roomsMarkRead.rawValue,
            params: ["roomId": roomId, "throughSeq": throughSeq])
        return try Self.roomsDecode(RoomsMarkReadResult.self, from: raw)
    }

    func roomsRepair(roomId: String) async throws -> RoomRepairReply {
        let raw = try await roomsCallValue(method: FedOperation.roomsRepair.rawValue, params: ["roomId": roomId])
        return try Self.roomsDecode(RoomRepairReply.self, from: raw)
    }

    func roomsDismissRejected(roomId: String, sendId: String) async throws -> RoomDismissReply {
        let raw = try await roomsCallValue(method: FedOperation.roomsDismissRejected.rawValue,
                                           params: ["roomId": roomId, "sendId": sendId])
        return try Self.roomsDecode(RoomDismissReply.self, from: raw)
    }

    // MARK: Decoding helpers

    /// Parses the JSON result bytes back into a value tree on the caller's side of
    /// the concurrency boundary. `.fragmentsAllowed` because some replies can be a
    /// bare scalar or `null`.
    private func roomsCallValue(
        method: String, params: [String: any Sendable],
        rememberLostReply: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> Any {
        let mutations = [
            FedOperation.roomsCreate, .roomsLeave, .roomsAdjourn,
            FedOperation.roomsPost, .roomsSignal, .roomsInvite, .roomsRemove, .roomsAck, .roomsMarkRead,
            .roomsRepair, .roomsDismissRejected,
        ]
        let data: Data
        if mutations.contains(where: { $0.rawValue == method }) {
            do {
                if method == FedOperation.roomsDismissRejected.rawValue || method == FedOperation.roomsRepair.rawValue {
                    data = try await callTracked(method: method, params: params).body
                } else {
                    data = try await callTrackedRetryingStoreBusy(method: method, params: params).body
                }
            } catch let error as ManagementTrackedCallError {
                guard let effect = error.lostReplyEffect, !Task.isCancelled else { throw error.underlying }
                await rememberLostReply?(effect)
                switch await settledMutation(effect: effect, method: method) {
                case let .reply(reply): data = reply
                case let .refused(failure), let .notSent(failure): throw failure
                case .indeterminate, .unknown: throw error.underlying
                }
            }
        } else {
            data = try await call(method: method, params: params)
        }
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }

    private static func roomsDecode<T: Decodable>(_ type: T.Type, from any: Any) throws -> T {
        guard JSONSerialization.isValidJSONObject(any) || any is [Any] else {
            throw ManagementCallError(message: "reply was not decodable JSON")
        }
        let data = try JSONSerialization.data(withJSONObject: any)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
