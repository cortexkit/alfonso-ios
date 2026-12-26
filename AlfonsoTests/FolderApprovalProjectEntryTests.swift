import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct FolderApprovalProjectEntryTests {
    @Test(arguments: [[ProjectFolderVisit.routeRoot], []])
    func confirmedInventoryReplacesRouteRootsInInventoryOrder(_ routeRoots: [String]) async throws {
        let visit = try ProjectFolderVisit()
        let page = visit.projectPage(roots: routeRoots)
        let model = visit.projectModel
        defer { page.stop() }

        let client = visit.client
        await client.hold(.read(1))
        defer { Task { await client.release(.read(1)) } }
        page.loadViewIfNeeded()
        model.setFoldersVisible(true)
        await client.waitFor(.read(1))
        #expect(words(on: page).filter { $0.hasPrefix("/") } == routeRoots)
        #expect(!words(on: page).contains("Approve…"))

        await client.release(.read(1))
        try await readTestProgress { model.folderApprovals?.state == .loaded && model.packLine != nil }
        let words = words(on: page)
        #expect(words.filter { $0.hasPrefix("/") } == [ProjectFolderVisit.path, ProjectFolderVisit.archive])
        #expect(words.contains("Approve…"))
        #expect(words.contains("Approved"))
        let warning = try #require(words.firstIndex(of: FolderApprovalLayout.warning))
        let archive = try #require(words.firstIndex(of: ProjectFolderVisit.archive))
        let kind = try #require(words.firstIndex(of: "Kind"))
        let pack = try #require(words.firstIndex(of: "Memory pack"))
        #expect(archive < warning && warning < kind && warning < pack)
        #expect(await client.frames.isEmpty)
    }

    @Test func emptyRouteShowsTheUnverifiedInventoryRootWithoutEchoingAnUnsafePath() async throws {
        let visit = try ProjectFolderVisit(inventory: ProjectFolderVisit.inventory(identity: "unknown", includeUnsafe: true))
        let page = visit.projectPage(roots: [])
        defer { page.stop() }
        page.loadViewIfNeeded()
        visit.projectModel.setFoldersVisible(true)
        try await readTestProgress { visit.projectModel.folderApprovals?.state == .loaded }
        let words = words(on: page)
        #expect(words.contains(ProjectFolderVisit.path))
        #expect(words.contains("Can’t verify this folder."))
        #expect(words.allSatisfy { !$0.contains("should not speak") })
        #expect(!words.contains("Approve…"))
        #expect(!words.contains("Approved"))
        #expect(!words.contains("No folders for this project."))
        #expect(await visit.client.frames.isEmpty)
    }

    @Test(arguments: ["empty", "duplicate", "malformedRoots", "foreignID", "badEnvelope"])
    func onlyAnExactReadableListingCanShowAnEmptyProject(_ answer: String) async throws {
        typealias Inventory = FolderApprovalInventoryFixtures
        let project = Inventory.project(id: ProjectFolderVisit.projectID, roots: [])
        let wire: Data
        switch answer {
        case "empty": wire = try Inventory.data(projects: [project])
        case "duplicate": wire = try Inventory.data(projects: [project, project])
        case "malformedRoots": wire = try Inventory.data(projects: [Inventory.project(id: ProjectFolderVisit.projectID, roots: [3])])
        case "foreignID": wire = try Inventory.data(projects: [Inventory.project(id: "unrelated", roots: [])])
        default: wire = Data(#"{"projects":[]}"#.utf8)
        }
        let visit = try ProjectFolderVisit(inventory: wire)
        let page = visit.projectPage()
        defer { page.stop() }
        page.loadViewIfNeeded()
        visit.projectModel.setFoldersVisible(true)
        try await readTestProgress {
            guard let state = visit.projectModel.folderApprovals?.state else { return false }
            return state == .loaded || state == .unreadable
        }
        let words = words(on: page)
        #expect(words.contains("No folders for this project.") == (answer == "empty"))
        #expect(words.contains(ProjectFolderVisit.routeRoot) == (answer != "empty"))
        #expect(words.contains("Try again") == (answer != "empty"))
        #expect(await visit.client.frames.isEmpty)
    }

    @Test(arguments: ["move", "project", "disappear"])
    func lateHolderArmsButAnIdentityChangeRevokesBeforeTheFinalFrame(_ change: String) async throws {
        let visit = try ProjectFolderVisit(holder: nil)
        let model = visit.projectModel
        defer { model.stop() }
        #expect(model.start(on: ProjectFolderVisit.key) == nil)
        model.setFoldersVisible(true)
        #expect(model.folderApprovals == nil)
        #expect(await visit.client.readCount == 0)
        visit.holder = .init()
        try await readTestProgress { model.folderApprovals?.state == .loaded }
        let folders = try #require(model.folderApprovals)
        let row = try #require(folders.scopedProjectRows?.first)
        let choice = try #require(folders.choice(for: row))
        let client = visit.client
        await client.hold(.frame(1))
        let tap = Task { await folders.approve(choice) }
        defer { Task { await client.release(.frame(1)) } }
        await client.waitFor(.frame(1))
        // The live host notifies the old visit before changing its holder inputs.
        model.projectHolderWillChange()
        #expect(!folders.isPresented)
        visit.holder = switch change {
        case "move": .init(key: "other-computer")
        case "project": .init(projectID: "unrelated")
        default: nil
        }
        await client.release(.frame(1))
        await tap.value
        #expect(await client.entered == ["approve_root_confirmed"])
        #expect(await client.frames.isEmpty)
        #expect(model.folderApprovals == nil)
        visit.holder = .init()
        try await readTestProgress { model.folderApprovals?.state == .loaded }
        #expect(model.folderApprovals !== folders)
    }

    @Test func theLiveRouterRegistersTheProjectAndHomeRevokesBeforePublishingHolderChanges() throws {
        // The suspension test exercises the visit callback. The production
        // host's Fed holder proof is checked without constructing a pairing.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let router = try String(contentsOf: root.appendingPathComponent("Alfonso/Navigation/RootRouter.swift"), encoding: .utf8)
        let home = try String(contentsOf: root.appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        func section(_ source: String, from start: String, to end: String) throws -> Substring {
            let first = try #require(source.range(of: start))
            let last = try #require(source[first.upperBound...].range(of: end))
            return source[first.lowerBound..<last.lowerBound]
        }
        func requireOrder(_ source: Substring, _ fragments: [String]) throws {
            var remaining = source
            for fragment in fragments {
                let match = try #require(remaining.range(of: fragment), "Missing or out of order: \(fragment)")
                remaining = remaining[match.upperBound...]
            }
        }
        let factory = try section(router, from: "private func makeCatalogProjectPage(", to: "private func makeConnectionsPage(")
        try requireOrder(factory, ["let model = CatalogProjectModel(", "coordinator?.observeProjectHolder(of: agent, visit: model)",
                                   "return CatalogProjectPage(route: route, model: model,"])
        let replace = try section(router, from: "func replaceHome()", to: "private func installHome(")
        try requireOrder(replace, ["stopHome()", "installHome(restoring: routes)"])
        let stop = try section(router, from: "private func stopHome()", to: "private func followProfileComputers()")
        #expect(stop.contains("closeFolderVisits()"))
        let visits = try section(router, from: "private func closeFolderVisits()", to: "func navigationController(")
        #expect(visits.contains("for case let page as CatalogProjectPage in navigation.viewControllers { page.stop() }"))

        let restore = try section(home, from: "if firstAttach, let rows = loader.restore()", to: "computersList.update(")
        try requireOrder(restore, ["revokeChangedProjectHolders(in: rows, holders: loader.holders, fresh: loader.staleSources.isEmpty)",
                                   "latestRows = rows", "holders = loader.holders", "fleetStaleSources = loader.staleSources"])
        let adopt = try section(home, from: "private func adoptFleetRouting(", to: "private func drawFleetRows(")
        try requireOrder(adopt, ["let nowHolders = loader.holders",
                                 "revokeChangedProjectHolders(in: rows, holders: nowHolders, fresh: loader.staleSources.isEmpty)",
                                 "fleetStaleSources = loader.staleSources", "latestRows = rows", "holders = nowHolders",
                                 "publishPermissionsFleet()"])
        let poll = try section(home, from: "private func refreshFleetStatus()", to: "private func updateNotificationPictures()")
        try requireOrder(poll, ["updateFleetStaleness()", "publishPermissionsFleet()", "private func updateFleetStaleness()",
                                "var stale = loader.staleSources",
                                "if holders != loader.holders { stale.insert(.location) }",
                                "revokeChangedProjectHolders(in: latestRows, holders: holders, fresh: stale.isEmpty)",
                                "fleetStaleSources = stale"])
        let observers = try section(home, from: "func observeProjectHolder(of", to: "func configurationTarget(for")
        try requireOrder(observers, ["projectVisits.setObject(agentID as NSString, forKey: visit)",
                                     "let wasFresh = fleetStaleSources.isEmpty", "guard fresh, let index = holders[agent]",
                                     "let client = computers[index] as? FedManagementClient, let key = client.computerID",
                                     "rows.first(where: { $0.id == agent })?.agent.project?.id",
                                     "ProjectHolderIdentity(computer: Data(key.utf8), client: ObjectIdentifier(client), project: Data(project.utf8))",
                                     "for case let visit as CatalogProjectModel in projectVisits.keyEnumerator()",
                                     "if identity(agent, in: latestRows, holders: holders, fresh: wasFresh)",
                                     "!= identity(agent, in: rows, holders: nextHolders, fresh: fresh) {",
                                     "visit.projectHolderWillChange()"])
        #expect(!observers.contains("await") && !observers.contains("Task {"))
    }

    private func words(on page: CatalogProjectPage) -> [String] {
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        return page.render(width: 350, category: .large).flatMap { views($0.make()) }.compactMap {
            ($0 as? UILabel)?.text ?? $0.accessibilityLabel
        }
    }
}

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
