import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Observable
final class ProjectFolderVisit {
    typealias Inventory = FolderApprovalInventoryFixtures
    nonisolated static let routeRoot = "/Old/Field Notes"
    static let path = "/Users/lee/Writing/Field Notes"
    static let archive = "/Volumes/Archive/Field Notes"
    static let key = FolderApprovalScenario.key
    static let account = FolderApprovalScenario.account
    static let projectID = "pj-one"
    static let agentID = "fonso"

    @MainActor struct Holder {
        var key = ProjectFolderVisit.key
        var projectID = ProjectFolderVisit.projectID
    }

    var holder: Holder?
    var name = "Studio"
    let client: FolderApprovalDispatchClient
    let peer: ProjectFolderPeer
    let store = CatalogReviewStore()
    let coordinator: FolderApprovalCoordinator
    @ObservationIgnored lazy var projectModel = makeProjectModel()

    init(inventory: Data? = nil, holder: Holder? = .init()) throws {
        client = try FolderApprovalDispatchClient(inventory: inventory ?? Self.inventory())
        peer = ProjectFolderPeer(folders: client, projectID: Self.projectID)
        self.holder = holder
        coordinator = FolderApprovalCoordinator(resolveBinding: store.binding)
        store.setLiveBindings(accountID: Self.account, computers: [.init(publicKey: Self.key, client: peer)])
    }

    static func inventory(approved: Bool = false, identity: String = "bound", includeUnsafe: Bool = false,
                          replacement: Bool = false) throws -> Data {
        let unsafe = "/should not speak\u{202e}"
        var roots = [path]
        var records = [Inventory.record(root: path, identity: identity,
                                        epoch: replacement ? FolderApprovalScenario.newEpoch : Inventory.epoch,
                                        state: approved ? "approved" : "unapproved")]
        if includeUnsafe {
            roots.append(unsafe)
            records.append(Inventory.record(root: unsafe))
        } else if identity == "bound" {
            roots.append(archive)
            records.append(Inventory.record(root: archive, state: "approved"))
        }
        let project = Inventory.project(id: projectID, roots: roots, records: records)
        let outside = Inventory.project(id: "other", roots: ["/not-this-project"], records: replacement ? [] : nil)
        return try Inventory.data(projects: [outside, project], workspaces: [Inventory.workspace()])
    }

    func makeProjectModel() -> CatalogProjectModel {
        CatalogProjectModel(projectID: Self.projectID, owner: { [weak self] in
            guard let self, let holder, holder.key == Self.key,
                  holder.projectID.utf8.elementsEqual(Self.projectID.utf8) else { return nil }
            return .init(publicKey: Self.key, client: peer)
        }, writeLiveness: { [weak self] computer in
            guard let binding = self?.store.binding(accountID: Self.account, computerKey: computer.publicKey),
                  binding.client === computer.client else { return nil }
            return { binding.isLive }
        }, makeFolderModel: { [weak self] _ in
            self?.makeFolders(scope: .project(fonsoID: Data(Self.agentID.utf8), projectID: Data(Self.projectID.utf8)))
        })
    }

    func makeFolders(scope: FolderApprovalScope = .computer) -> FolderApprovalModel? {
        guard let binding = store.binding(accountID: Self.account, computerKey: Self.key) else { return nil }
        let client = client
        return FolderApprovalModel(binding: binding, coordinator: coordinator, computerLabel: name, scope: scope,
            offerCheck: { _, operation in await client.offer(operation) }, sessionSerial: { client.session.current })
    }

    func projectPage(model: CatalogProjectModel? = nil, roots: [String] = [ProjectFolderVisit.routeRoot],
                     ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
                     onBack: @escaping () -> Void = {}) -> CatalogProjectPage {
        CatalogProjectPage(route: .init(computerKey: Self.key, agentID: Self.agentID, projectID: Self.projectID,
                                       name: "Field Notes", roots: roots, members: []),
            model: model ?? projectModel, computerName: { [weak self] in self?.name }, creature: { _ in nil },
            openAlfonso: { _ in }, ownerCheck: ownerCheck, onBack: onBack)
    }
}
