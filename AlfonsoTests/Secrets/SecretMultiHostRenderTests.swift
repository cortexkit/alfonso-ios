import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Secrets page and deposit form at the phone's reading width.
@MainActor
@Suite(.serialized)
struct SecretMultiHostRenderTests {
    private static let rules: [[String: String]] = [
        ["host": "*.openai.azure.com", "path_prefix": "/openai"],
        ["host": "api.openai.com", "path_prefix": "/v1"],
        ["host": "uploads.openai.com", "path_prefix": ""],
    ]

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
