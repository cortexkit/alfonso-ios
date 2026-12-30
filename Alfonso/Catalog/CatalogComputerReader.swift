import Foundation

enum CatalogComputerWire {
    /// The rules that all Alfonso apps share read these answers themselves, by the names that the computer gives its keys.
    static let verbatim: Set<String> = [
        FedOperation.catalogInstalled.rawValue, FedOperation.catalogInstalledWatch.rawValue, FedOperation.catalogAutoUpdatesSet.rawValue,
        FedOperation.catalogReviewPrepare.rawValue, FedOperation.catalogReviewGet.rawValue,
        FedOperation.catalogReviewSource.rawValue, FedOperation.catalogReviewCompare.rawValue,
        FedOperation.catalogReviewPickedGrants.rawValue,
        FedOperation.catalogReviewApplyChecked.rawValue, FedOperation.catalogReviewStatus.rawValue,
    ]

    static let moduleOverrides = [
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

    enum ReadError: Error, Equatable {
        case invalidInstalledReply
        case invalidProjectDomain
        case wrongProject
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
        try CatalogInstalledAnswer.decode(await management.call(method: FedOperation.catalogInstalled.rawValue, params: [:]))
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
