import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct CatalogProjectPageTests {
    @Test(arguments: ["empty", "defaults-only", "installed-only", "both", "with-display-text"])
    func replaysRecordedKindsWithoutUsingDefaultPacks(_ sample: String) async throws {
        let client = ProjectReadProbe([
            .projectKinds: try CatalogComputerSamples.projectReply(sample, method: .projectKinds),
            .projectGetDomain: try CatalogComputerSamples.projectReply("show-set", method: .projectGetDomain),
            .projectGetPack: pack(project: "served-project", fields: ["state": "unset"]),
            .catalogInstalled: installed([]),
        ])
        let model = await read(client, project: "served-project")
        #expect(model.kindLine == (sample == "with-display-text" ? "Software engineering" : "@cortexkit/domain-software"))
        #expect(model.packLine == .init(status: .unset))
        let calls = await client.requests
        #expect(calls.count == 4)
        #expect(calls[.projectKinds] == [.init(keys: [], projectID: nil)])
        #expect(calls[.catalogInstalled] == [.init(keys: [], projectID: nil)])
        #expect(calls[.projectGetDomain] == [.init(keys: ["project_id"], projectID: "served-project")])
        #expect(calls[.projectGetPack] == [.init(keys: ["project_id"], projectID: "served-project")])
    }

    @Test func replaysRecordedNullDomain() async throws {
        let client = ProjectReadProbe([
            .projectGetDomain: try CatalogComputerSamples.projectReply("show-unset", method: .projectGetDomain),
            .projectGetPack: pack(project: "served-project"),
        ])
        let model = await read(client, project: "served-project")
        #expect(model.kindLine == "Not set")
        #expect(model.packLine?.name == "@example/project-memory")
    }

    @Test func replaysCutoverPackRowsWithoutGuessingLocalAvailability() async throws {
        let rows = try CatalogComputerSamples.records("memory-pack-v1.6", "cutover")
            .filter { $0["op"] as? String == "project.get_pack" }
        try #require(rows.count == 4)
        let statuses: [CatalogProjectModel.Pack.Status?] = [.notLocal, .notLocal, nil, .notLocal]
        for (row, status) in zip(rows, statuses) {
            let reply = try JSONSerialization.data(withJSONObject: try #require(row["reply"]))
            let model = await read(ProjectReadProbe([.projectGetPack: reply]), project: "pj-legacy-memory")
            #expect(model.packLine == .init(name: "@example/project-memory", version: "1.0.0", status: status))
        }
    }

    @Test func firstMatchingPackRuleKeepsExactNameAndVersion() async {
        let cases: [([String: Any], CatalogProjectModel.Pack.Status, String)] = [
            (["local": true, "status": NSNull()], .unknown, "Status unknown"),
            (["local": true], .unknown, "Status unknown"),
            (["local": true, "status": ["state": "unrecognised", "blocked": false]], .unknown, "Status unknown"),
            (["local": false, "status": ["state": "available", "blocked": true]], .unavailable, "Unavailable on Desk"),
            (["local": false, "status": NSNull()], .notLocal, "Not on Desk"),
        ]
        for (fields, expected, label) in cases {
            let model = await read(ProjectReadProbe([.projectGetPack: pack(fields: fields)]))
            #expect(model.packLine == .init(name: "@example/project-memory", version: "1.0.0", status: expected))
            let route = CatalogProjectRoute(computerKey: "paired-owner", agentID: "head", projectID: "project", name: "Reef",
                                            roots: [], members: [])
            let page = CatalogProjectPage(route: route, model: model, computerName: "Desk", creature: { _ in nil },
                                          openAlfonso: { _ in }, onBack: {})
            let views = page.render(width: 350, category: .large).flatMap { projectViews($0.make()) }
            let words = views.compactMap { ($0 as? UILabel)?.text }
            #expect(words.contains(label))
        }
        let unset = await read(ProjectReadProbe([.projectGetPack: pack(fields: ["state": "unset", "local": false,
                                                                              "status": ["blocked": true]])]))
        #expect(unset.packLine == .init(status: .unset))
    }

    @Test func aFailedDomainReadDiffersFromFailedKindsAndNeitherHidesThePack() async {
        let domain = catalogData(["result": ["project_id": "project", "domain": "@example/engineering"]])
        let kinds = catalogData(["result": ["kinds": [["domain": "@example/engineering", "title": "Engineering"]]]])

        let noKinds = await read(ProjectReadProbe([.projectGetDomain: domain, .projectGetPack: pack()]))
        #expect(noKinds.kindLine == "@example/engineering")
        #expect(noKinds.packLine?.name == "@example/project-memory")
        let noDomain = await read(ProjectReadProbe([.projectKinds: kinds, .projectGetPack: pack()]))
        #expect(noDomain.kindLine == "Couldn't read the kind")
        #expect(noDomain.packLine?.name == "@example/project-memory")
        let noPack = await read(ProjectReadProbe([.projectGetDomain: domain, .projectKinds: kinds]))
        #expect(noPack.kindLine == "Engineering")
        #expect(noPack.packLine == .init(status: .unreadable))

        let mismatched = await read(ProjectReadProbe([
            .projectGetDomain: catalogData(["result": ["project_id": "other", "domain": "@example/engineering"]]),
            .projectGetPack: pack(project: "other"),
        ]))
        #expect(mismatched.kindLine == "Couldn't read the kind")
        #expect(mismatched.packLine == .init(status: .unreadable))
    }

    @Test func theProjectAndKindMustMatchTheRecordedBytes() async {
        let project = "caf\u{e9}"
        let other = "cafe\u{301}"
        let model = await read(ProjectReadProbe([
            .projectGetDomain: catalogData(["result": ["project_id": other, "domain": "@example/software"]]),
            .projectGetPack: pack(project: other),
        ]), project: project)
        #expect(model.kindLine == "Couldn't read the kind")
        #expect(model.packLine == .init(status: .unreadable))
        let titled = await read(ProjectReadProbe([
            .projectGetDomain: catalogData(["result": ["project_id": project, "domain": project]]),
            .projectKinds: catalogData(["result": ["kinds": [["domain": other, "title": "Wrong kind"]]]]),
        ]), project: project)
        #expect(titled.kindLine == project)
    }

    @Test func onlyThePagesExactInstalledReadCanSupplyThePackTitleAndSeal() async throws {
        let rows: [[String: Any]] = [
            ["kind": "persona", "name": "@example/project-memory", "version": "1.0.0", "title": "Wrong kind",
             "publisher": ["first_party": true]],
            ["kind": "memory-profile", "name": "@example/project-memory", "version": "2.0.0", "title": "Newer pack",
             "publisher": ["first_party": true]],
        ]
        let earlier = await read(ProjectReadProbe([
            .projectGetPack: pack(), .catalogInstalled: installed(rows),
        ]))
        #expect(earlier.packLine?.installed == nil)
        let exact = await read(ProjectReadProbe([
            .projectGetPack: pack(), .catalogInstalled: installed(rows + [[
                "kind": "memory-profile", "name": "@example/project-memory", "version": "1.0.0", "title": "Original pack",
                "publisher": ["first_party": true, "scope": "@example"],
            ]]),
        ]))
        #expect(exact.packLine?.installed?.isCertified == true)
        let route = CatalogProjectRoute(computerKey: "paired-owner", agentID: "head", projectID: "project", name: "Reef",
            roots: ["/projects/reef", "/projects/reef-notes"], members: [
                .init(id: "head", name: "Reef head", detail: "Head"), .init(id: "hire", name: "Reef hire"),
            ])
        let page = CatalogProjectPage(route: route, model: exact, computerName: "Desk", creature: { _ in nil },
                                      openAlfonso: { _ in }, onBack: {})
        for width in [CGFloat(280), 390, 790] {
            let rows = page.render(width: width, category: .accessibilityExtraExtraExtraLarge).map { $0.make() }
            // A long path carries invisible marks where its lines may break.
            let words = rows.flatMap(projectViews).compactMap { ($0 as? UILabel)?.text ?? $0.accessibilityLabel }
                .map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0 != "\u{2060}" && $0 != "\u{200B}" })) }
            for expected in ["Desk", "/projects/reef", "/projects/reef-notes", "Original pack · @example",
                             "@example/project-memory", "Version 1.0.0", "Verified first-party version", "Reef head", "Reef hire"] {
                #expect(words.contains(expected), "missing \(expected) at width \(width)")
            }
            #expect(!words.contains("Newer pack") && !words.contains("Wrong kind"))
            let head = try #require(words.firstIndex(of: "Reef head"))
            let hire = try #require(words.firstIndex(of: "Reef hire"))
            #expect(head < hire)
        }
    }

    @Test(arguments: [false, true])
    func losingOrReplacingThePairedOwnerCancelsAndClearsAnOutstandingRead(_ replacement: Bool) async throws {
        let client = ProjectReadProbe([
            .projectGetDomain: catalogData(["result": ["project_id": "project", "domain": "Engineering"]]),
            .projectGetPack: pack(),
        ], holdsPack: true)
        let other = ProjectReadProbe([.projectGetPack: pack()])
        let binding = ProjectBinding(.init(publicKey: "paired-owner", client: client))
        let model = CatalogProjectModel(projectID: "project", owner: { binding.owner }, markFolderPath: FolderPathMarks.steps)
        let task = try #require(model.start(on: "paired-owner"))
        defer { Task { await client.releasePack() } }
        try #require(await WatchTestSupport.eventually {
            let packIsHeld = await client.packIsHeld
            return packIsHeld && model.kindLine == "Engineering"
        })
        binding.owner = replacement ? .init(publicKey: "paired-owner", client: other) : nil
        try #require(await WatchTestSupport.eventually { task.isCancelled && model.kindLine == nil })
        await client.releasePack()
        await task.value
        #expect(model.packLine == nil && model.kindLine == nil)
        #expect(await other.requests.isEmpty)
    }

    @Test func anOpenProjectRelabelsWithoutReadingFromAnotherComputer() async throws {
        let names = ProjectComputerNames()
        let client = ProjectReadProbe([.projectGetPack: pack()])
        let model = CatalogProjectModel(projectID: "project", owner: { .init(publicKey: "paired-owner", client: client) }, markFolderPath: FolderPathMarks.steps)
        let route = CatalogProjectRoute(computerKey: "paired-owner", agentID: "head", projectID: "project", name: "Reef",
                                        roots: ["/projects/reef"], members: [])
        let page = CatalogProjectPage(route: route, model: model, computerName: {
            route.computerKey.flatMap { ComputerDisplayNames(names: names.paired,
                machineIDs: ["paired-owner": "01020304aaaa", "other": "05060708bbbb"]).label(for: $0) }
        }, creature: { _ in nil }, openAlfonso: { _ in }, onBack: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: .light, make: { page }) { window, opened in
            @MainActor func words() -> [String] {
                window.layoutIfNeeded()
                return projectViews(opened.view).compactMap { ($0 as? UILabel)?.text ?? $0.accessibilityLabel }
            }
            try #require(await WatchTestSupport.eventually {
                let reads = await client.requests.count
                return reads == 4 && words().contains("Studio · 01020304") && model.packLine != nil
            })
            let requests = await client.requests
            names.paired["paired-owner"] = "Workbench"
            try #require(await WatchTestSupport.eventually { words().contains("Workbench") })
            #expect(!words().contains("Studio · 01020304"))
            #expect(words().contains("/projects/reef"))
            #expect(await client.requests == requests)
        }
    }

    @Test func eachHolderChangeRegistersOnlyOneFurtherOwnerCheck() async throws {
        let binding = ProjectBinding(nil)
        var checks = 0
        let model = CatalogProjectModel(projectID: "project", owner: {
            checks += 1
            return binding.owner
        }, markFolderPath: FolderPathMarks.steps)
        defer { model.stop() }
        #expect(model.start(on: "paired-owner") == nil)
        #expect(checks == 1)
        let other = ProjectReadProbe([:])
        for i in 1...4 {
            // Either the explicit callback or the owner observation can run
            // first. The next change should still have only one observer.
            model.projectHolderWillChange()
            binding.owner = i.isMultiple(of: 2) ? nil : .init(publicKey: "other", client: other)
            try await readTestProgress { checks > i }
            await WatchTestSupport.settle()
            #expect(checks == i + 1)
        }
        #expect(await other.requests.isEmpty)
    }

    @Test func aProjectOpenedWhileHomeIsReloadingReadsOnlyAfterItsHolderReturns() async throws {
        let client = ProjectReadProbe([
            .projectGetDomain: catalogData(["result": ["project_id": "project", "domain": "Engineering"]]),
            .projectGetPack: pack(),
        ])
        let binding = ProjectBinding(nil)
        let model = CatalogProjectModel(projectID: "project", owner: { binding.owner }, markFolderPath: FolderPathMarks.steps)
        defer { model.stop() }
        #expect(model.start(on: "paired-owner") == nil)
        let other = ProjectReadProbe([.projectGetPack: pack()])
        binding.owner = .init(publicKey: "other", client: other)
        await WatchTestSupport.settle()
        #expect(await other.requests.isEmpty)
        #expect(await client.requests.isEmpty)
        for expectedReads in 1...2 {
            binding.owner = .init(publicKey: "paired-owner", client: client)
            try #require(await WatchTestSupport.eventually {
                model.kindLine == "Engineering" && model.packLine?.name == "@example/project-memory"
            })
            #expect(await client.requests[.projectGetPack]?.count == expectedReads)
            binding.owner = nil
            try #require(await WatchTestSupport.eventually { model.kindLine == nil && model.packLine == nil })
        }
        model.stop()
        binding.owner = .init(publicKey: "paired-owner", client: client)
        await WatchTestSupport.settle()
        #expect(await client.requests[.projectGetPack]?.count == 2)
        #expect(await other.requests.isEmpty)
    }

    @Test func noReadStartsForAnUnknownOrDifferentPairedKey() async {
        let client = ProjectReadProbe([.projectGetPack: pack()])
        let unknown = CatalogProjectModel(projectID: "project", owner: { nil }, markFolderPath: FolderPathMarks.steps)
        let different = CatalogProjectModel(projectID: "project", owner: { .init(publicKey: "other", client: client) }, markFolderPath: FolderPathMarks.steps)
        #expect(unknown.start(on: "paired-owner") == nil)
        #expect(different.start(on: "paired-owner") == nil)
        #expect(await client.requests.isEmpty)
    }

    private func read(_ client: ProjectReadProbe, project: String = "project") async -> CatalogProjectModel {
        let model = CatalogProjectModel(projectID: project, owner: { .init(publicKey: "paired-owner", client: client) }, markFolderPath: FolderPathMarks.steps)
        await model.start(on: "paired-owner")?.value
        return model
    }

    private func installed(_ rows: [[String: Any]]) -> Data {
        catalogData(["result": ["packages": rows]])
    }

    private func pack(project: String = "project", fields: [String: Any] = [:]) -> Data {
        let body: [String: Any] = ["project_id": project, "state": "set", "pack": ["name": "@example/project-memory", "version": "1.0.0"]]
        return catalogData(["result": body.merging(fields) { _, override in override }])
    }

    private func projectViews(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(projectViews) }
}

