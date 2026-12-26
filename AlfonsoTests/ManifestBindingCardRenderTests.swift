import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct ManifestBindingCardRenderTests {
    @Test func repositoryApprovalAndUnreadableAtPhoneWidth() async throws {
        let directory = AgentCreatureDirectory()
        let creature = UIGraphicsImageRenderer(size: CGSize(width: 38, height: 38)).image { _ in
            UIImage(systemName: "hare.fill")?.withTintColor(.systemTeal, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 0, y: 0, width: 38, height: 38))
        }
        directory.update([.init(agentID: "agent_4444444444444444", name: "Alfonso", harness: "test",
                                session: "test", creature: creature)])
        for name in ["phone-get", "phone-refuse-mismatch", "allowed", "declined", "expired", "withdrawn", "approved-closed", "unconfirmed", "answer-owed", "approving", "answering", "superseded"] {
            let helper = ManifestBindingSecurityTests()
            var record = try ManifestCardSamples.record(name == "phone-refuse-mismatch" ? name : "phone-get")
            if ["allowed", "declined", "approved-closed"].contains(name) {
                record = try helper.answered(name == "allowed" ? "allow" : "decline")
            }
            if name == "expired" || name == "withdrawn" {
                var raw = try ManifestCardSamples.rawCard(); raw["state"] = name
                record = try ElicitationRecord(wire: raw)
            }
            let client = ManifestCardTestClient()
            let store = ManifestBindingCardTests().setup(clients: [client])
            let model = store.manifestBindingModel(for: record)
            model.computerNames = ["Home One"]
            if ["allowed", "approved-closed", "answer-owed", "answering"].contains(name) { model.restore(try helper.entry()) }
            if name == "unconfirmed" { model.block() }
            if name == "superseded" {
                await ManifestBindingCardTests().scriptHome(client)
                await client.vault.script(.manifestApprove, .refusal("superseded", "permanent"))
                await model.allow(record, store: store)
                #expect(model.offersDecline && !model.offersAllow)
            }
            let gate = SecretTestGate()
            var held: Task<Void, Never>?
            if name == "approving" {
                await ManifestBindingCardTests().scriptHome(client)
                await client.vault.hold(.secretHome, on: gate)
                held = Task { await model.allow(record, store: store) }
            } else if name == "answering" {
                await client.vault.hold(.consentAnswer, on: gate)
                held = Task { await model.answer(record, store: store) }
            }
            if held != nil { await gate.waitUntilEntered() }
            for style in [UIUserInterfaceStyle.light, .dark] {
                let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_100)
                window.overrideUserInterfaceStyle = style
                let host = ApprovalCardTestHost(ManifestBindingCardView(store: store, record: record, directory: directory,
                    computerNames: ["Home One"], clock: { ManifestCardSamples.now }))
                window.rootViewController = host
                window.makeKeyAndVisible()
                try await Task.sleep(for: .milliseconds(400))
                host.view.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = 3
                let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                window.isHidden = true
                #expect(data.count > 10_000)
                let env = ProcessInfo.processInfo.environment
                if let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
                    try data.write(to: url, options: .atomic)
                    print("repository approval render: \(url.path)")
                }
            }
            await gate.release()
            await held?.value
        }
    }

}
