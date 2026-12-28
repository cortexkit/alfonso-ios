import CryptoKit
import Foundation
import SignedKit
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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
        #expect(ConsentCardExplanationSamples.digest(manifest) == "90f972f23019656d6fedd27bd4327eabb7ec3b48c79a24e5ce4d6f4a964afaf3")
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
        var wire = try ConsentCardExplanationSamples.record()
        wire["preview"] = ["label": "Summary", "text": prose]
        let phone = try ApprovalPageTestsHelpers.Phone(ConsentFixture.data(wire))
        func text(in view: UIView) -> ApprovalLiteralText? {
            if let literal = view as? ApprovalLiteralText, literal.text == prose { return literal }
            return view.subviews.lazy.compactMap { text(in: $0) }.first
        }
        let literal = try #require(text(in: phone.view))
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
        let data = ConsentFixture.data(object)
        let phone = try ApprovalPageTestsHelpers.Phone(data, vault: SignedSample.home(object))
        guard case let .install(install)? = phone.page?.signed?.facts else {
            Issue.record("The approval page did not read an install"); return
        }
        #expect(install.requests.count == 2)
        let lines = UIKitComparison.visibleTexts(in: phone.view)
        let explanation = try #require(lines.firstIndex(of: ConsentCardExplanationSamples.explanation.text))
        let changes = try #require(lines.firstIndex(of: ConsentCardExplanationSamples.changes.text))
        for request in install.requests {
            let name: String = switch request.wants {
            case let .secret(name, _), let .savedKey(name, _, _), let .connection(name, _, _): name
            }
            let item = try #require(lines.firstIndex(of: VisibleCodes.display(name)))
            #expect(item < min(explanation, changes))
        }
    }

    @Test func authorBlocksPrecedeSummaryAndKeepLiteralText() throws {
        let root = TestFolders.repository
        let card = try String(contentsOf: root.appendingPathComponent("Alfonso/Approvals/ApprovalPageView.swift"), encoding: .utf8)
        let markers = ["private func whatBlocks", "if let changes = what.changes", "if let explanation = what.explanation", "if let preview = what.preview"]
        let positions = try markers.map { marker in try #require(card.range(of: marker)?.lowerBound) }
        #expect(positions == positions.sorted())
        #expect(card.contains("ApprovalExplanation(body.string, spoken: body.spoken, expanded: expanded.contains(\"explanation\")"))
        #expect(card.contains("labeledBlock(\"preview\", preview)") && card.contains("let label = draw(one.label), body = draw(one.text)"))
        #expect(card.contains("ApprovalHorizontalSource(source.text.text)"), "source has its monospaced rendering")
        #expect(card.contains("ApprovalUI.block(label.string, [body.speaking(ApprovalUI.selectable(body.string))], spokenTitle: label.spoken)"))
    }
}
