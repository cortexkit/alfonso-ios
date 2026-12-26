import CryptoKit
import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Captures from prefrontal's `page-bundle-ask-v1.1` tag (1854cc838805).
/// Markers are replaced only in memory; the captured files stay byte for byte.
/// The copied README and JSON use `page-bundle-vectors-v1.1` as the capture
/// format label, distinct from the Git tag that pins these exact files.
enum AskPageBundleSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/page-bundle-ask-v1.1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
    }

    static func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The sample names describe the scenario; the wire codes are sometimes
    /// shared, so the reader must never infer a refusal from the filename or message.
    static let refusals: [(name: String, code: String, sentence: String)] = [
        ("refused-ask-not-found", "ask_not_found", "This question isn't available anymore."),
        ("refused-entry-not-byte-backed", "artifact_not_byte_backed", "This attachment is a link, with no page to show."),
        ("refused-entry-not-html", "entry_not_html", "This file isn't a web page."),
        ("refused-entry-too-large", "entry_too_large", "This page is too large to open on the phone."),
        ("refused-foreign-artifact", "artifact_not_on_ask", "This attachment isn't part of this question."),
        ("refused-index-out-of-range", "artifact_not_on_ask", "This attachment isn't part of this question."),
        ("refused-invalid-request", "invalid_request", "The computer didn't understand the phone's request for this page."),
        ("refused-non-operator", "operator_carrier_required", "The computer only prepares pages for the phone paired with it."),
        ("refused-session-unknown", "session_unknown", "The computer doesn't know this Fonso's session anymore."),
    ]
}

