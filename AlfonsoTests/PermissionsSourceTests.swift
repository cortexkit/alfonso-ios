import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

private enum PermissionSourceSamples {
    static func rows(_ file: String = "provider-list-grant-sources") throws -> [[String: Any]] {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/permissions-v1")
        let data = try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
        let vector = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let reply = try #require(vector["reply"] as? [String: Any])
        return try #require(reply["grants"] as? [[String: Any]])
    }

    static func client(_ rows: [[String: Any]]) throws -> PermissionSourceClient {
        // list_all wraps the provider's unchanged rows with a version and module status.
        let result: [String: Any] = ["version": "grant-sources", "modules": [
            ["module": rows.first?["module"] as? String ?? "cerebellum", "status": "ok", "grants": rows],
        ]]
        return try PermissionSourceClient(JSONSerialization.data(withJSONObject: ["result": result]))
    }
}

private actor PermissionSourceClient: ManagementClient {
    struct Revoke: Equatable, Sendable {
        let module: String?
        let id: String?
    }
    private let list: Data
    private(set) var revokes: [Revoke] = []

    init(_ list: Data) { self.list = list }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let envelope: Data
        if method == FedOperation.permissionsRevoke.rawValue {
            revokes.append(Revoke(module: params["module"] as? String, id: params["id"] as? String))
            envelope = try JSONSerialization.data(withJSONObject: ["result": ["outcome": "revoked"]])
        } else {
            #expect(method == FedOperation.permissionsListAll.rawValue)
            envelope = list
        }
        return try FedManagementClient.decodeReply(body: envelope, method: method)
    }
}

@MainActor
@Suite(.serialized)
struct PermissionsSourceTests {
    private func model(_ client: PermissionSourceClient,
                       second: PermissionSourceClient? = nil) -> PermissionsFleetViewModel {
        var computers = [PermissionsComputer(id: "juniper", name: "Juniper", client: client)]
        if let second { computers.append(PermissionsComputer(id: "willow", name: "Willow", client: second)) }
        return PermissionsFleetViewModel(computers: computers, resolveAgentNames: { _ in ["agent-cedar": "Cedar"] })
    }

