import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct SecretLocalUseRenderTests {
    @Test func secretsAndGrants() async throws {
        var listing = try SecretLocalVectors.object(SecretLocalVectors.object(SecretLocalVectors.pack()["list"])["json"])
        let offset = Int64(Date().timeIntervalSince1970 * 1000) - 1_700_000_000_000
        for field in ["secrets", "ssh_keys"] {
            var rows = try #require(listing[field] as? [[String: Any]])
            for index in rows.indices {
                var grants = try #require(rows[index]["grants"] as? [[String: Any]])
                for grant in grants.indices {
                    let expiry = try #require(grants[grant]["expires_at_ms"] as? Int64)
                    grants[grant]["expires_at_ms"] = expiry + offset
                }
                rows[index]["grants"] = grants
            }
            listing[field] = rows
        }
        let bytes = try SecretLocalVectors.canonical(listing)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            await fixture.vault.always(.secretList, .body(String(decoding: bytes, as: UTF8.self)))
            let model = SecretsViewModel(home: .fixed(session: fixture.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
            await model.reload()
            #expect(model.entries.count == 1 && model.sshKeys.count == 1)
            try await draw(SecretsScreen.navigation(SecretsScreen(model: model, sceneState: .foregroundInactive)), name: "secrets", style: style)
        }
    }

    @Test func sudoDepositForm() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            let model = SecretEntryModel(session: fixture.session(), computerName: "Studio")
            model.kind = .sudoPassword; model.name = "sudo"
            try await draw(SecretEntryScreen(model: model, shield: .never), name: "deposit", style: style)
        }
    }

    private func draw(_ view: UIViewController, name: String, style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 1800)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.2))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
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
        print("local-use render: \(url.path)")
    }
}