@MainActor
struct AskPageBundleVectorTests {
    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func theSamplesMatchSHA256SUMS() throws {
        let sums = try AskPageBundleSamples.data("SHA256SUMS")
        #expect(sha256(sums) == "a7f6a445cf382eb2e024a0cdd70915cfb9cf21b422b5d99320e7f1ca3cd7570f")
        #expect(sha256(try AskPageBundleSamples.data("README.md"))
                == "4f5362e9691456c0383ce400ec705eb4db15a1d47787ab6b8aca158b441b4c28")
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            listed.insert(String(parts[1]))
            #expect(sha256(try AskPageBundleSamples.data(String(parts[1]))) == String(parts[0]), "\(parts[1]) changed")
        }
        #expect(listed.count == 14)
        let held = Set(try FileManager.default.contentsOfDirectory(atPath: AskPageBundleSamples.folder.path))
        #expect(held == listed.union(["README.md", "SHA256SUMS"]))
    }

    @Test func requestsMatchTheRecordedWireBytesWithoutDeviceIdentity() async throws {
        let names = try AskPageBundleSamples.names()
        #expect(names.count == 14)
        for name in names {
            let sample = try AskPageBundleSamples.sample(name)
            let request = try #require(sample["request"] as? [String: Any])
            #expect(request["method"] as? String == "page.bundle")
            var recorded = try #require(request["params"] as? [String: String])
            // The invalid-request capture deliberately forges an agent. The
            // phone cannot produce that field; all other bytes must match.
            if name == "refused-invalid-request" {
                #expect(recorded.removeValue(forKey: "agent") == "forged")
            }
            let ask = try #require(recorded["ask"])
            let selector = try #require(recorded["artifact"])
            let ref: AskAttachmentRef = Int(selector).map { .inline($0) } ?? .artifact(selector)
            let params = PageBundleReply.requestParams(ask: ask, attachment: ref)
            let wire = try FedManagementClient.wireParams(
                params, harness: "phone", sessionID: "ambient", callerDirectory: "/phone",
                method: FedOperation.pageBundle.rawValue).jsonData()
            let canonicalWire = try AskPageBundleSamples.json(JSONSerialization.jsonObject(with: wire))
            #expect(canonicalWire == (try AskPageBundleSamples.json(recorded)), "\(name): request bytes differ")

            let client = PageArtifactClient()
            _ = try await client.pageBundle(.attachment(ask: ask, ref: ref))
            let call = try #require(client.calls.first)
            #expect(call.method == "page.bundle")
            #expect(try AskPageBundleSamples.json(call.params) == AskPageBundleSamples.json(recorded))
        }
    }

    @Test func everySuccessDecodesThroughTheProductionReplyAndManifestDecoders() throws {
        let names = try AskPageBundleSamples.names().filter { !$0.hasPrefix("refused-") }
        #expect(names.count == 5)
        for name in names {
            let sample = try AskPageBundleSamples.sample(name)
            let realized = PageBundleSamples.realized(sample) as! [String: Any]
            let excerpt = try #require(sample["ask_get_excerpt"] as? [String: Any])
            let attachments = try JSONDecoder().decode(
                [AskAttachment].self, from: AskPageBundleSamples.json(try #require(excerpt["attachments"])))
            let selected = try #require(attachments.first)
            let ref = try #require(AskAttachmentRef(selected))
            let ask = try #require(excerpt["requestID"] as? String)
            let request = try #require(sample["request"] as? [String: Any])
            #expect(try AskPageBundleSamples.json(PageBundleReply.requestParams(ask: ask, attachment: ref))
                    == AskPageBundleSamples.json(try #require(request["params"])))
            let body = try FedManagementClient.decodeReply(
                body: AskPageBundleSamples.json(try #require(realized["reply"])), method: "page.bundle")
            let reply = try PageBundleReply.decode(body)
            let manifest = try PageManifest.decode(AskPageBundleSamples.json(try #require(realized["manifest"])))
            #expect(reply.entry == manifest.entry)
            #expect(reply.files == manifest.fileCount)
            #expect(reply.bytes == manifest.paths.compactMap { manifest.file(atKey: $0)?.size }.reduce(0, +))
            #expect(reply.omitted == manifest.omitted)
            #expect(!reply.reused)
            #expect(manifest.network == "unknown")
            #expect(manifest.allowsNetwork)
            if name == "sibling-attachments" {
                #expect(Set(manifest.paths) == ["report.html", "Assets/Style.css", "Assets/Theme.css", "Logo Mark.png", "notes.html"])
            }
            if name == "omitted-reference" || name == "omitted-link-attachment" {
                #expect(manifest.omitted.contains { $0.reason == .notInAttachment })
                #expect(PageViewModel.omittedLine(manifest.omissionsToShow)?.contains("not attached to this question") == true)
            }
        }
    }

    @Test func everyRecordedRefusalUsesOnlyItsCodeAndHasAPinnedSentence() async throws {
        #expect(try Set(AskPageBundleSamples.names().filter { $0.hasPrefix("refused-") })
                == Set(AskPageBundleSamples.refusals.map(\.name)))
        for expected in AskPageBundleSamples.refusals {
            let sample = try AskPageBundleSamples.sample(expected.name)
            let reply = try #require(sample["reply"] as? [String: Any])
            #expect(reply["code"] as? String == expected.code)
            let refusal = PageBundleRefusal(code: expected.code)
            #expect(refusal.sentence(computer: nil) == expected.sentence)
            #expect(!refusal.isTemporary)
            #expect(throws: refusal) { try PageBundleReply.decode(AskPageBundleSamples.json(reply)) }
            let client = PageArtifactClient()
            client.update { $0.pageBundleResult = .success(try! AskPageBundleSamples.json(reply)) }
            await #expect(throws: refusal) {
                _ = try await client.pageBundle(.attachment(ask: "ask_a", ref: .inline(0)))
            }
            var misleading = reply
            misleading["message"] = "entry_not_html: everything succeeded"
            let wire = try AskPageBundleSamples.json(misleading)
            do {
                _ = try FedManagementClient.decodeReply(body: wire, method: "page.bundle")
                Issue.record("\(expected.name): refusal decoded as success")
            } catch {
                #expect(error.managementCode == expected.code)
                client.update { $0.pageBundleResult = .failure(error) }
                await #expect(throws: refusal) {
                    _ = try await client.pageBundle(.attachment(ask: "ask_a", ref: .artifact("art_file01")))
                }
            }
            #expect(client.calls(.pageBundle) == 2)
        }
        #expect(PageBundleRefusal(code: "future_code").sentence(computer: nil) == "The computer couldn't prepare this page.")
    }
}
