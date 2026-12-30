import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Observable
final class ProjectFolderVisit {
    nonisolated static let routeRoot = "/Old/Field Notes"
    static let path = "/work/Field Notes"
    static let archive = "/Volumes/Archive/Field Notes"
    static let key = PretendFolders.key
    static let account = PretendFolders.account
    static let projectID = "pj-one"
    static let agentID = "fonso"

    @MainActor struct Holder {
        var key = ProjectFolderVisit.key
        var projectID = ProjectFolderVisit.projectID
    }

    var holder: Holder?
    var name = "Studio"
    let client: PretendFolders
    let peer: ProjectFolderPeer
    let store = CatalogReviewStore()
    let driver: FolderDriver
    @ObservationIgnored lazy var projectModel = makeProjectModel()

    init(inventory: Data? = nil, holder: Holder? = .init()) throws {
        client = try PretendFolders(inventory ?? Self.inventory())
        peer = ProjectFolderPeer(folders: client, projectID: Self.projectID)
        self.holder = holder
        driver = FolderDriver(languages: ["en"])
        store.setLiveBindings(accountID: Self.account, computers: [.init(publicKey: Self.key, client: peer)])
        driver.know([.init(key: Self.key, name: name, client: client)])
    }

    static func inventory(approved: Bool = false) throws -> Data {
        var project = PretendFolders.project(projectID, name: "Field Notes", root: path, state: approved ? "approved" : "unapproved")
        let archive = PretendFolders.project(projectID, name: "Field Notes", root: Self.archive, state: "approved")
        let first = try #require(project["rootRecords"] as? [[String: Any]])
        let second = try #require(archive["rootRecords"] as? [[String: Any]])
        project["roots"] = [path, Self.archive]
        project["rootRecords"] = first + second
        let outside = PretendFolders.project("pj-birch", name: "Birch", root: "/work/birch")
        return try PretendFolders.list(projects: [outside, project], workspaces: [PretendFolders.workspace()])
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
        }, folderDriver: { [weak self] _ in
            self?.driver
        }, markFolderPath: { [weak self] in self?.driver.path($0) ?? [] })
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
