import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct SecretLocalUseRenderTests {
    @Test func sudoCard() async throws { try await card(index: 0, name: "sudo") }
    @Test func forwardedSudoCard() async throws { try await card(index: 1, name: "sudo-forwarded") }
    @Test func sshCard() async throws { try await card(index: 2, name: "ssh") }
    @Test func gitOverSSHCard() async throws {
        try await card(index: 3, name: "git-over-ssh") { object in
            object["command"] = "ssh -p 22 alice@127.0.0.1 'git-upload-pack '\\''/srv/git/project.git'\\'''"
        }
    }
    @Test func unreadableCardIsDeclineOnly() async throws {
        try await card(index: 0, name: "unreadable", readable: false) { object in object["unknown"] = "hidden" }
    }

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

    private func card(index: Int, name: String, readable: Bool = true,
                      edit: (inout [String: Any]) -> Void = { _ in }) async throws {
        var object = try SecretLocalVectors.statement(index)
        let expiry = Int64(Date().timeIntervalSince1970 * 1000) + 540_000
        object["request_expires_at_ms"] = expiry
        edit(&object)
        let bytes = try SecretLocalVectors.canonical(object)
        let id = try #require(object["request_id"] as? String)
        let subject: [String: Any] = (object["agent_id"] as? String).map {
            ["agentId": $0, "headAgentId": $0, "label": $0]
        } ?? ["label": "A Fonso"]
        var wire = try SecretUseSamples.recordObject(items: [(id, bytes)], subject: subject)
        wire["expiresAtMs"] = expiry
        wire["title"] = "Untrusted card title must not be displayed"
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            let clients = [SecretFakeVault(computerID: "home", memberID: SecretLocalVectors.members.memberIDs[0]),
                           SecretFakeVault(computerID: "asking", memberID: SecretLocalVectors.members.memberIDs[1])]
            let store = ElicitationStore(clients: clients, makeSecretSession: { client in
                fixture.session(over: client as? SecretFakeVault)
            })
            var record = try ElicitationRecord(wire: wire)
            record.computer = index % 2
            store.apply(page: .init(records: [record], unreadable: []))
            let items = SecretUseCard.items(record, members: store.secretVaultMembers)
            #expect((items.first?.readable != nil) == readable)
            let model = store.secretUseModel(for: record)
            #expect((model.allowBlocker(record, items: items, nowMillis: expiry - 1) == nil) == readable)
            if index < 2 && readable { #expect(model.offeredDurations(items) == [.once]) }
            if name == "git-over-ssh" { #expect(items.first?.statement?.localUse?.isGitOverSSH == true) }
            try await draw(ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio", "Travel"],
                sleep: { _ in try? await Task.sleep(for: .seconds(60)) }), name: name, style: style)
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
