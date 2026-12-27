import Testing
import UIKit
@testable import Alfonso

/// The full approval surfaces and deposit form at the phone's reading width.
@MainActor
@Suite(.serialized)
struct SecretMultiHostRenderTests {
    private static let rules: [[String: String]] = [
        ["host": "*.openai.azure.com", "path_prefix": "/openai"],
        ["host": "api.openai.com", "path_prefix": "/v1"],
        ["host": "uploads.openai.com", "path_prefix": ""],
    ]

    @Test func threeRulesIncludingAWildcard() async throws {
        try await renderUse("use-three-rules", kind: "agent_api_key", use: [
            "rules": Self.rules, "location": "authorization_bearer",
        ])
    }

    @Test func eightRulesFromTheSample() async throws {
        let object = try statementSample("secret-approval-v3", name: "local-eight-rules")
        try await renderUse("use-eight-rules", kind: "agent_api_key", use: #require(object["use"] as? [String: Any]))
    }

    @Test func fourOriginsFromTheSample() async throws {
        let object = try statementSample("secret-approval-v3", name: "local-four-origins")
        try await renderUse("use-four-origins", kind: "site_login", use: #require(object["use"] as? [String: Any]))
    }

    @Test func flowWithAnExtendedSecret() async throws {
        let expiry = Int64(Date().timeIntervalSince1970 * 1000) + 540_000
        let statement = try FlowSecretsSamples.statement { object in
            object["v"] = SecretFlowStatement.extendedTag
            object["request_expires_at_ms"] = expiry
            object["use"] = ["rules": Self.rules, "location": "authorization_bearer", "methods": ["GET", "POST"]]
        }
        var object = try FlowSecretsSamples.object { body in
            body["secrets"] = FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, statement)])
        }
        object["expiresAtMs"] = expiry
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
            let record = try ElicitationRecord(wire: object)
            store.apply(page: .init(records: [record], unreadable: []))
            #expect(FlowSecretsCard.body(record, members: store.secretVaultMembers) != nil)
            try await draw(ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
                sleep: { _ in try? await Task.sleep(for: .seconds(60)) }), name: "flow-extended", style: style)
        }
    }

    @Test func secretsPageWithSeveralHosts() async throws {
        let row: [String: Any] = ["name": "openai", "kind": "agent_api_key", "state": "active",
            "incarnation": "00000000000000000000000000000149", "rules": Self.rules,
            "location": "authorization_bearer", "grants": [], "flow_grants": []]
        let body = String(decoding: try SecretMultiHostVectors.canonical(["secrets": [row]]), as: UTF8.self)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(body))
            let model = SecretsViewModel(home: .fixed(session: fixture.session(),
                memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
            await model.reload()
            #expect(model.entries.count == 1)
            try await draw(SecretsScreen.navigation(SecretsScreen(model: model, sceneState: .foregroundInactive)), name: "secrets-hosts", style: style)
        }
    }

    @Test func depositWithThreeHosts() async throws {
        try await renderDeposit("deposit-three-hosts", disabled: false)
    }

    @Test func depositDisabledRefusal() async throws {
        try await renderDeposit("deposit-disabled", disabled: true)
    }

    private func statementSample(_ file: String, name: String) throws -> [String: Any] {
        let sample = try #require(SecretMultiHostVectors.cases(file).first { $0["case"] as? String == name })
        return try #require(sample["statement"] as? [String: Any])
    }

    private func renderUse(_ name: String, kind: String, use: [String: Any]) async throws {
        let expiry = Int64(Date().timeIntervalSince1970 * 1000) + 540_000
        let statement = try SecretUseSamples.statement { object in
            object["v"] = SecretUseStatement.extendedTag
            object["request_expires_at_ms"] = expiry
            object["secret"] = ["name": kind == "site_login" ? "provider-login" : "provider-key", "kind": kind,
                                "incarnation": "00000000000000000000000000000149"]
            object["use"] = use
        }
        var object = try SecretUseSamples.recordObject(items: [(SecretUseSamples.firstID, statement)])
        object["expiresAtMs"] = expiry
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
            let record = try ElicitationRecord(wire: object)
            store.apply(page: .init(records: [record], unreadable: []))
            let model = store.secretUseModel(for: record)
            model.chosenDuration = .hour
            #expect(SecretUseCard.items(record, members: store.secretVaultMembers).first?.readable != nil)
            try await draw(ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
                directory: SecretUseSamples.directory(creature: UIImage(systemName: "hare.fill")),
                sleep: { _ in try? await Task.sleep(for: .seconds(60)) }), name: name, style: style)
        }
    }

    private func renderDeposit(_ name: String, disabled: Bool) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            if disabled { await fixture.vault.script(.secretDeposit, .refusal("secret_multi_host_disabled", "permanent")) }
            let session = fixture.session()
            _ = await session.prepare()
            let model = SecretEntryModel(session: session, computerName: "Studio")
            model.name = "openai"
            model.host = "api.openai.com"
            model.pathPrefix = "/v1"
            model.additionalHosts = [.init(host: "*.openai.azure.com", pathPrefix: "/openai"),
                                     .init(host: "uploads.openai.com")]
            model.apiKey = disabled ? "test-only-key-01" : "test-only-key"
            if disabled {
                #expect(await model.store() == false)
                guard case let .failed(line, canRetry) = model.phase else { Issue.record("Expected refusal"); continue }
                #expect(line.text.contains("The vault can't save a key for several hosts yet."))
                #expect(!canRetry)
            }
            try await draw(SecretEntryScreen(model: model, shield: .never), name: name, style: style, height: 1_700)
        }
    }

    private func draw(_ view: UIViewController, name: String, style: UIUserInterfaceStyle, height: CGFloat = 1_500) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.2))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(bytes.count > 10_000)
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
        try bytes.write(to: url, options: .atomic)
        print("multi-host render: \(url.path)")
    }
}
