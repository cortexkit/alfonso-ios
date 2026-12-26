import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

enum ConsentCardExplanationSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-card-explanations-v1")
    static let explanation = ElicitationRecord.AuthorText(
        label: "What the author says this flow does",
        text: "Meadow Digest reads the agent's board each morning.\nIt sends a short summary to the inbox, including café notes.")
    static let changes = ElicitationRecord.AuthorText(
        label: "What the author says changed",
        text: "Version 2 groups open items by project.\nIt no longer sends a second evening summary.")

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes(name)) as? [String: Any])
    }

    static func record(_ kind: String = "flow-install") throws -> [String: Any] {
        try #require(object("\(kind)-app-get")["result"] as? [String: Any])
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func flowSecretsCard() throws -> [String: Any] {
        // The reference screen freezes its clock at creation. Move both ends
        // of the nine-minute window together, including the nested requests.
        let created = Int64(Date().timeIntervalSince1970) * 1_000
        let expiry = created + 540_000
        var object = try FlowSecretsSamples.object { body in
            let entries = try #require(body["secrets"] as? [[String: Any]])
            body["secrets"] = try entries.map { original in
                var entry = original
                let encoded = try #require(entry["statement_b64url"] as? String)
                let bytes = try #require(Base64URL.decode(encoded))
                var statement = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                statement["request_expires_at_ms"] = expiry
                entry["statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
                return entry
            }
        }
        let author = try record()
        object["explanation"] = author["explanation"]
        object["changes"] = author["changes"]
        object["createdAtMs"] = created
        object["expiresAtMs"] = expiry
        return object
    }
}

/// Keeps the result-envelope decoder and the production get/list clients in
/// the replay path, just as a reply from the computer would be read.
private actor ExplanationReplayClient: ManagementClient {
    let envelope: Data
    init(_ envelope: Data) { self.envelope = envelope }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try FedManagementClient.decodeReply(body: envelope, method: method)
    }
}

