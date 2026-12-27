import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// Full-height images of the shipped card content at phone width. The same
/// views are hosted during tests even when no image output folder is requested.
@MainActor
@Suite(.serialized)
struct FlowCardStructureRenderTests {
    private static var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        return (environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"])
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test(arguments: ["update", "install", "update-with-warning"])
    func fullHeightCard(_ variant: String) async throws {
        var object = try FlowCardStructureSamples.object(variant == "install" ? "install" : "update")
        if variant == "update" { object.removeValue(forKey: "warnings") }
        let record = try ElicitationRecord(wire: object)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())])
        #expect(store.canAnswer(record))
        let phone = try ApprovalPageTests.Phone(record, at: 1_800_000_000_000)
        try await render(variant, content: phone.view)
    }

    @Test func signedFlowKeepsItsHeaderAndStructuredComparison() async throws {
        var object = try ConsentCardExplanationSamples.flowSecretsCard()
        let update = try FlowCardStructureSamples.object()
        let comparison = try #require(update["comparison"] as? [String: Any])
        object["changes"] = ["label": "What the author says changed", "text": try #require(comparison["note"] as? String)]
        object["comparison"] = update["comparison"]
        object["warnings"] = update["warnings"]
        let record = try ElicitationRecord(wire: object)
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        #expect(FlowSecretsCard.body(record, members: .oneFakeVault) != nil)
        let card = FlowSecretsCardView(store: store, record: record, computerName: "Studio")
        try await render("signed-flow-comparison", content: card)
    }

    @Test func signedFlowComparisonReplacesChangesButKeepsExplanation() throws {
        var object = try ConsentCardExplanationSamples.flowSecretsCard()
        let update = try FlowCardStructureSamples.object()
        object["comparison"] = update["comparison"]
        let comparison = try #require(update["comparison"] as? [String: Any])
        object["changes"] = ["label": "What the author says changed", "text": try #require(comparison["note"] as? String)]
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        func height(_ object: [String: Any]) throws -> CGFloat {
            let record = try ElicitationRecord(wire: object)
            let card = FlowSecretsCardView(store: store, record: record, computerName: "Studio")
            card.refreshContent()
            return card.sizeThatFits(CGSize(width: 402, height: 12_000)).height
        }
        var withoutChanges = object
        withoutChanges.removeValue(forKey: "changes")
        // A repeated fallback note must occupy no space once the comparison is drawn.
        #expect(try height(object) == height(withoutChanges))
        var withoutExplanation = object
        withoutExplanation.removeValue(forKey: "explanation")
        #expect(try height(object) > height(withoutExplanation))
        object.removeValue(forKey: "comparison")
        withoutChanges.removeValue(forKey: "comparison")
        #expect(try height(object) > height(withoutChanges))
    }

    @Test func statementKeyUsesPrecedeCapabilitiesInServedOrder() throws {
        let first = FlowSecretsSamples.firstID
        let second = FlowSecretsSamples.secondID
        let third = FlowSecretsSamples.requestID(3)
        func connection(id: String, name: String, provider: String) throws -> Data {
            try FlowSecretsSamples.statement { statement in
                statement["v"] = "ck-secret-flow-connect-statement/v1"
                statement["request_id"] = id
                statement["secret"] = nil
                statement["connect"] = ["connect_ref": "flow:\(name)", "name": name, "provider": provider]
            }
        }
        let savedKey = try FlowSecretsSamples.statement { statement in
            statement["v"] = "ck-secret-flow-credential-statement/v1"
            statement["request_id"] = second
            statement["secret"] = nil
            statement["credential"] = ["id": "apikey:example:team", "incarnation": "bound-test", "name": "team"]
        }
        var object = try FlowSecretsSamples.object { body in
            body["secrets"] = try FlowSecretsSamples.entries([
                (third, connection(id: third, name: "zeta", provider: "other-provider")),
                (second, savedKey),
                (first, connection(id: first, name: "alpha", provider: "alpha")),
            ])
        }
        try addStructuredSections(to: &object)
        let record = try ElicitationRecord(wire: object)
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        let body = try #require(FlowSecretsCard.body(record, members: store.secretVaultMembers))
        let card = FlowSecretsCardView(store: store, record: record, computerName: "Studio")
        try expectKeySection(card, flow: body.flow.flowID, keyName: "team", keyKind: "Saved key: apikey:example:team")
    }

    @Test func grantKeyUsesPrecedeCapabilitiesInServedOrder() async throws {
        typealias S = FlowInstallGrantsSamples
        var object = try S.result(S.mixed, "get")
        try S.editEntries(&object) { entries in
            let grant = try #require(entries.first { $0["grant"] != nil })
            let connection = try #require(entries.first { $0["statement_b64url"] != nil })
            let bytes = try S.decoded(connection["statement_b64url"])
            var statement = try S.object(try JSONSerialization.jsonObject(with: bytes))
            func entry(id: String, name: String, provider: String) throws -> [String: Any] {
                statement["request_id"] = id
                statement["connect"] = ["connect_ref": "flow:\(name)", "name": name, "provider": provider]
                let bytes = try #require(SecretCanonicalJSON.encode(statement))
                return ["request_id": id, "statement_b64url": Base64URL.encode(bytes)]
            }
            entries = try [entry(id: FlowSecretsSamples.secondID, name: "zeta", provider: "other-provider"), grant,
                           entry(id: FlowSecretsSamples.firstID, name: "alpha", provider: "alpha")]
        }
        try addStructuredSections(to: &object)
        let h = try await FlowGrantsHarness.make(S.mixed, card: object)
        let body = try #require(h.store.flowInstallGrants(h.record))
        let card = FlowSecretsCardView(store: h.store, record: h.record, computerName: "Studio")
        try expectKeySection(card, flow: body.flow.flowID, keyName: "credential:apikey:openai", keyKind: "Saved key")
    }

    private func addStructuredSections(to object: inout [String: Any]) throws {
        let update = try FlowCardStructureSamples.object()
        object["warnings"] = update["warnings"]
        object["comparison"] = update["comparison"]
        object["capabilities"] = try FlowCardStructureSamples.object("install")["capabilities"]
    }

    private func expectKeySection(_ card: FlowSecretsCardView, flow: String, keyName: String, keyKind: String) throws {
        let rows = card.rows().map { UIKitComparison.visibleTexts(in: $0) }
        let coverage = "Approval covers all the key uses below. This version can run only after the vault allows them all."
        let sections = ["Install \(flow)", FlowCardStructureSamples.warnings[0], "WHAT CHANGED", coverage, "WHAT IT CAN DO"]
        for (row, marker) in zip(rows.prefix(sections.count), sections) {
            #expect(row.contains(marker), "Missing \(marker) in \(row)")
        }
        let keys = try #require(rows.first { $0.contains(coverage) })
        let ordered = [coverage, "KEY ACCESS FOR THIS VERSION", "zeta", "Connection", "Provider: other-provider",
                       keyName, keyKind, "alpha", "Connection"]
        var remaining = keys[...]
        for marker in ordered {
            let index = try #require(remaining.firstIndex(of: marker), "Missing \(marker) in the expected key use order")
            remaining = remaining.suffix(from: keys.index(after: index))
        }
        #expect(!keys.contains("Provider: alpha"))
    }

    private func render(_ name: String, content: UIScrollView) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let host = ApprovalCardTestHost(content)
            host.overrideUserInterfaceStyle = style
            let height: CGFloat
            if let card = content as? ApprovalCardBody {
                card.refreshContent()
                height = ceil(card.sizeThatFits(CGSize(width: 402, height: 12_000)).height)
            } else {
                content.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
                content.layoutIfNeeded()
                height = ceil(content.contentSize.height)
            }
            #expect(height > 700 && height < 12_000)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(png.count > 10_000)
            guard let folder = Self.folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try png.write(to: file, options: .atomic)
            print("flow card structure render: \(file.path)")
        }
    }
}