@MainActor @Observable private final class ProjectBinding {
    var owner: CatalogInstalledStore.Computer?
    init(_ owner: CatalogInstalledStore.Computer?) { self.owner = owner }
}

@MainActor @Observable private final class ProjectComputerNames {
    var paired = ["paired-owner": "Studio", "other": "Studio"]
}

private actor ProjectReadProbe: ManagementClient {
    struct Request: Equatable, Sendable {
        let keys: Set<String>
        let projectID: String?
    }

    private let replies: [FedOperation: Data]
    private var holdsPack: Bool
    private var heldPack: CheckedContinuation<Void, Never>?
    private(set) var requests: [FedOperation: [Request]] = [:]
    var packIsHeld: Bool { heldPack != nil }

    init(_ replies: [FedOperation: Data], holdsPack: Bool = false) {
        self.replies = replies
        self.holdsPack = holdsPack
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let op = try #require(FedOperation(rawValue: method))
        requests[op, default: []].append(.init(keys: Set(params.keys), projectID: params["project_id"] as? String))
        if holdsPack, op == .projectGetPack { await withCheckedContinuation { heldPack = $0 } }
        guard let reply = replies[op] else { throw ProjectReadFailure.unavailable }
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        Issue.record("Project reads must not open a watch for \(method)")
        throw ProjectReadFailure.unavailable
    }

    func releasePack() {
        holdsPack = false
        heldPack?.resume()
        heldPack = nil
    }
}

private enum ProjectReadFailure: Error { case unavailable }
