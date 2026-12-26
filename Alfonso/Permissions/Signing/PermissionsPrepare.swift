import Foundation
import SignedKit

/// "Confirm…" and "Allow again…" ask a computer what has to be signed (`permissions.prepare`), and bring it back signed
/// (`fleet.record_publish`).
enum PermissionsPrepare {
    /// Declared on every read of the Permissions page, and only by a build that can sign.
    static let feature = "permissions-sign"
    /// The most rows that one call takes. Newer computers take more than this, but nothing says beforehand which ones do, and the others
    /// refuse the whole call.
    static let maximumRows = 32
    /// Refusals of a computer. The first: so many permissions don't fit into one call. The second: it has another record under this id.
    static let tooLarge = "elicitation_request_too_large"
    static let conflict = "elicitation_request_conflict"

    /// A row, and the record that the person has seen behind it.
    struct Target: Equatable, Sendable {
        let row: PermissionGrantKey
        let recordDigest: String
    }

    enum Reply: Equatable, Sendable {
        /// For SignedKit, as it came.
        case prepared(Data)
        /// Nothing was prepared, because of these rows. The others can be asked for again without them.
        case refused(code: String, rows: [PermissionGrantKey])
    }

    static func reply(from data: Data) throws -> Reply {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ManagementCallError(message: "permissions prepare reply was not an object")
        }
        guard object["outcome"] != nil else { return .prepared(data) }
        guard object["outcome"] as? String == "refused", let code = object["code"] as? String,
              let targets = object["targets"] as? [[String: Any]] else {
            throw ManagementCallError(message: "permissions prepare reply had an unknown outcome")
        }
        return .refused(code: code, rows: targets.compactMap { target in
            guard let module = target["module"] as? String, let id = target["id"] as? String else { return nil }
            return PermissionGrantKey(module: module, id: id)
        })
    }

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
    /// Changes nothing on the computer.
    func preparePermissions(_ action: PreparedRecords.Action, _ targets: [PermissionsPrepare.Target]) async throws -> PermissionsPrepare.Reply {
        let data = try await call(method: FedOperation.permissionsPrepare.rawValue, params: [
            "action": action.rawValue,
            "clientFeatures": [PermissionsPrepare.feature],
            "targets": targets.map { ["module": $0.row.module, "id": $0.row.id, "record_digest": $0.recordDigest] },
        ])
        return try PermissionsPrepare.reply(from: data)
    }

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
