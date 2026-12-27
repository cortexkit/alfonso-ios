import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// Draws the actual card at phone width. Set TEST_RUNNER_MOCK_RENDER_DIR to
/// keep the light and dark PNGs; the card is hosted even without an output path.
@MainActor
@Suite(.serialized)
struct ConsentCardExplanationRenderTests {
    private static var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @Test func newVersionWithBothBlocks() async throws {
        try await render("new-version", object: genericCard())
    }

    @Test func firstVersionWithExplanationOnly() async throws {
        var object = try genericCard()
        object.removeValue(forKey: "changes")
        object["flowInstall"] = ["flow": "meadow-digest", "version": 1]
        object["title"] = "Approve Meadow Digest version 1"
        try await render("first-version", object: object)
    }

    @Test func oldCardWithoutAuthorText() async throws {
        var object = try genericCard()
        object.removeValue(forKey: "explanation")
        object.removeValue(forKey: "changes")
        try await render("old-card", object: object)
    }

    @Test func literalMarkupInAuthorText() async throws {
        var object = try genericCard()
        object["explanation"] = [
            "label": "What it does",
            "text": "Keep **bold** and [café](https://example.com) as typed.\n<b>Not HTML</b>",
        ]
        try await render("plain-text", object: object)
    }

    @Test func flowRequestingSecretsWithBothBlocks() async throws {
        try await render("flow-secrets", object: ConsentCardExplanationSamples.flowSecretsCard())
    }

    private func genericCard() throws -> [String: Any] {
        var object = try ConsentCardExplanationSamples.record()
        // Older card-text samples supply the existing sections below the
        // new author prose, so the render also shows the summary font.
        let directory = ConsentCardExplanationSamples.directory.deletingLastPathComponent()
            .appendingPathComponent("consent-card-text-v1")
        let bytes = try Data(contentsOf: directory.appendingPathComponent("flow-install-list-pending.json"))
        let result = try FedManagementClient.decodeReply(body: bytes, method: "consent.list_pending")
        let envelope = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let records = try #require(envelope["records"] as? [[String: Any]])
        let older = try #require(records.first)
        for key in ["preview", "source", "dryRunText", "facts"] {
            object[key] = older[key]
        }
        object["preview"] = ["label": "Summary", "text": "Send a daily summary of the agent's board, grouping open items by project."]
        object.removeValue(forKey: "expiresAtMs")
        return object
    }

    private func render(_ name: String, object: [String: Any]) async throws {
        let record = try ElicitationRecord(wire: object)
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_600)
            window.overrideUserInterfaceStyle = style
            let card: UIView = if record.isFlowInstallSecrets {
                FlowSecretsCardView(store: store, record: record, computerName: "Studio")
            } else {
                try #require(ApprovalPageTests.Phone(record).view)
            }
            let host = ApprovalCardTestHost(card)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(400))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(data.count > 10_000, "\(name) drew almost nothing")
            guard let folder = Self.folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file, options: .atomic)
            print("flow explanation render: \(file.path)")
        }
    }
}
