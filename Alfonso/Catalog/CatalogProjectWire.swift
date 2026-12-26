import Foundation

struct CatalogProjectWire: Sendable {
    let management: any ManagementClient

    struct Package: Decodable, Equatable, Sendable {
        let name: String
        let version: String

        init(name: String, version: String) throws {
            guard CatalogJSON.isNotBlank(name), CatalogJSON.isNotBlank(version) else {
                throw ReplyError.invalidPackage
            }
            self.name = name
            self.version = version
        }

        private enum CodingKeys: String, CodingKey { case name, version }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.version.utf8.elementsEqual(rhs.version.utf8)
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(name: fields.decode(String.self, forKey: .name),
                          version: fields.decode(String.self, forKey: .version))
        }
    }

    struct CurrentAssignment: Equatable, Sendable {
        let projectID: String
        let explicitPack: Package?
    }

    enum Change: Equatable, Sendable {
        case setDomain(String?)
        case setPack(Package)
        case clearPack

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.setDomain(nil), .setDomain(nil)), (.clearPack, .clearPack): true
            case let (.setDomain(a?), .setDomain(b?)): a.utf8.elementsEqual(b.utf8)
            case let (.setPack(a), .setPack(b)): a == b
            default: false
            }
        }
    }

    enum ReplyError: Error, Equatable {
        case invalidPackage
        case wrongProject
        case wrongCurrentPack
        case wrongTargetPack
        case invalidCount
        case wrongReceipt
    }

    struct Preview: Equatable, Sendable {
        enum Count: Equatable, Sendable {
            case affected(Int)
            case unavailable(reason: String)
        }

        struct ChosenDefault: Equatable, Sendable {
            enum Source: String, Decodable, Sendable {
                case domainDefault = "domain_default"
                case bundledDefault = "bundled_default"
            }

            let package: Package
            let selectedBy: Source
        }

        struct DefaultSelection: Decodable, Equatable, Sendable {
            let state: String
            let name: String?
            let version: String?
            let selectedBy: String?

            var chosen: ChosenDefault? {
                guard state == "chosen", let name, let version, let selectedBy,
                      let source = ChosenDefault.Source(rawValue: selectedBy),
                      let package = try? Package(name: name, version: version) else { return nil }
                return ChosenDefault(package: package, selectedBy: source)
            }
        }

        let current: CurrentAssignment
        let proposed: Package?
        let defaultSelection: DefaultSelection?
        let count: Count

        var chosenDefault: ChosenDefault? { defaultSelection?.chosen }

        var replacement: Package? { proposed ?? chosenDefault?.package }
    }

    /// Only for a project following its kind's default. An explicit assignment
    /// survives a kind change and does not need a default lookup.
    enum KindEffect: Equatable, Sendable {
        case uses(Preview.ChosenDefault, affected: Int)
        case stopsSaving
        case unknown

        init(_ preview: Preview) {
            guard case .affected(let count) = preview.count else { self = .unknown; return }
            if let chosen = preview.chosenDefault { self = .uses(chosen, affected: count) }
            else if let state = preview.defaultSelection?.state, state == "unresolved" || state == "conflict" {
                self = .stopsSaving
            } else { self = .unknown }
        }
    }

    struct PreviewRequest: Sendable {
        let method = FedOperation.projectPackChangePreview.rawValue
        let projectID: String
        let current: Package?
        private let change: Change

        init(projectID: String, current: Package?, proposed: Package?) {
            self.projectID = projectID
            self.current = current
            change = proposed.map(Change.setPack) ?? .clearPack
        }

        init(projectID: String, kind: String?) {
            self.projectID = projectID
            current = nil
            change = .setDomain(kind)
        }

        var params: [String: any Sendable] {
            var params: [String: any Sendable] = ["project_id": projectID]
            switch change {
            case .setDomain(let domain):
                // Omitting domain previews a pack clear under the *current* kind.
                params["domain"] = domain.map { $0 as any Sendable } ?? NSNull()
            case .setPack(let proposed):
                params["name"] = proposed.name
                params["version"] = proposed.version
            case .clearPack: break
            }
            return params
        }

        func checkedPreview(from body: Data) throws -> Preview {
            let reply = try JSONDecoder().decode(PreviewReply.self, from: body)
            guard CatalogJSON.isNotBlank(reply.projectId), reply.projectId.utf8.elementsEqual(projectID.utf8) else {
                throw ReplyError.wrongProject
            }
            guard reply.currentPack == current else { throw ReplyError.wrongCurrentPack }
            let proposed: Package? = if case .setPack(let pack) = change { pack } else { nil }
            guard reply.targetPack == proposed else { throw ReplyError.wrongTargetPack }
            return Preview(current: .init(projectID: projectID, explicitPack: current), proposed: proposed,
                           defaultSelection: reply.defaultSelection, count: reply.count)
        }
    }

    struct Receipt: Equatable, Sendable {
        let projectID: String
        let change: Change
        let noop: Bool

        fileprivate init(projectID: String, change: Change, noop: Bool) {
            self.projectID = projectID
            self.change = change
            self.noop = noop
        }
    }

    struct Write: Sendable {
        let projectID: String
        let change: Change
        let requestKey: String

        var method: String {
            switch change {
            case .setDomain: FedOperation.projectSetDomain.rawValue
            case .setPack: FedOperation.projectSetPack.rawValue
            case .clearPack: FedOperation.projectClearPack.rawValue
            }
        }

        var params: [String: any Sendable] {
            var params: [String: any Sendable] = ["project_id": projectID, "request_key": requestKey]
            switch change {
            case .setDomain(let domain):
                params["domain"] = domain.map { $0 as any Sendable } ?? NSNull()
            case .setPack(let pack):
                params["name"] = pack.name
                params["version"] = pack.version
            case .clearPack:
                break
            }
            return params
        }

        /// Accepts the body from either the tracked reply or settled-outcome readback.
        func checkedReceipt(from body: Data) throws -> Receipt {
            let reply = try JSONDecoder().decode(ReceiptReply.self, from: body)
            guard CatalogJSON.isNotBlank(reply.projectID), reply.projectID.utf8.elementsEqual(projectID.utf8) else {
                throw ReplyError.wrongProject
            }
            switch change {
            case .setDomain:
                guard reply.hasDomain, change == .setDomain(reply.domain), reply.domain.map(CatalogJSON.isNotBlank) != false else {
                    throw ReplyError.wrongReceipt
                }
            case .setPack(let pack):
                guard reply.state == "set", reply.pack == pack else { throw ReplyError.wrongReceipt }
            case .clearPack:
                guard reply.state == "unset", reply.pack == nil else { throw ReplyError.wrongReceipt }
            }
            return Receipt(projectID: projectID, change: change, noop: reply.noop)
        }
    }

    func preview(projectID: String, current: Package?, proposed: Package?) async throws -> Preview {
        let request = PreviewRequest(projectID: projectID, current: current, proposed: proposed)
        let body = try await management.call(method: request.method, params: request.params)
        return try request.checkedPreview(from: body)
    }

    func previewKind(projectID: String, kind: String?) async throws -> KindEffect {
        let request = PreviewRequest(projectID: projectID, kind: kind)
        do {
            let body = try await management.call(method: request.method, params: request.params)
            return try KindEffect(request.checkedPreview(from: body))
        } catch where error.managementCode == "invalid_params" {
            // Older computers reject the proposed kind. Never retry without it.
            return .unknown
        }
    }

    func confirm(_ write: Write, dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ManagementTrackedReply {
        try await management.callTracked(method: write.method, params: write.params, dispatchAllowed: dispatchAllowed)
    }
}

