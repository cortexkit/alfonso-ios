import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct PermissionsExperienceTests {
    @Test func legacyTargetsNeverRestoreAndTheNextSaveOmitsBothRuleScopes() async throws {
        let client = RemovalFixtureClient()
        let folder = URL.cachesDirectory.appending(path: "permissions-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = PermissionsCache(directory: folder)
        let computerID = "studio"
        let hash = SHA256.hash(data: Data(computerID.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: "\(hash).json")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let oldRule = PermissionGrant(id: "old-rule", module: "plexus", agentID: nil, holderKind: "any",
            holderAgentID: nil, holderScopeRef: nil, holderFlowID: nil, subjectLabel: "Send mail",
            scope: "target_rule", scopeLabel: "legacy-target@example.test", group: nil, grantedAtMs: 1,
            expiresAtMs: nil, cardRef: nil, methods: nil)
        let legacy = SavedPermissionsInventory(version: "old-version", modules: [.init(module: "plexus",
            state: .listed(grants: [oldRule], unreadableRows: 0))], checkedAt: date, agentNames: [:])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacy).write(to: file) // An older build wrote the target before redaction existed.

        let model = PermissionsFleetViewModel(computers: [.init(id: computerID, name: "Studio", client: client)],
            resolveAgentNames: { _ in [:] }, cache: cache, now: { date.addingTimeInterval(60) },
            ruleRemoval: PermissionRuleRemovalCoordinator())
        let gate = RemovalTestGate()
        var action = RemovalInventoryFixture.row(id: "action", scope: "action_rule")
        action["scope_label"] = "private-action-label"
        await client.enqueue(try RemovalInventoryFixture.list([RemovalInventoryFixture.row(), action], version: "fresh"), gate: gate)
        let loading = Task { await model.reload() }
        await gate.waitForArrival()
        #expect(model.sections.isEmpty)
        #expect(model.checkedAt == date)
        #expect(await client.versions == [nil])
        let cachedRow = LocatedPermissionGrant(computerID: computerID, computerName: "Studio", grant: oldRule)
        #expect(!model.canRevoke(cachedRow))
        await model.revoke(cachedRow)
        #expect(await client.writes.isEmpty)
        await gate.resume()
        await loading.value

        #expect(Set(model.sections.flatMap(\.grants).map(\.grant.scope)) == ["action_rule", "target_rule"])
        let saved = try #require(await cache.read(computerID: computerID))
        #expect(saved.version == "fresh" && saved.requiresFullRead == true)
        #expect(saved.modules == [.init(module: "plexus", state: .listed(grants: [], unreadableRows: 2))])
        let disk = try String(contentsOf: file, encoding: .utf8)
        #expect(!disk.contains("legacy-target@example.test"))
        #expect(!disk.contains("private-target@example.test"))
        #expect(!disk.contains("private-action-label"))

        let reopened = PermissionsViewModel(client: client, computerID: computerID, cache: cache, resolveAgentNames: { _ in [:] })
        await reopened.restore()
        #expect(reopened.sections.isEmpty && reopened.version == nil)
        #expect(reopened.emptyLine == nil)
        #expect(reopened.unreadableModules.map(\.text) == ["The saved list doesn't include all permissions for Service Connections."])
        #expect(!reopened.canRemoveRule(oldRule))
    }

    /// The older build couldn't read one of the rows. The list shows at once
    /// after the update, and the computer is asked for all of it.
    @Test func aListThatAnOlderBuildReadIsReadInFullAgain() async throws {
        let folder = URL.cachesDirectory.appending(path: "permissions-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let modules = [PermissionModuleReading(module: "calendar", state: .listed(grants: [], unreadableRows: 1))]
        let older = PermissionsCache(directory: folder, build: "1")
        await older.write(.init(version: "v1", modules: modules, checkedAt: Date(), agentNames: [:]), computerID: "studio")
        for (build, version) in [("1", "v1"), ("2", nil)] as [(String, String?)] {
            let model = PermissionsViewModel(client: DelayedPermissionsRead(), computerID: "studio",
                cache: PermissionsCache(directory: folder, build: build), resolveAgentNames: { _ in [:] })
            await model.restore()
            #expect(model.version == version && model.modules == modules)
        }
    }

    @Test func savedInventoryAppearsBeforeAnyAnswerAndIsRetainedWhenOffline() async throws {
        let client = DelayedPermissionsRead()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let folder = URL.cachesDirectory.appending(path: "permissions-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = PermissionsCache(directory: folder)
        let grant = PermissionGrant(id: "local", module: "calendar", agentID: "cedar", holderKind: "agent",
            holderAgentID: "cedar", holderScopeRef: nil, holderFlowID: nil, subjectLabel: "Read calendar events",
            scope: "calendar", scopeLabel: "Read calendar events", group: nil, grantedAtMs: 1, expiresAtMs: nil,
            cardRef: nil, methods: nil)
        let modules = [PermissionModuleReading(module: "calendar", state: .listed(grants: [grant], unreadableRows: 0))]
        await cache.write(.init(version: "v1", modules: modules, checkedAt: date, agentNames: ["cedar": "Cedar"]), computerID: "studio")
        let newDate = date.addingTimeInterval(180)
        let model = PermissionsFleetViewModel(computers: [.init(id: "studio", name: "Studio", client: client)],
            resolveAgentNames: { _ in [:] }, cache: cache, now: { newDate })

        let pending = Task { await model.reload() }
        let sentVersion = await client.firstRequest()
        let section = try #require(model.sections.first)
        let row = try #require(section.grants.first)
        #expect(section.title == "Cedar")
        #expect(row.grant == grant)
        #expect(sentVersion == "v1")
        #expect(model.checkedAt == date)
        #expect(!model.shouldShowSpinner)
        #expect(!model.canRevoke(row))
        await client.completeFirstRequest()
        await pending.value

        #expect(model.sections.first?.grants == [row])
        #expect(model.checkedAt == newDate)
        #expect(model.canRevoke(row))
        #expect(await cache.read(computerID: "studio")?.version == "v1")
        #expect(await cache.read(computerID: "studio")?.modules == modules)
        #expect(await cache.read(computerID: "unpaired") == nil)
        await model.reload()
        #expect(model.sections.first?.grants == [row])
        #expect(model.notCheckedSince(row) == newDate)
        #expect(!model.canRevoke(row))
        await model.revoke(row)
        #expect(await client.readVersions == ["v1", "v1"])
    }

    /// The first read's spinner stands centred under the search field, where
    /// the list will appear, not squeezed above the field at the page's edge.
    @Test func firstReadSpinnerSitsCentredUnderTheSearchField() async throws {
        let model = PermissionsFleetViewModel(computers: [.init(id: "studio", name: "Studio", client: DelayedPermissionsRead())],
            resolveAgentNames: { _ in [:] })
        #expect(model.shouldShowSpinner)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.rootViewController = PermissionsScreen(model: model, sceneState: .foregroundInactive)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(window)
        let spinner = try #require(views.compactMap { $0 as? UIActivityIndicatorView }.first)
        let field = try #require(views.compactMap { $0 as? UITextField }.first)
        let spinnerFrame = spinner.convert(spinner.bounds, to: window)
        let fieldFrame = field.convert(field.bounds, to: window)
        #expect(spinnerFrame.minY > fieldFrame.maxY)
        #expect(abs(spinnerFrame.midX - window.bounds.midX) < 1)
    }

    @Test func searchIsCaseAndAccentInsensitiveAndHighlightsEachMatch() {
        let search = PermissionSearch("  CAFE   work ")
        let title = "Café work, and more café WORK"
        #expect(search.matches(title))
        #expect(!search.matches("Read the café calendar"))
        #expect(search.ranges(in: title).map { (title as NSString).substring(with: $0) } == ["Café", "café", "work", "WORK"])
        #expect(PermissionSearch("\n ").isEmpty)
    }
}

private actor DelayedPermissionsRead: ManagementClient {
    private(set) var readVersions: [String] = []
    private var request: CheckedContinuation<String, Never>?
    private var answer: CheckedContinuation<Data, Never>?

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func firstRequest() async -> String {
        if let version = readVersions.first { return version }
        return await withCheckedContinuation { request = $0 }
    }

    func completeFirstRequest() {
        answer?.resume(returning: Data(#"{"unchanged":true,"version":"v1"}"#.utf8))
        answer = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.permissionsListAll.rawValue)
        let version = params["since_version"] as? String ?? "none"
        readVersions.append(version)
        if readVersions.count > 1 { throw ManagementCallError(message: "Fixture is offline") }
        return await withCheckedContinuation { continuation in
            answer = continuation
            request?.resume(returning: version)
            request = nil
        }
    }
}
