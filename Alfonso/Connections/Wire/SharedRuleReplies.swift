import Foundation

extension ConnectionsWire {
    /// The receipt for a signed rule must expressly say that it is shared.
    struct SharedRuleReceipt: Decodable {
        private let shared: Bool
        private let outcome: RuleAddOutcome

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            shared = try fields.decode(Bool.self, forKey: .shared)
            outcome = try RuleAddOutcome(from: decoder)
        }

        private enum Key: CodingKey { case shared }

        var accepted: (id: String, unchanged: Bool)? {
            guard shared else { return nil }
            switch outcome {
            case .added(let id): return (id, false)
            case .unchanged(let id): return (id, true)
            default: return nil
            }
        }
    }

    /// The same grants that Plexus returns to Approvals. Only a fresh reading of Plexus can settle a lost write.
    struct SharedRuleList: Decodable {
        private struct Row: Decodable {
            struct Fleet: Decodable {
                let grantID: String
                let recordDigest: String

                enum CodingKeys: String, CodingKey { case grantID = "grant_id", recordDigest = "record_digest" }
            }

            let id: String
            let fleet: Fleet?
            let canProve: Bool

            private enum Key: String, CodingKey {
                case id, fleet, module, scope, effect, revoke, revokePending = "revoke_pending"
            }

            init(from decoder: Decoder) throws {
                let row = try decoder.container(keyedBy: Key.self)
                id = try row.decode(String.self, forKey: .id)
                fleet = try? row.decode(Fleet.self, forKey: .fleet)
                canProve = !id.isEmpty && (try? row.decode(String.self, forKey: .module)) == ConnectionsWire.moduleID
                    && (try? row.decode(String.self, forKey: .scope)) == "action_rule"
                    && !row.contains(.effect) && !row.contains(.revoke) && !row.contains(.revokePending)
            }
        }

        private let grants: [Row]

        /// Find the id that `rules.add` would have returned. An ordinary local rule cannot prove that the signature was taken.
        func acceptedID(grantID: String, digest: String) -> String? {
            let matches = grants.filter { $0.fleet?.grantID == grantID }
            guard matches.count == 1, let row = matches.first, row.canProve,
                  row.fleet?.recordDigest == digest, grants.filter({ $0.id == row.id }).count == 1 else { return nil }
            return row.id
        }

        private struct All: Decodable {
            struct Module: Decodable {
                let module: String
                let status: String
                let incomplete: Bool?
                let grants: [Row]?
            }
            let modules: [Module]
        }

        private init(grants: [Row]) { self.grants = grants }

        /// The paired phone reads through Approvals; only Approvals and the local operator can call Plexus's `permissions.list`.
        static func inPermissionsList(_ body: Data) -> Self? {
            guard let all = try? JSONDecoder().decode(All.self, from: body) else { return nil }
            let modules = all.modules.filter { $0.module == ConnectionsWire.moduleID }
            guard modules.count == 1, let module = modules.first, module.status == "ok", module.incomplete != true,
                  let grants = module.grants else { return nil }
            return .init(grants: grants)
        }
    }
}