private extension CatalogProjectWire {
    struct PreviewReply: Decodable {
        let projectId: String
        let currentPack: Package?
        let targetPack: Package?
        let defaultSelection: Preview.DefaultSelection?
        let count: Preview.Count

        private struct Unavailable: Decodable { let reason: String }

        private enum CodingKeys: String, CodingKey {
            case projectId, currentPack, targetPack, affected, countUnavailable, `default`
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            projectId = try fields.decode(String.self, forKey: .projectId)
            // Both pack fields must be present: only null represents an unset choice.
            currentPack = try fields.decode(Package?.self, forKey: .currentPack)
            targetPack = try fields.decode(Package?.self, forKey: .targetPack)
            defaultSelection = try fields.decodeIfPresent(Preview.DefaultSelection.self, forKey: .default)
            let affected = try fields.decodeIfPresent(Int.self, forKey: .affected)
            let unavailable = try fields.decodeIfPresent(Unavailable.self, forKey: .countUnavailable)
            switch (affected, unavailable) {
            case (let affected?, nil) where affected >= 0:
                count = .affected(affected)
            case (nil, let unavailable?) where CatalogJSON.isNotBlank(unavailable.reason):
                count = .unavailable(reason: unavailable.reason)
            default:
                throw ReplyError.invalidCount
            }
        }
    }

    struct ReceiptReply: Decodable {
        let projectID: String
        let noop: Bool
        let hasDomain: Bool
        let domain: String?
        let pack: Package?
        let state: String?

        private enum CodingKeys: String, CodingKey {
            case projectID = "projectId"
            case noop, domain, pack, state
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            projectID = try fields.decode(String.self, forKey: .projectID)
            noop = try fields.decode(Bool.self, forKey: .noop)
            hasDomain = fields.contains(.domain)
            domain = try fields.decodeIfPresent(String.self, forKey: .domain)
            pack = try fields.decodeIfPresent(Package.self, forKey: .pack)
            state = try fields.decodeIfPresent(String.self, forKey: .state)
        }
    }
}
