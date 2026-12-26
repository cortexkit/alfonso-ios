import Foundation

enum CatalogComputerWire {
    static let verbatim: Set<String> = [
        FedOperation.catalogReviewPrepare.rawValue, FedOperation.catalogReviewGet.rawValue,
        FedOperation.catalogReviewSource.rawValue, FedOperation.catalogReviewCompare.rawValue,
        FedOperation.catalogReviewPickedGrants.rawValue,
        FedOperation.catalogReviewApplyChecked.rawValue, FedOperation.catalogReviewStatus.rawValue,
    ]

    static let moduleOverrides = [
        FedOperation.catalogInstalled.rawValue: "entorhinal",
        FedOperation.catalogInstalledWatch.rawValue: "entorhinal",
        FedOperation.catalogAutoUpdatesSet.rawValue: "entorhinal",
        FedOperation.projectKinds.rawValue: "entorhinal",
        FedOperation.projectGetDomain.rawValue: "entorhinal",
        FedOperation.projectSetDomain.rawValue: "entorhinal",
        FedOperation.projectApproveRootConfirmed.rawValue: "entorhinal",
        FedOperation.workspaceApproveRootConfirmed.rawValue: "entorhinal",
        FedOperation.projectSetPack.rawValue: "entorhinal",
        FedOperation.projectClearPack.rawValue: "entorhinal",
        FedOperation.projectPackChangePreview.rawValue: "entorhinal",
    ].merging(Dictionary(uniqueKeysWithValues: verbatim.map { ($0, "entorhinal") })) { existing, _ in existing }
    static let identityFree = Set(moduleOverrides.keys)

    struct InstalledNotice: Decodable, Equatable, Sendable {
        struct Cursor: Decodable, Equatable, Sendable {
            let incarnation: String
            let seq: UInt64
        }

        let kind: String
        let cursor: Cursor

        static func decode(_ body: Data) throws -> Self {
            let notice = try JSONDecoder().decode(Self.self, from: body)
            guard notice.kind == "resync", CatalogJSON.isNotBlank(notice.cursor.incarnation)
            else { throw ReadError.invalidNotice }
            return notice
        }
    }

    struct ProjectKinds: Decodable, Sendable {
        struct Kind: Decodable, Equatable, Sendable {
            let domain: String
            let title: String?
            let summary: String?
            let defaultPackName: String?

            private struct DefaultPack: Decodable { let name: String }
            private enum CodingKeys: String, CodingKey { case domain, title, summary, defaultPack }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                domain = try fields.decode(String.self, forKey: .domain)
                title = try fields.decodeIfPresent(String.self, forKey: .title)
                summary = try fields.decodeIfPresent(String.self, forKey: .summary)
                // A malformed default cannot qualify a pack, but does not hide the kind.
                let pack = try? fields.decode(DefaultPack.self, forKey: .defaultPack)
                defaultPackName = CatalogJSON.requiredString(pack?.name)
            }
        }