@MainActor
struct ConsentCardExplanationTests {
    @Test func samplesMatchPinnedManifestAndExactCoverage() throws {
        let directory = ConsentCardExplanationSamples.directory
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentCardExplanationSamples.digest(manifest) == "5e799c2bc36cbc9bfe62e45ab67f11591a32e1ef9de0d9caac0fca068ff42104")
        var names = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            names.insert(name)
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(ConsentCardExplanationSamples.digest(bytes) == String(parts[0]), "\(name) changed")
        }
        #expect(names.count == 9)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == names.union(["SHA256SUMS"]))
    }

    @Test(arguments: ["flow-install", "package"])
    func getPreservesServedLabelsAndFullTexts(_ kind: String) async throws {
        let client = ExplanationReplayClient(try ConsentCardExplanationSamples.bytes("\(kind)-app-get"))
        let record = try #require(try await client.elicitation(id: "el_1"))
        #expect(record.kind == (kind == "package" ? "package" : "flow_install"))
        #expect(record.explanation == ConsentCardExplanationSamples.explanation)
        #expect(record.changes == ConsentCardExplanationSamples.changes)
        #expect(record.package?.script != nil || kind == "flow-install")
    }

    @Test(arguments: ["flow-install", "package"])
    func pendingListsKeepBothBlocksWithoutPackageBodies(_ kind: String) async throws {
        let client = ExplanationReplayClient(try ConsentCardExplanationSamples.bytes("\(kind)-app-list-pending"))
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.count == 1)
        let record = try #require(page.records.first)
        #expect(record.explanation == ConsentCardExplanationSamples.explanation)
        #expect(record.changes == ConsentCardExplanationSamples.changes)
        #expect(record.package?.script == nil)
        #expect(record.package?.manifestJSON == nil)
    }

    @Test(arguments: ["flow-install", "package"])
    func requestAndRequesterSamplesPreserveTheSameBlocks(_ kind: String) throws {
        let app = try ElicitationRecord(wire: ConsentCardExplanationSamples.record(kind))
        let request = try #require(ConsentCardExplanationSamples.object("\(kind)-request")["params"] as? [String: Any])
        let requesterEnvelope = try FedManagementClient.decodeReply(
            body: ConsentCardExplanationSamples.bytes("\(kind)-requester-get"), method: "consent.get")
        let requester = try #require(JSONSerialization.jsonObject(with: requesterEnvelope) as? [String: Any])
        // The phone reads app records, not the requester's snake_case record.
        // Only these two block shapes are shared between those surfaces.
        for object in [request, requester] {
            let explanation = try #require(object["explanation"] as? [String: String])
            let changes = try #require(object["changes"] as? [String: String])
            #expect(explanation == ["label": app.explanation?.label ?? "", "text": app.explanation?.text ?? ""])
            #expect(changes == ["label": app.changes?.label ?? "", "text": app.changes?.text ?? ""])
        }
    }

    @Test(arguments: ["flow-install", "package"])
    func absentBlocksStayAbsentOnGetAndList(_ kind: String) async throws {
        for present in [Set<String>(), ["explanation"], ["changes"]] {
            var object = try ConsentCardExplanationSamples.record(kind)
            for key in ["explanation", "changes"] where !present.contains(key) {
                object.removeValue(forKey: key)
            }
            let getClient = ExplanationReplayClient(ConsentFixture.data(["result": object]))
            let get = try #require(try await getClient.elicitation(id: "el_1"))
            let listClient = ExplanationReplayClient(ConsentFixture.data([
                "result": ["records": [object], "revision": "without-author-text"],
            ]))
            let list = try #require(try await listClient.pendingConsents().page?.records.first)
            for record in [get, list] {
                #expect(record.explanation == (present.contains("explanation") ? ConsentCardExplanationSamples.explanation : nil))
                #expect(record.changes == (present.contains("changes") ? ConsentCardExplanationSamples.changes : nil))
            }
        }
    }

    @Test func fullEightKiBTextKeepsWhitespaceAndNewlines() throws {
        let text = "\n café\n" + String(repeating: "x", count: 8_192 - "\n café\n".utf8.count)
        var object = try ConsentCardExplanationSamples.record()
        object["explanation"] = ["label": "What it does", "text": text]
        object["changes"] = ["label": "What changed", "text": text]
        let record = try ElicitationRecord(wire: object)
        #expect(record.explanation?.text == text)
        #expect(record.changes?.text == text)
        #expect(record.explanation?.text.utf8.count == 8_192)
    }

    @Test func authorTextShowsMarkupCharactersLiterally() throws {
        let prose = "Keep **bold** and [café](https://example.com) as typed.\n<b>Not HTML</b>"
        let block = ElicitationAuthorTextBlock.views(.init(label: "What it does", text: prose))
        func text(in view: UIView) -> ApprovalLiteralText? {
            (view as? ApprovalLiteralText) ?? view.subviews.lazy.compactMap { text(in: $0) }.first
        }
        let literal = try #require(text(in: block))
        #expect(literal.text == prose)
        #expect(literal.isSelectable && !literal.isEditable)
        #expect((0..<literal.attributedText.length).allSatisfy { literal.attributedText.attribute(.link, at: $0, effectiveRange: nil) == nil })
    }

    @Test func flowRequestingSecretsKeepsAuthorText() async throws {
        let object = try ConsentCardExplanationSamples.flowSecretsCard()
        let client = ExplanationReplayClient(ConsentFixture.data(["result": object]))
        let id = try #require(object["elicitationId"] as? String)
        let record = try #require(try await client.elicitation(id: id))
        #expect(record.isFlowInstallSecrets)
        #expect(record.explanation == ConsentCardExplanationSamples.explanation)
        #expect(record.changes == ConsentCardExplanationSamples.changes)
        let body = try #require(FlowSecretsCard.body(record, members: .oneFakeVault))
        #expect(body.items.count == 2)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/FlowSecretsCardView.swift"), encoding: .utf8)
        let positions = try ["ApprovalUI.header(heading)", "rows.append(keySection(secrets))", "if let changes = record.changes",
                             "if let explanation = record.explanation", "if let outcome = outcomeSection()"].map {
            try #require(source.range(of: $0)?.lowerBound)
        }
        #expect(positions == positions.sorted())
    }

    @Test func authorBlocksPrecedeSummaryAndKeepLiteralText() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let card = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/ElicitationCardView.swift"), encoding: .utf8)
        let markers = ["headerSection", "if let changes = record.changes", "if let explanation = record.explanation", "if let preview = record.preview"]
        let positions = try markers.map { marker in try #require(card.range(of: marker)?.lowerBound) }
        #expect(positions == positions.sorted())
        #expect(card.contains("ElicitationAuthorTextBlock.explanation(explanation, expanded: explanationExpanded"))
        let previewStart = try #require(card.range(of: "private func previewSection")?.lowerBound)
        let previewEnd = try #require(card.range(of: "private func dryRunSection")?.lowerBound)
        let preview = String(card[previewStart..<previewEnd])
        #expect(preview.contains("ApprovalUI.selectable(previewExpanded ? preview.text : excerpt.text)"))
        #expect(preview.contains("ElicitationCardPresentation.previewExcerpt(preview.text)"))
        #expect(preview.contains("if excerpt.truncated"))
        let structured = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/ElicitationStructuredSections.swift"), encoding: .utf8)
        #expect(card.contains("ApprovalHorizontalSource(code.text)") && structured.contains(".monospacedSystemFont(ofSize: 13, weight: .regular)"), "source stays monospaced")
        let block = try String(contentsOf: root.appendingPathComponent("Alfonso/Elicitations/ElicitationAuthorTextBlock.swift"), encoding: .utf8)
        #expect(block.contains("ApprovalUI.block(block.label, [ApprovalUI.selectable(block.text)])"))
        #expect(!block.contains("lineLimit"))
        #expect(!block.contains("DisclosureGroup"))
        #expect(!block.contains("previewExcerpt"))
    }
}
