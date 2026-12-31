import Foundation
import Observation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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
        try await readTestProgress { await client.reached.contains(.read(1)) }
        #expect(words(on: page).contains(ProjectFolderVisit.routeRoot) == !routeRoots.isEmpty)
        #expect(!words(on: page).contains("Approve…"))

        await client.release(.read(1))
        try await readTestProgress { model.folderApprovals?.page?.projects.count == 2 && model.packLine != nil }
        let paths = model.folderApprovals?.page?.projects.map { FolderMarkedText.plain($0.path.flatMap(\.parts)) }
        #expect(paths == [ProjectFolderVisit.path, ProjectFolderVisit.archive])
        let visible = words(on: page)
        #expect(visible.contains("Approve…"))
        #expect(visible.contains("Approved"))
        #expect(!visible.contains { $0.contains("/work/birch") || $0.contains("/work/fern") })
        let warning = try #require(visible.firstIndex { $0.hasPrefix("Approve only folders you trust.") })
        let archive = try #require(visible.firstIndex { $0.contains(ProjectFolderVisit.archive) })
        let kind = try #require(visible.firstIndex(of: "Kind"))
        let pack = try #require(visible.firstIndex(of: "Memory pack"))
        #expect(archive < warning && warning < kind && warning < pack)
        #expect(await client.frames.isEmpty)
    }

    @Test(arguments: ["empty", "duplicate", "malformedRoots", "foreignID", "badEnvelope"])
    func onlyAnExactReadableListingCanShowAnEmptyProject(_ answer: String) async throws {
        let id = ProjectFolderVisit.projectID
        let project: [String: Any] = ["projectId": id, "name": "Field Notes", "roots": [String](), "rootRecords": [[String: Any]]()]
        let wire: Data
        switch answer {
        case "empty": wire = try PretendFolders.list(projects: [project])
        case "duplicate": wire = try PretendFolders.list(projects: [project, project])
        case "malformedRoots": wire = try PretendFolders.list(projects: [project.merging(["roots": [3]]) { _, other in other }])
        case "foreignID": wire = try PretendFolders.list(projects: [PretendFolders.project("pj-birch")])
        default: wire = Data(#"{"projects":[]}"#.utf8)
        }
        let visit = try ProjectFolderVisit(inventory: wire)
        let page = visit.projectPage()
        defer { page.stop() }
        page.loadViewIfNeeded()
        visit.projectModel.setFoldersVisible(true)
        try await readTestProgress {
            guard await visit.client.reads == 1, let page = visit.projectModel.folderApprovals?.page else { return false }
            return page.nothing || page.notes.contains {
                let words = CauseText().string($0)
                return words.hasPrefix("Couldn’t read the folders on ") || words.contains("can’t be shown here")
            }
        }
        let visible = words(on: page)
        #expect(visible.contains("No folders.") == (answer == "empty"))
        #expect(visible.contains(ProjectFolderVisit.routeRoot) == (answer != "empty"))
        #expect(visible.contains("Try again") == (answer != "empty" && answer != "malformedRoots"))
        #expect(!visible.contains("Approve…"))
        #expect(await visit.client.frames.isEmpty)
    }

    @Test func theLiveRouterRegistersTheProjectAndHomeRevokesBeforePublishingHolderChanges() throws {
        // The suspension test exercises the visit callback. The production
        // host's Fed holder proof is checked without constructing a pairing.
        let root = TestFolders.repository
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
