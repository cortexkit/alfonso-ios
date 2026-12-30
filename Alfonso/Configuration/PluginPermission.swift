import CoreFoundation
import Foundation

/// The permission of a plugin as Approvals lists it: whether its removal still waits, and what names it on several computers. The list of
/// plugins says neither.
struct PluginPermission: Equatable, Sendable {
    let id: String
    /// Approvals has saved a removal that the service hasn't applied yet. The permission counts until then.
    let revokePending: Bool
    /// Whether it still allows something. A row can also tell of a refusal or of a removal.
    let allows: Bool
    /// Nil if it counts on one computer, or if its signed record can't be read.
    let everywhere: PermissionEverywhere?
    /// This computer can remove it from all others, too.
    let revokesEverywhere: Bool

    struct Listed: Equatable, Sendable {
        let permissions: [PluginPermission]
        /// Every row could be read, and the service has read all of its own.
        let isComplete: Bool
    }

    /// Nil if the service hasn't listed its permissions. Rows that can't be read are left out and counted.
    static func listed(in reply: Data) throws -> Listed? {
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any], let modules = object["modules"] as? [[String: Any]] else {
            throw ManagementCallError(message: "permissions list reply had no modules")
        }
        guard let module = modules.first(where: { $0["module"] as? String == ConfigurationWire.pluginModule }),
              module["status"] as? String == "ok", let rows = module["grants"] as? [Any] else { return nil }
        let permissions = rows.compactMap(Self.init)
        return Listed(permissions: permissions, isComplete: permissions.count == rows.count && module["incomplete"] as? Bool != true)
    }

    private init?(_ value: Any) {
        guard let row = value as? [String: Any], let id = row["id"] as? String, !id.isEmpty,
              row["module"] as? String == ConfigurationWire.pluginModule else { return nil }
        let pending = row["revoke_pending"].map { !($0 is NSNull) } ?? false
        (self.id, revokePending) = (id, pending)
        allows = row["effect"] == nil && row["revoke"] == nil
        let fleet = row["fleet"] as? [String: Any], computers = fleet?["computers"] as? [[String: Any]] ?? []
        let machines = computers.compactMap { $0["machine_id"] as? String }.filter { !$0.isEmpty }
        if let grant = fleet?["grant_id"] as? String, let key = fleet?["row_key"] as? String, fleet?["record_digest"] is String,
           !machines.isEmpty, Set(machines).count == computers.count {
            everywhere = .init(grantID: grant, rowKey: key)
        } else {
            everywhere = nil
        }
        revokesEverywhere = (fleet?["revoke_all"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
    }
}

extension ManagementClient {
    func pluginPermissions() async throws -> PluginPermission.Listed? {
        try PluginPermission.listed(in: await call(method: FedOperation.permissionsListAll.rawValue, params: [:]))
    }
}
