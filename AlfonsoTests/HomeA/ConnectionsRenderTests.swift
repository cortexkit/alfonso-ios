import CryptoKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized) struct ConnectionsRenderTests {
    @Test(.enabled(if: TestRenders.isEnabled), arguments: Appearance.allCases)
    func captureApprovedStates(_ appearance: Appearance) async throws {
        let client = ConnectionsFixtureClient("studio")
        let second = ConnectionsFixtureClient("test vm")
        try await Self.configure(client, second: second)
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), pairingAccount: { "signed-in" })
        let router = RootRouter(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let model = environment.connections
        model.updateComputers([client.source, second.source], accountID: "signed-in")
        router.startHome()
        let navigation = router.navigation
        let host = try ConnectionsPageHost(navigation, category: appearance.category)
        defer { router.stop(); host.close() }
        host.window.overrideUserInterfaceStyle = appearance.style
        let device = host.window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let output = try TestRenders.folder("\(device)/\(appearance.rawValue)")
        let folder = try #require(output)

        func capture(_ name: String) async throws {
            // The navigation stack adopts its new controller before the slide
            // has finished drawing it in the window.
            try await Task.sleep(for: .milliseconds(300))
            try await readTestProgress("the window did not settle for \(name)") {
                let top = navigation.topViewController
                let visible = navigation.presentedViewController ?? top?.presentedViewController ?? top
                return navigation.transitionCoordinator == nil && visible?.transitionCoordinator == nil &&
                    visible?.viewIfLoaded?.window != nil
            }
            _ = host.texts()
            try UIKitComparison.capture(host.window).png.write(to: folder.appendingPathComponent("\(name).png"))
        }

        try host.tap(label: "Menu")
        try await readTestProgress { host.view("menu.close")?.window != nil }
        // The menu sits under a card that slides out of the way.
        try await Task.sleep(for: .milliseconds(500))
        try await capture("01-menu")
        try host.tap("menu.close")
        try await readTestProgress { host.view("menu.close") == nil }
        UIView.performWithoutAnimation { router.open(.connections(.overview)) }
        try await readTestProgress { model.rows.count == 4 }
        _ = host.texts()
        try await capture("02-connections")

        try host.tap("connection-overview-0")
        let page = try #require(navigation.topViewController as? ConnectionPage)
        try await readTestProgress { model.policies.value != nil && model.inventory.value != nil &&
            model.roster.value != nil && model.recent.hasReadPage && !model.isCheckingEditOperations }
        _ = host.texts()
        try await capture("04-connection-top")
        try await captureNativeMenuIfRequested(host: host, folder: folder)

        let presence = try Self.presenceSheet(client, category: appearance.category)
        page.present(presence, animated: false)
        try await readTestProgress { presence.viewIfLoaded?.window != nil && presence.transitionCoordinator == nil }
        try await capture("06-presence")
        presence.dismiss(animated: false)
        try await readTestProgress("the presence sheet did not close") { page.presentedViewController == nil }

        page.revealedRule = "card-rule"
        try revealInScroll("connection-rule-0", page: page, host: host)
        try await capture("07-rules-swipe")
        page.revealedRule = nil
        try revealInScroll("connection-recent-0", page: page, host: host)
        try await capture("08-recent-history")

        try host.tap("connection-see-all")
        try await readTestProgress { model.history.entries.count == 24 }
        _ = host.texts()
        try await capture("09-history")
        try host.tap("connection-history-2")
        #expect(host.texts().contains("target_denied"))
        try await capture("10-refused-entry")
        try host.tap(label: "Back")
        try host.tap(label: "Back")

        try host.tap("connection-add-rule")
        try await readTestProgress { page.presentedViewController?.viewIfLoaded?.window != nil &&
            page.presentedViewController?.transitionCoordinator == nil }
        try await capture("11-add-empty")
        try host.choose("ALE", on: "connection-rule-who")
        let input = try host.control("connection-rule-input", as: UITextField.self)
        input.text = "abc@aab.com"
        input.sendActions(for: .editingChanged)
        try await capture("12-add-filled")
        input.text = "gmail.com"
        input.sendActions(for: .editingChanged)
        try host.setSwitch("connection-rule-domain", on: true)
        try host.tap("connection-rule-submit")
        try await readTestProgress { model.feedback == .failed(code: "public_mail_domain", field: nil) }
        _ = host.texts()
        try await capture("13-add-domain-error")
        try host.tap(label: "Cancel")
        try await readTestProgress { page.presentedViewController == nil }
        try host.tap(label: "Back")
        try host.tap(label: "Back")

        let inventory = PermissionsFleetViewModel(computers: [client.source], resolveAgentNames: { _ in ["ale": "ALE"] },
                                                    fleet: PermissionsFleetContext(), cache: nil)
        router.usePermissionsInventoryForTesting(inventory)
        UIView.performWithoutAnimation { router.open(.permissions(.holders)) }
        try await readTestProgress { host.texts().contains("Any Fonso") }
        try await capture("14-permissions")
        try host.tap(label: "Back")

        await client.respond(.connectionsOverview, .body(ConnectionsFixture.overview([])))
        model.updateComputers([client.source], accountID: "signed-in")
        UIView.performWithoutAnimation { router.open(.connections(.overview)) }
        try await readTestProgress { model.isEmpty && host.texts().contains("No connections yet. Add one in Alfonso on the computer.") }
        try await capture("03-empty")
    }

    enum Appearance: String, CaseIterable {
        case light, dark, lightAccessibility = "light-accessibility", darkAccessibility = "dark-accessibility"

        var style: UIUserInterfaceStyle { self == .dark || self == .darkAccessibility ? .dark : .light }
        var category: UIContentSizeCategory {
            self == .lightAccessibility || self == .darkAccessibility ? .accessibilityExtraExtraExtraLarge : .large
        }
    }

    private func revealInScroll(_ id: String, page: ConnectionPage, host: ConnectionsPageHost) throws {
        let view = try #require(host.view(id))
        let frame = view.convert(view.bounds, to: page.scroll)
        let bottom = max(0, page.scroll.contentSize.height - page.scroll.bounds.height)
        page.scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, max(0, frame.minY - 38))), animated: false)
    }

    private func captureNativeMenuIfRequested(host: ConnectionsPageHost, folder: URL) async throws {
        guard ProcessInfo.processInfo.environment["CONNECTIONS_NATIVE_MENU"] == "1" else { return }
        let button = try host.control("connection-setting-0", as: UIButton.self)
        try host.hit(button)
        let marker = folder.appendingPathComponent("native-menu-ready")
        let finished = folder.appendingPathComponent("native-menu-captured")
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker); try? FileManager.default.removeItem(at: finished) }
        for _ in 0..<120 {
            if FileManager.default.fileExists(atPath: finished.path) {
                let root = host.window.rootViewController
                if root?.presentedViewController != nil { root?.dismiss(animated: false) }
                try await readTestProgress("the captured native menu did not close") { root?.presentedViewController == nil }
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("The simulator did not capture and dismiss the native settings menu in \(folder.lastPathComponent)")
    }

    private static func configure(_ client: ConnectionsFixtureClient, second: ConnectionsFixtureClient) async throws {
        let fixtures = ConnectionsFixture.self
        var mail = fixtures.row(name: "Gmail", account: "work")
        mail["app_key"] = "gmail"
        var search = fixtures.row(id: "search", name: "Brave Search", account: "")
        search["app_key"] = "brave-search"
        var browser = fixtures.row(id: "browser", name: "Browserbase", account: "")
        browser["app_key"] = "browserbase"
        var linear = fixtures.row(id: "linear", name: "Linear", account: "", state: "auth_required")
        linear["app_key"] = "linear"
        await client.respond(.connectionsOverview, .body(fixtures.overview([mail, search, browser])))
        await second.respond(.connectionsOverview, .body(fixtures.overview([linear])))
        await client.agents([("ale", "ALE")])

        var send = fixtures.policy()
        send["in_force"] = "ask_first"
        var draft = fixtures.policy(action: "draft", setting: "allow", targets: [])
        draft["title"] = "Draft mail"
        draft["in_force"] = "allow"
        var read = fixtures.policy(action: "read", targets: [])
        read["title"] = "Read mail"

        let agent = ["kind": "agent", "agent_id": "ale"]
        var card = fixtures.rule(holder: agent, effect: "allow", target: "abc@aab.com")
        card["id"] = "card-rule"
        card["card_ref"] = "card-from-mail"
        var domain = fixtures.rule(holder: agent, effect: "allow")
        domain["id"] = "agent-domain"
        domain["target"] = ["kind": "email", "scope": "domain", "value": "aab.com"]
        var whole = fixtures.rule(holder: agent, effect: "allow", target: nil)
        whole["id"] = "agent-whole"
        var any = fixtures.rule(effect: "allow")
        any["id"] = "any-domain"
        any["target"] = ["kind": "email", "scope": "domain", "value": "aab.com"]
        var deny = fixtures.rule(target: "x@y.com")
        deny["id"] = "render-refusal"
        await client.respond(.policiesList, .body(fixtures.policies([send, draft, read, fixtures.policy(action: "*", setting: "block", targets: [])],
                                                                  rules: [card, domain, whole, deny, any])))

        func grant(_ id: String, _ scope: String, _ label: String, holder: [String: String]) -> [String: Any] {
            var row = RemovalInventoryFixture.row(id: id, scope: scope)
            row["holder"] = holder
            row["scope_label"] = label
            row["subject_label"] = "Gmail · work: Send mail"
            return row
        }
        var cardGrant = grant("card-rule", "target_rule", "ALE may send mail to abc@aab.com", holder: agent)
        cardGrant["card_ref"] = "card-from-mail"
        cardGrant["granted_at_ms"] = 1_797_000_000_000 as Int64
        var refusal = grant("render-refusal", "target_rule", "No Fonso may send mail to x@y.com", holder: ["kind": "any"])
        refusal["effect"] = "deny"
        let grants = [cardGrant, grant("agent-domain", "target_rule", "ALE may send mail to anyone at aab.com", holder: agent),
                      grant("agent-whole", "action_rule", "ALE may send mail every time", holder: agent), refusal,
                      grant("any-domain", "target_rule", "Any Fonso may send mail to anyone at aab.com", holder: ["kind": "any"])]
        let inventory = try FedManagementClient.decodeReply(body: RemovalInventoryFixture.list(grants),
                                                            method: FedOperation.permissionsListAll.rawValue)
        await client.respond(.permissionsListAll, .body(inventory))
        await client.respond(.rulesAdd, .refused("public_mail_domain"))

        func audit(count: Int) -> Data {
            let entries: [[String: Any]] = (0..<count).map { index in
                let titles = ["Send mail", "Draft mail", "Send mail", "Send mail", "Read mail"]
                let verdicts = ["allowed", "held", "refused", "refused", "allowed"]
                let recipients = ["bob@aab.com", "bob@aab.com", "x@y.com", "bob@aab.com", ""]
                let time = UInt64(Date().addingTimeInterval(-Double(60 * (index + 1))).timeIntervalSince1970 * 1000)
                let slot = index % titles.count
                let targets = recipients[slot].isEmpty ? [] : [["kind": "email", "value": recipients[slot]]]
                return ["journal_id": index, "ts": time, "title": titles[slot], "verdict_code": verdicts[slot],
                        "holder": agent, "targets": targets, "reason_code": slot == 2 ? "target_denied" : "consent_denied"]
            }
            return fixtures.data(["entries": entries, "next_cursor": NSNull()])
        }
        await client.enqueue(.auditList, .body(audit(count: 5)))
        await client.respond(.auditList, .body(audit(count: 24)))
    }

    private static func presenceSheet(_ client: ConnectionsFixtureClient,
                                      category: UIContentSizeCategory) throws -> OperatorPresenceSheet {
        let summary = "Let Fonsos send mail with Gmail (work) without asking"
        let digest = Hex.lowercase(Data(SHA256.hash(data: Data(summary.utf8))))
        let computerID = String(repeating: "01", count: 32)
        let body: [String: Any] = ["request_id": "connections-review", "asked_by": "Service Connections",
                                  "summary": summary, "summary_sha256": "sha256:\(digest)", "computer": computerID,
                                  "expires_at_ms": UInt64(Date().addingTimeInterval(290).timeIntervalSince1970 * 1000),
                                  "device_fingerprint": "75877bb41d393b5fb8455ce60ecd8dda",
                                  "pairing_id": "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1"]
        let request = try JSONDecoder().decode(OperatorPresenceRequest.self, from: ConnectionsFixture.data(body))
        let computer = OperatorPresenceService.Computer(id: computerID, name: "Studio", identity: ObjectIdentifier(client),
            client: client, availability: { .notOffered }, changes: { AsyncStream { $0.finish() } },
            openWatch: { throw ManagementCallError(message: "A render never opens a presence watch") }, liveSession: { 1 })
        let prompt = OperatorPresencePrompt(request, computer: computer, session: 1)
        prompt.setup = .ready
        return OperatorPresenceSheet(prompt: prompt, category: category) { _ in }
    }
}