    @Test func grantSourceSampleReplaysThroughTheReaderAndPage() async throws {
        let client = try PermissionSourceSamples.client(PermissionSourceSamples.rows())
        let reply = try await client.permissionsListAll()
        guard case let .inventory(_, modules, _) = reply,
              case let .listed(grants, unreadable) = try #require(modules.first).state else {
            Issue.record("Expected the four readable worker rows")
            return
        }
        #expect(unreadable == 0)
        #expect(grants.map(\.source) == ["person", "head_grant", "head_policy", "unknown"])
        #expect(grants.map(\.grantedAtBound) == [nil, nil, nil, "at_or_before"])
        let page = model(client)
        await page.reload()
        let section = try #require(page.sections.first)
        #expect(section.holder == .agent("agent-cedar"))
        #expect(section.title == "Cedar")
        #expect(section.directGrants.isEmpty)
        #expect(section.sourceGroups.map(\.kind) == [.workersAccess])
        #expect(section.sourceGroups.map { $0.grants.count } == [4])
        #expect(Set(section.sourceGroups.flatMap(\.grants).map(\.grant.id))
            == ["grt_src_01", "grt_src_02", "grt_src_03", "grt_src_04"])
        #expect(section.sourceGroups.first?.kind.title == "Workers' access")
        #expect(section.sourceGroups.flatMap(\.grants).allSatisfy { $0.grant.isThroughWorker })
        let older = try #require(section.sourceGroups.first?.grants.first { $0.grant.id == "grt_src_04" })
        let timing = PermissionsViewModel.timing(for: older.grant, now: Date(timeIntervalSince1970: 1060))
        #expect(timing.granted.hasPrefix("granted before "))
        #expect(!timing.granted.contains("ago"))
        #expect(!page.rowPresentation(older, now: Date(timeIntervalSince1970: 1060)).details.contains(timing.granted))
    }

    @Test func futureAndAbsentSourcesDoNotChangeWorkerGrouping() async throws {
        var rows = try PermissionSourceSamples.rows()
        rows[0].removeValue(forKey: "source")
        rows[1]["source"] = "future-source"
        rows[1]["granted_at_bound"] = "future-bound"
        let page = model(try PermissionSourceSamples.client(rows))
        await page.reload()
        let section = try #require(page.sections.first)
        #expect(section.grants.count == 4)
        #expect(section.directGrants.isEmpty)
        let workers = try #require(section.sourceGroups.first)
        #expect(workers.kind == .workersAccess)
        #expect(workers.grants.count == 4)
        let future = try #require(workers.grants.first { $0.grant.id == "grt_src_02" }).grant
        #expect(future.source == "future-source")
        #expect(future.grantedAtBound == "future-bound")
        #expect(PermissionsViewModel.timing(for: future, now: Date(timeIntervalSince1970: 1080)).granted == "granted 1m ago")
    }

    @Test func nonWorkersStayInPlaceWhateverTheirSource() async throws {
        let base = try #require(PermissionSourceSamples.rows().first)
        let sources: [String?] = [nil, "person", "head_grant", "head_policy", "unknown", "future-source"]
        let rows = sources.enumerated().map { index, source in
            var row = base
            row["id"] = "non-worker-\(index)"
            row["holder"] = ["kind": "agent", "agent_id": "agent-cedar"]
            if let source { row["source"] = source } else { row.removeValue(forKey: "source") }
            row["granted_at_bound"] = "at_or_before"
            return row
        }
        let page = model(try PermissionSourceSamples.client(rows))
        await page.reload()
        let section = try #require(page.sections.first)
        #expect(section.sourceGroups.isEmpty)
        #expect(section.directGrants.count == sources.count)
        #expect(Set(section.directGrants.map(\.grant.source)) == Set(sources))
        for row in section.directGrants {
            #expect(row.grant.holderKind == "agent")
            #expect(PermissionsViewModel.timing(for: row.grant, now: Date(timeIntervalSince1970: 1060))
                .granted.hasPrefix("granted before "))
            #expect(page.canRevoke(row))
        }
    }

    @Test func workerPagesKeepEveryRowRevocableAndRetainTheirHolderAcrossReloads() async throws {
        let client = try PermissionSourceSamples.client(PermissionSourceSamples.rows())
        let page = model(client)
        await page.reload()
        for group in try #require(page.sections.first).sourceGroups {
            for row in group.grants {
                #expect(page.canRevoke(row))
                await page.revoke(row)
            }
            let reloaded = try #require(page.sections.first?.sourceGroups.first { $0.id == group.id })
            #expect(reloaded.grants.map(\.id) == group.grants.map(\.id))
        }
        #expect(await client.revokes == [
            .init(module: "cerebellum", id: "grt_src_04"),
            .init(module: "cerebellum", id: "grt_src_03"),
            .init(module: "cerebellum", id: "grt_src_01"),
            .init(module: "cerebellum", id: "grt_src_02"),
        ])
    }

    @Test func groupsCountRowsPerHolderAcrossComputersWithoutMixingHolders() async throws {
        let first = try PermissionSourceSamples.client(PermissionSourceSamples.rows())
        var rows = try PermissionSourceSamples.rows()
        rows[1]["agent_id"] = "another-agent"
        rows[1]["source"] = "head_policy"
        let page = model(first, second: try PermissionSourceSamples.client(rows))
        await page.reload()
        let cedar = try #require(page.sections.first { $0.holder == .agent("agent-cedar") })
        #expect(cedar.sourceGroups.map { $0.grants.count } == [7])
        #expect(Set(cedar.sourceGroups[0].grants.map(\.computerName)) == ["Juniper", "Willow"])
        let other = try #require(page.sections.first { $0.holder == .agent("another-agent") })
        #expect(other.sourceGroups.count == 1)
        #expect(Set(cedar.sourceGroups[0].grants.map(\.id)).isDisjoint(with: other.sourceGroups[0].grants.map(\.id)))
    }

    @Test func nonWorkerDenialsStayInPlaceAndUseRemovalConfirmation() async throws {
        var rows = try PermissionSourceSamples.rows("provider-list-federated-deny")
        rows[0]["source"] = "head_policy"
        rows[1]["source"] = "unknown"
        let page = model(try PermissionSourceSamples.client(rows))
        await page.reload()
        let section = try #require(page.sections.first)
        #expect(section.holder == .other)
        #expect(section.sourceGroups.isEmpty)
        #expect(section.directGrants.count == 2)
        let allowed = try #require(section.directGrants.first { $0.grant.id == "invented-federated-all" })
        let denied = try #require(section.directGrants.first { $0.grant.id == "grt_09" })
        #expect(denied.grant.effectStatusLine == "Not allowed")
        #expect(denied.grant.scopeLabel == "never read your mail")
        #expect(page.revokeConfirmationTitle(for: denied) == "Remove this refusal?")
        #expect(page.revokeConfirmButtonTitle(for: denied) == "Remove")
        #expect(page.revokeConfirmationMessage(for: denied)
            == "This removes the refusal on Juniper. Juniper · Sage can then do again what you allowed before, unless another refusal covers it.")
        #expect(page.revokeConfirmationTitle(for: allowed) == "Revoke Mail?")
        #expect(page.revokeConfirmButtonTitle(for: allowed) == "Revoke")
        #expect(page.canRevoke(allowed) && page.canRevoke(denied))
    }

    @Test func boundedDatesUseTheDayAndOnlyIncludeNonCurrentYears() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 9)))
        for (year, expected) in [(2026, "3 Nov"), (2025, "3 Nov 2025"), (2027, "3 Nov 2027")] {
            let date = try #require(calendar.date(from: DateComponents(year: year, month: 11, day: 3, hour: 17)))
            #expect(PermissionsViewModel.grantDate(Int64(date.timeIntervalSince1970 * 1000), now: now,
                calendar: calendar, locale: Locale(identifier: "en_GB")) == expected)
        }
    }

    @Test func holderLifetimeSampleReplaysThroughTheReaderAndPage() async throws {
        let client = try PermissionSourceSamples.client(PermissionSourceSamples.rows("provider-list-ends-with-holder"))
        let decoded = try await client.permissionsListAll()
        guard case let .inventory(_, modules, _) = decoded,
              case let .listed(grants, unreadable) = try #require(modules.first).state else {
            Issue.record("Expected the three readable lifetime rows")
            return
        }
        #expect(unreadable == 0)
        #expect(grants.map(\.endsWithHolder) == [true, true, nil])
        let page = lifetimeModel(client)
        await page.reload()
        let rows = page.sections.flatMap(\.grants)
        #expect(rows.count == 3)
        let timed = try #require(rows.first { $0.grant.id == "grt_lifetime_01" })
        let holderOnly = try #require(rows.first { $0.grant.id == "grt_lifetime_02" })
        let ordinary = try #require(rows.first { $0.grant.id == "grt_lifetime_03" })
        let now = Date(timeIntervalSince1970: 1060)
        #expect(PermissionsViewModel.timing(for: timed.grant, now: now).expiry
            == "Until this worker ends, or expires in 29m")
        #expect(PermissionsViewModel.timing(for: holderOnly.grant, now: now).expiry == "Until this worker ends")
        #expect(PermissionsViewModel.timing(for: ordinary.grant, now: now).expiry == "no expiry")
        #expect(page.rowPresentation(timed, now: now).details.last == "Until this worker ends, or expires in 29m")
        for row in rows {
            #expect(page.canRevoke(row))
            await page.revoke(row)
        }
        #expect(Set(await client.revokes.map { $0.id }) == Set(rows.map { Optional($0.grant.id) }))
    }

    @Test func falseHolderLifetimeKeepsExistingExpiryAndExpiredRowsStayExpired() async throws {
        var rows = try PermissionSourceSamples.rows("provider-list-ends-with-holder")
        rows[0]["ends_with_holder"] = false
        rows[1]["ends_with_holder"] = false
        let page = lifetimeModel(try PermissionSourceSamples.client(rows))
        await page.reload()
        let grants = page.sections.flatMap(\.grants).map(\.grant)
        let timed = try #require(grants.first { $0.id == "grt_lifetime_01" })
        let holderOnly = try #require(grants.first { $0.id == "grt_lifetime_02" })
        #expect(timed.endsWithHolder == false)
        #expect(PermissionsViewModel.timing(for: timed, now: Date(timeIntervalSince1970: 1060)).expiry == "expires in 29m")
        #expect(PermissionsViewModel.timing(for: holderOnly, now: Date(timeIntervalSince1970: 1060)).expiry == "no expiry")
        var ended = timed
        ended.endsWithHolder = true
        #expect(PermissionsViewModel.timing(for: ended, now: Date(timeIntervalSince1970: 2800)).expiry == "expired")
    }

    @Test func onlyAWorkersLifetimeNamesWhatEnds() async throws {
        let expected = "Ends by itself"
        let holders: [[String: Any]] = [
            ["kind": "agent", "agent_id": "agent-maple"], ["kind": "module", "module_id": "indexer", "label": "Web Indexer"],
            ["kind": "enrolled", "name": "kitchen-tablet"], ["kind": "federated", "label": "Juniper · Sage"], ["kind": "future-kind"],
        ]
        for holder in holders {
            var row = try #require(PermissionSourceSamples.rows("provider-list-ends-with-holder").dropFirst().first)
            row["holder"] = holder
            let page = lifetimeModel(try PermissionSourceSamples.client([row]))
            await page.reload()
            let located = try #require(page.sections.flatMap(\.grants).first)
            let timing = PermissionsViewModel.timing(for: located.grant, now: Date(timeIntervalSince1970: 1060))
            #expect(timing.expiry == expected)
            #expect(page.rowPresentation(located, now: Date(timeIntervalSince1970: 1060)).details.contains(expected))
        }
    }

    @Test func rendersHolderBoundWorkersInLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["PERMISSIONS_LIFETIME_RENDER_DIR"] else { return }
        var rows = try PermissionSourceSamples.rows("provider-list-ends-with-holder")
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Only the render translates the sample clock; holder and timed lifetime limits stay intact.
        for index in rows.indices {
            let granted = try #require(rows[index]["granted_at_ms"] as? NSNumber).int64Value
            rows[index]["granted_at_ms"] = nowMs - (1_060_000 - granted)
            if let expiry = rows[index]["expires_at_ms"] as? NSNumber {
                rows[index]["expires_at_ms"] = nowMs + (expiry.int64Value - 1_060_000)
            }
        }
        let page = lifetimeModel(try PermissionSourceSamples.client(rows))
        await page.reload()
        let holder = try #require(page.sections.first?.holder)
        let window = try renderWindow(page, route: .workers(holder), height: 1100)
        defer { window.isHidden = true; window.rootViewController = nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            try await settle(window)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(bytes.count > 10_000)
            let file = folder.appendingPathComponent("permissions-holder-lifetime-\(style == .dark ? "dark" : "light").png")
            try bytes.write(to: file, options: .atomic)
            print("permissions holder-lifetime render: \(file.path)")
        }
    }

    private func lifetimeModel(_ client: PermissionSourceClient) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: [PermissionsComputer(id: "juniper", name: "Juniper", client: client)],
                                  resolveAgentNames: { _ in ["agent-maple": "Maple"] })
    }

    @Test func workersRowOpensASeparatePageWithAllWorkerGrants() async throws {
        let page = model(try PermissionSourceSamples.client(PermissionSourceSamples.rows()))
        await page.reload()
        let section = try #require(page.sections.first)
        var destination: ScreenRoute?
        let navigator = ScreenNavigator(open: { destination = $0 }, close: {})
        let window = try renderWindow(page, route: .holder(section.holder), height: 600, navigator: navigator)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await settle(window)
        let row = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "Workers' access · 4" })
        row.sendActions(for: .touchUpInside)
        #expect(destination == .permissions(.workers(section.holder)))
        window.rootViewController = PermissionsScreen(model: page, route: .workers(section.holder), sceneState: .foregroundInactive)
        try await settle(window)
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.filter { $0 == "Revoke" }.count == 4)
        #expect(!labels.contains("Workers' access · 4"))
    }

    @Test func rendersWorkersAccessCollapsedAndExpandedInLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["PERMISSIONS_SOURCES_RENDER_DIR"] else { return }
        var rows = try PermissionSourceSamples.rows()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Translate only the render's synthetic clock, preserving the sample's ages and bounds.
        for index in rows.indices {
            let granted = try #require(rows[index]["granted_at_ms"] as? NSNumber).int64Value
            rows[index]["granted_at_ms"] = nowMs - (1_060_000 - granted)
        }
        let page = model(try PermissionSourceSamples.client(rows))
        await page.reload()
        let holder = try #require(page.sections.first?.holder)
        let window = try renderWindow(page, route: .holder(holder), height: 1320)
        defer { window.isHidden = true; window.rootViewController = nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for expanded in [false, true] {
            window.rootViewController = PermissionsScreen(model: page, route: expanded ? .workers(holder) : .holder(holder),
                                                          sceneState: .foregroundInactive)
            for style in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = style
                try await settle(window)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(bytes.count > 10_000)
                let name = "permissions-workers-\(expanded ? "expanded" : "collapsed")-\(style == .dark ? "dark" : "light").png"
                let file = folder.appendingPathComponent(name)
                try bytes.write(to: file, options: .atomic)
                print("permissions sources render: \(file.path)")
            }
        }
    }

    private func renderWindow(_ page: PermissionsFleetViewModel, route: PermissionsRoute, height: CGFloat,
                              navigator: ScreenNavigator? = nil) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = PermissionsScreen(model: page, route: route, sceneState: .foregroundInactive, navigator: navigator)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: height)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        return window
    }

    private func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }
}
