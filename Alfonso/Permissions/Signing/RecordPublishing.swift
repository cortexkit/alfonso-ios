import Foundation

/// Signed records on their way to a computer (`fleet.record_publish`), and what it answers.
enum RecordPublishing {
    /// Refusals of a computer. The first: so many permissions don't fit into one call. The second: it has another record under this id.
    static let tooLarge = "elicitation_request_too_large"
    static let conflict = "elicitation_request_conflict"

    /// Which of these new records the computer says it has, by their place. It names each one once, in a state that is documented, and
    /// either with this digest or with the container of the same permission that it had before.
    static func taken(_ records: [(id: String, digest: String)], _ body: Data) -> Set<Int> {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let answers = object["records"] as? [[String: Any]] else { return [] }
        return Set(records.indices.filter { index in
            let named = answers.filter { $0["id"] as? String == records[index].id }
            guard named.count == 1, ["queued", "published"].contains(named[0]["state"] as? String) else { return false }
            let stays = named[0]["stays_b64url"] as? String
            return named[0]["record_digest"] as? String == records[index].digest || stays?.isEmpty == false
        })
    }

    /// The container that the computer keeps in place of the sent one, because it had the same permission already. Nil if it keeps the sent
    /// one.
    static func stays(for id: String, _ body: Data) -> String? {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let answers = (object?["records"] as? [[String: Any]])?.filter { $0["id"] as? String == id } ?? []
        guard let stays = answers.first?["stays_b64url"] as? String, !stays.isEmpty else { return nil }
        return stays
    }
}

extension ManagementClient {
    /// Sends signed records as one tracked change, all or none. The parameters are the library's own (`RecordsToPublish.params`), or made of
    /// some of its containers.
    func publishRecords(_ params: String, dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ManagementTrackedReply {
        guard let params = try? JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any] else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementCallError(message: "unreadable records")))
        }
        return try await callTracked(method: FedOperation.fleetRecordPublish.rawValue,
                                     params: params.mapValues(CingulateListReply.sendableJSON), dispatchAllowed: dispatchAllowed)
    }
}