        let kinds: [Kind]
    }

    struct ProjectDomain: Decodable, Sendable {
        let projectId: String
        let domain: String?

        private enum CodingKeys: String, CodingKey { case projectId, domain }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            projectId = try fields.decode(String.self, forKey: .projectId)
            // A missing domain field is a malformed reply, not an explicit unset.
            domain = try fields.decode(String?.self, forKey: .domain)
            if let domain, !CatalogJSON.isNotBlank(domain) { throw ReadError.invalidProjectDomain }
        }
    }

    /// One change of the shared automatic package updates setting. The phone
    /// sends the registry and log position it displayed, so a change made
    /// elsewhere in the meantime, or a computer that now follows another
    /// registry, is refused (`setting_changed`) instead of overwritten. The
    /// request key lets the computer recognise this exact request if the
    /// transport delivers it again.
    struct AutoUpdatesWrite: Equatable, Sendable {
        let on: Bool
        let expectLogPosition: Int
        /// The shared registry the displayed setting came from, or nil when
        /// the computer reported it as standalone.
        let expectFleet: String?
        let requestKey: String

        var method: String { FedOperation.catalogAutoUpdatesSet.rawValue }

        /// `expect_fleet` is sent only for a setting that named a fleet; a
        /// standalone computer's setting is sent without it.
        var params: [String: any Sendable] {
            var params: [String: any Sendable] = ["on": on, "expect_log_position": expectLogPosition, "request_key": requestKey]
            if let expectFleet { params["expect_fleet"] = expectFleet }
            return params
        }

        /// A reply, whether received now or recovered after a disconnect, only
        /// proves this change if it reports the requested value in the same
        /// registry at a strictly newer log position.
        func checkedSetting(from body: Data) throws -> CatalogAutoUpdates {
            guard let object = try? JSONSerialization.jsonObject(with: body), let setting = CatalogAutoUpdates(object),
                  setting.fleet == expectFleet, setting.on == on, setting.logPosition > expectLogPosition
            else { throw ReadError.wrongAutoUpdatesReply }
            return setting
        }
    }

    enum ReadError: Error, Equatable {
        case invalidInstalledReply
        case invalidNotice
        case invalidProjectDomain
        case wrongProject
        case wrongAutoUpdatesReply
    }
}

extension ManagementClient {
    /// A failed lookup can still let an ordinary read try. It must not put a
    /// control on a review that promises a check the computer may not offer.
    func offersCatalogOperation(_ method: String) async -> Bool {
        if let live = self as? FedManagementClient {
            return await live.offersProfileOperation(method)
        }
        #if DEBUG || targetEnvironment(simulator)
        // Test computers have an explicit list of supported operations.
        return await isOperationAvailable(method)
        #else
        return false
        #endif
    }
}

struct CatalogComputerReader: Sendable {
    let management: any ManagementClient

    func installed() async throws -> CatalogInstalledAnswer {
        let request = Self.installedRequest()
        let data = try await management.call(method: request.method, params: request.params)
        return try CatalogInstalledAnswer.decode(data)
    }

    static func installedRequest() -> (method: String, params: [String: any Sendable]) {
        (FedOperation.catalogInstalled.rawValue, [:])
    }

    static func installedWatchRequest() -> (method: String, params: [String: any Sendable]) {
        (FedOperation.catalogInstalledWatch.rawValue, [:])
    }

    /// `dispatchAllowed` runs again just before the frame is written, so a
    /// change the phone noticed while the connection was being prepared can
    /// still stop the write.
    func setAutoUpdates(_ write: CatalogComputerWire.AutoUpdatesWrite,
                        dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ManagementTrackedReply {
        try await management.callTracked(method: write.method, params: write.params, dispatchAllowed: dispatchAllowed)
    }

    func projectKinds() async throws -> [CatalogComputerWire.ProjectKinds.Kind] {
        let data = try await management.call(method: FedOperation.projectKinds.rawValue, params: [:])
        return try JSONDecoder().decode(CatalogComputerWire.ProjectKinds.self, from: data).kinds
    }

    func projectDomain(_ projectID: String) async throws -> String? {
        let data = try await management.call(method: FedOperation.projectGetDomain.rawValue, params: ["project_id": projectID])
        let answer = try JSONDecoder().decode(CatalogComputerWire.ProjectDomain.self, from: data)
        guard answer.projectId.utf8.elementsEqual(projectID.utf8) else { throw CatalogComputerWire.ReadError.wrongProject }
        return answer.domain
    }

    func projectPack(_ projectID: String) async throws -> ConfigurationWire.ProjectPack {
        let answer = try await ConfigurationClient(management: management).projectPack(projectID)
        guard answer.projectID?.utf8.elementsEqual(projectID.utf8) == true else { throw CatalogComputerWire.ReadError.wrongProject }
        return answer
    }
}
