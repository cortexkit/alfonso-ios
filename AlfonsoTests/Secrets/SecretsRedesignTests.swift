import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized)
@MainActor
struct SecretsRedesignTests {
    @Test func aPhoneWithKeysKeepsTheSecretsTabWhenTheEnclaveFails() async throws {
        let fixture = SecretSessionFixture()
        fixture.maker.refusal = .unavailableOnSimulator
        let model = Self.model(fixture)
        let home = Self.home(model: model)
        home.loadViewIfNeeded()
        home.select(.secrets)
        await model.reload()
        #expect(home.view.subviews.contains { $0 is PaperTabs })
        #expect(home.selected == .secrets && home.secrets != nil)
        guard case .cannot(let line) = model.phase else { Issue.record("Expected the enclave's normal error"); return }
        #expect(line == SecretSigningKeyState.unavailableOnSimulator.sentence)
    }

    @Test func introductionUsesNonbreakingHyphensOnlyInTheDisplayedName() {
        let computer = "home-mac-mini"
        #expect(SecretPresentation.introduction(computer: computer)
            == "Secrets are API keys, website logins and sudo passwords your Fonsos can use without ever seeing them. They're kept on home\u{2011}mac\u{2011}mini and may be copied to your other computers. A Fonso needs your approval before it can use one.")
    }

    /// A vault that keeps secrets on every computer names none of them.
    @Test func introductionForAVaultOnEveryComputerNamesNoComputer() {
        #expect(SecretPresentation.introduction(computer: "home-mac-mini", onEveryComputer: true)
            == "Secrets are API keys, website logins and sudo passwords your Fonsos can use without ever seeing them. They're on all your computers, and a Fonso needs your approval before it can use one.")
    }

    @Test func searchesNames() {
        #expect(names("stripe") == ["stripe-payments"])
    }

    @Test func searchesHosts() {
        #expect(names("api.openai.com") == ["openai"])
    }

    @Test func searchesOrigins() {
        #expect(names("https://github.com") == ["code-login"])
    }

    @Test func searchesPaths() {
        #expect(names("/repos/cortexkit") == ["github-api"])
    }

    @Test func ignoresCaseAcrossEveryField() {
        #expect(names("STRIPE") == ["stripe-payments"])
        #expect(names("API.OPENAI.COM") == ["openai"])
        #expect(names("HTTPS://GITHUB.COM") == ["code-login"])
        #expect(names("/REPOS/CORTEXKIT") == ["github-api"])
    }

    @Test func emptyOrClearedQueryRestoresTheOriginalOrder() {
        #expect(SecretPresentation.filter(Self.entries, query: "") == Self.entries)
        #expect(SecretPresentation.filter(Self.entries, query: " \n ") == Self.entries)
        #expect(names(" github ") == ["github-api", "code-login"])
    }

    @Test func noMatchAndEmptyListsStayEmpty() {
        #expect(names("not-found").isEmpty)
        #expect(SecretPresentation.filter([], query: "github").isEmpty)
    }

    @Test func unknownScopesStillMatchByNameButNotDisplayCopy() {
        let entry = SecretListEntry(
            name: "unreadable-key", kind: "future_kind", incarnation: Self.incarnation,
            state: "corrupt", scope: .unreadable, grants: [])
        #expect(SecretPresentation.filter([entry], query: "UNREADABLE") == [entry])
        #expect(SecretPresentation.filter([entry], query: "can't show").isEmpty)
        #expect(names("Authorization").isEmpty)
    }

    /// Secrets is the second tab of Sign-ins & keys, as on the desktop. Its add button stands in the
    /// shared bar only while the tab shows and the page can add.
    @Test func secretsIsTheSecondTabAndBringsItsAddAction() async throws {
        let fixture = SecretSessionFixture()
        let model = Self.model(fixture)
        var closed = 0
        let home = Self.home(model: model) { closed += 1 }
        let window = try Self.window(home, style: .light)
        defer { window.isHidden = true }
        func bar() throws -> [String] {
            window.layoutIfNeeded()
            let bar = try #require(home.view.subviews.compactMap { $0 as? PaperPageTopBar }.first)
            return try #require(bar.accessibilityElements).compactMap { ($0 as? UIView)?.accessibilityLabel }
        }
        func tabs() throws -> [UIButton] { try #require(home.view.subviews.compactMap { $0 as? PaperTabs }.first).buttons }
        #expect(try tabs().map { $0.title(for: .normal) } == ["Sign-ins & keys", "Secrets"])
        #expect(home.children == [home.signIns] && home.secrets == nil, "Secrets reads nothing before it is opened")
        #expect(try bar() == ["Back", "Sign-ins & keys"])

        try tabs()[1].sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
        let page = try #require(home.secrets)
        #expect(home.children == [page])
        #expect(try tabs()[1].accessibilityTraits.contains(.selected) && !tabs()[0].accessibilityTraits.contains(.selected))
        #expect(try bar() == ["Back", "Sign-ins & keys"], "the loading page cannot add")
        #expect(page.scroll.frame.minY == (try #require(home.view.subviews.compactMap { $0 as? PaperTabs }.first)).frame.maxY + 4)
        await model.reload()
        try await readTestProgress { (try? bar()) == ["Back", "Sign-ins & keys", "Add a secret"] }
        let add = try #require(home.view.subviews.compactMap { $0 as? PaperPageTopBar }.first?.accessibilityElements?.last as? UIButton)
        add.sendActions(for: .touchUpInside)
        try await readTestProgress { page.presentedViewController is SecretEntryScreen }
        page.dismiss(animated: false)

        try tabs()[0].sendActions(for: .touchUpInside)
        #expect(home.children == [home.signIns])
        #expect(try bar() == ["Back", "Sign-ins & keys"])
        try tabs()[1].sendActions(for: .touchUpInside)
        #expect(home.children == [page], "a tab keeps its page")
        #expect(try bar() == ["Back", "Sign-ins & keys", "Add a secret"])
        let back = try #require(home.view.subviews.compactMap { $0 as? PaperPageTopBar }.first?.accessibilityElements?.first as? UIButton)
        back.sendActions(for: .touchUpInside)
        #expect(closed == 1)
    }

    @Test func rendersTheRealPageAndJoinedTopBar() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SECRETS_RENDER_DIR"] ?? environment["TEST_RUNNER_SECRETS_RENDER_DIR"] else {
            return
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .dark ? "dark" : "light"
            for (name, query, single) in [
                ("six-secrets", "", false), ("two-matches", "github", false),
                ("no-match", "not-found", false), ("single-secret", "", true),
                ("flow-grant", "", true),
            ] {
                let fixture = SecretSessionFixture()
                let entries = name == "flow-grant"
                    ? try SecretReply.list(from: SecretListFlowVectors.body("api_key_agent_and_flow"))
                    : (single ? [Self.entries[2]] : Self.entries)
                await fixture.vault.always(.secretList, .body(try Self.listBody(entries)))
                let model = Self.model(fixture)
                await model.reload()
                #expect(model.entries.count == entries.count)
                let home = Self.home(model: model, tab: .secrets, query: query)
                let window = try Self.window(home, style: style, height: name == "six-secrets" ? 2_500 : nil)
                try await Task.sleep(for: .seconds(1))
                window.layoutIfNeeded()
                try Self.export(window, bounds: window.bounds, name: "\(name)-\(appearance)", directory: directory)
                if name == "six-secrets" {
                    let crop = CGRect(
                        x: 0, y: 0, width: window.bounds.width,
                        height: min(window.bounds.height, 2_600 / window.screen.scale))
                    try Self.export(window, bounds: crop, name: "\(name)-\(appearance)-top", directory: directory)
                }
                if name == "single-secret" {
                    let crop = CGRect(x: 0, y: 0, width: window.bounds.width, height: window.safeAreaInsets.top + 52)
                    try Self.export(window, bounds: crop, name: "top-bar-\(appearance)", directory: directory)
                }
                window.isHidden = true
            }
        }
    }

    private static func export(_ window: UIWindow, bounds: CGRect, name: String, directory: URL) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        let url = directory.appendingPathComponent("\(name).png")
        try data.write(to: url, options: .atomic)
        print("secrets redesign render: \(url.path)")
    }

    @Test func rendersANamedWorkerGrantWithItsVoiceOverLabel() async throws {
        let reply = String(decoding: try SecretWorkerSamples.secretListBody(), as: UTF8.self)
        let creature = UIImage(systemName: "hare.fill")?.withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
        let directory = SecretUseSamples.directory(creature: creature)
        let environment = ProcessInfo.processInfo.environment
        let renderPath = environment["SECRETS_RENDER_DIR"] ?? environment["TEST_RUNNER_SECRETS_RENDER_DIR"]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(reply))
            let model = Self.model(fixture)
            await model.reload()
            #expect(model.entries.count == 1)
            let screen = SecretsScreen(model: model, directory: directory, sceneState: .foregroundInactive)
            let window = try Self.window(screen, style: style)
            defer { window.isHidden = true }
            try await Task.sleep(for: .seconds(1))
            let grant = try #require(model.entries.first?.grants.first)
            let agent = SecretPresentation.agent(grant) { directory.entry(agentID: $0) }
            let row = SecretGrantRow(grant: grant, agent: agent, isRevoking: false, revoke: {})
            #expect(row.accessibilityLabel == "A worker of ALE")
            if let renderPath {
                let output = URL(fileURLWithPath: renderPath, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try Self.export(
                    window, bounds: window.bounds, name: "worker-grant-\(style == .dark ? "dark" : "light")",
                    directory: output)
            }
        }
    }

    private static func listBody(_ entries: [SecretListEntry]) throws -> String {
        let rows: [[String: Any]] = entries.map { entry in
            var row: [String: Any] = [
                "name": entry.name, "kind": entry.kind, "incarnation": entry.incarnation, "state": entry.state,
                "flow_grants": entry.flowGrants.map { grant -> [String: Any] in
                    var row: [String: Any] = [
                        "grant_id": grant.grantID, "duration": "version",
                        "flow": ["flow_id": grant.flowID, "version": grant.version, "install_id": grant.installID],
                    ]
                    if !grant.methods.isEmpty { row["methods"] = grant.methods }
                    if let used = grant.lastUsedMillis { row["last_use_ms"] = used }
                    return row
                },
                "grants": entry.grants.map { grant -> [String: Any] in
                    ["grant_id": grant.grantID,
                     "scope": ["owner": grant.scope.owner, "kind": grant.scope.kind, "ref": grant.scope.ref],
                     "coverage": grant.coverage, "duration": grant.duration]
                },
            ]
            switch entry.scope {
            case let .apiKey(host, path, location):
                row["host"] = host
                row["path_prefix"] = path
                row["location"] = location
            case let .siteLogin(origin): row["origin"] = origin
            case let .extended(scope):
                switch scope {
                case let .apiKey(rules, location):
                    row["rules"] = rules.map { ["host": $0.host, "path_prefix": $0.pathPrefix] }
                    row["location"] = location
                case let .siteLogin(origins): row["origins"] = origins
                }
            case let .localProgram(scope):
                row["program"] = "sudo"
                row["use"] = "sudo_password"
                row["targets"] = scope.users.map { ["user": $0] }
            case .unreadable: break
            }
            return row
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["secrets": rows]), as: UTF8.self)
    }

    private func names(_ query: String) -> [String] {
        SecretPresentation.filter(Self.entries, query: query).map(\.name)
    }

    private static let incarnation = "0123456789abcdef0123456789abcdef"
    private static var entries: [SecretListEntry] {
        [
            api("github-api", host: "api.github.com", path: "/repos/cortexkit", grants: grants),
            api("openai", host: "api.openai.com", path: "/v1"),
            api("stripe-payments", host: "api.stripe.com", path: "/v1/customers"),
            api("weather", host: "api.weather.com", path: nil),
            login("code-login", origin: "https://github.com"),
            login("travel-login", origin: "https://travel.example.com"),
        ]
    }

    private static func api(
        _ name: String, host: String, path: String?, grants: [SecretGrantSummary] = []
    ) -> SecretListEntry {
        SecretListEntry(
            name: name, kind: "agent_api_key", incarnation: incarnation, state: "active",
            scope: .apiKey(host: host, pathPrefix: path, location: "authorization_bearer"), grants: grants)
    }

    private static func login(_ name: String, origin: String) -> SecretListEntry {
        SecretListEntry(
            name: name, kind: "site_login", incarnation: incarnation, state: "active",
            scope: .siteLogin(origin: origin), grants: [])
    }

    private static var grants: [SecretGrantSummary] {
        [
            SecretGrantSummary(
                grantID: "01HF7YB0000000000000000001",
                scope: .init(owner: "reserved:prefrontal", kind: "head", ref: "H"),
                coverage: "agent_and_workers", duration: "permanent",
                expiresAtMillis: nil, lastUsedMillis: nil),
            SecretGrantSummary(
                grantID: "01HF7YB0000000000000000002",
                scope: .init(owner: "reserved:prefrontal", kind: "worker", ref: "W"),
                coverage: "scope", duration: "permanent", expiresAtMillis: nil, lastUsedMillis: nil),
        ]
    }

    private static func model(_ fixture: SecretSessionFixture) -> SecretsViewModel {
        SecretsViewModel(home: .fixed(
            session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "home-mac"))
    }

    private static func home(model: SecretsViewModel, tab: SignInsHome.Tab = .signIns, query: String = "",
                             close: @escaping () -> Void = {}) -> SignInsHome {
        let list = UnifiedSignInsPage(model: UnifiedSignInsModel {
            .init(account: "fixture-account", accountVisit: ObjectIdentifier(SecretsRedesignTests.self), sources: [])
        }, navigator: ScreenNavigator(open: { _ in }, close: {}))
        return SignInsHome(signIns: list, tab: tab, makeSecrets: { onAdd in
            SecretsScreen(model: model, query: query, onAddActionChanged: onAdd, sceneState: .foregroundInactive)
        }, close: close)
    }

    private static func window(
        _ controller: UIViewController, style: UIUserInterfaceStyle, height: CGFloat? = nil
    ) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if let height { frame.size.height = height }
        window.frame = frame
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return window
    }
}
