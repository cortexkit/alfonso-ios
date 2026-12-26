import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Report-only decode check for a module-made PNG artifact, as the shipped
/// phone reads it. The three samples are copied byte for byte from the
/// prefrontal repository's tagged `artifact-module-maker-v1` set and pinned
/// here by their SHA256SUMS digests. Each sample is decoded through the live
/// client's own path (`FedManagementClient.decodeReply`) and then the app's
/// production request functions and row models. Nothing here changes app code.
///
/// The producer stands generated ids in with markers after checking the
/// replies (`<inline-artifact>`, `<stream-artifact>`, `<owner-agent>`). The
/// markers are already wire-shaped strings, and the tagged files carry an
/// integer `created_at`, so every sample decodes exactly as served. The
/// fixture files themselves are untouched.
@MainActor
struct ArtifactModuleMakerVectorTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/artifact-module-maker-v1")

    static let pinnedDigests = [
        "get-inline.json": "fc0e0e17ac8fef4300c50dbcd81e4d58d77de93b5ed16c680c44d332b571a3eb",
        "get-stream.json": "340f89629e6cb893954b2ad363587981547cbe309ff03d05ec35efdaff9bf768",
        "list.json": "b83070ae39f74d72cf8a888ce61d7d2152556994248a104c9247ccef514c3c1b",
    ]

    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The sample's raw file bytes, checked against its pinned digest.
    static func fileBytes(_ name: String) throws -> Data {
        let data = try Data(contentsOf: fixtures.appendingPathComponent(name))
        #expect(Self.hex(data) == pinnedDigests[name], "\(name) changed")
        return data
    }

    /// A sample's served reply, as the transport hands it to `decodeReply`:
    /// the sample's `reply` member, which is already the `result` envelope.
    static func replyBody(_ name: String) throws -> Data {
        let object = try #require(try JSONSerialization.jsonObject(with: fileBytes(name)) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: try #require(object["reply"]))
    }

    /// The 1px PNG the earlier `artifact-reader-v1/read-image.json` sample
    /// serves, reused here only to show what the reader draws for bytes behind
    /// an `image/png` summary. The module-maker samples carry metadata, not
    /// bytes, so no byte transfer of these artifacts is asserted.
    static let probePNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z/D/PwAG/gL+DHWJ3gAAAABJRU5ErkJggg==")!

    // MARK: list.json (`artifact.list_for_user`)

    /// The list row decodes and shows the module-made image: title
    /// `pixel.png`, kind line `PNG · 69 bytes`, `photo` symbol, opening as the
    /// artifact. `madeBy` rides along in the reply and is ignored.
    @Test func theModuleMadeImageListsAsAPhotoRow() throws {
        let body = try Self.replyBody("list.json")
        let raw = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let result = try #require(raw["result"] as? [String: Any])
        let items = try #require(result["items"] as? [[String: Any]])
        #expect(items.count == 1)
        // `madeBy` is present on the wire and has no home in the app's model.
        #expect(items.first?["madeBy"] as? String == "colliculus")

        let page = try JSONDecoder().decode(AgentArtifactPage.self, from: FedManagementClient.decodeReply(
            body: body, method: FedOperation.artifactListForUser.rawValue))
        let item = try #require(page.items.first)
        #expect(page.items.count == 1)
        #expect(item.artifactId == "<inline-artifact>")
        #expect(item.title == "pixel.png")
        #expect(item.kind == "file" && item.mime == "image/png")
        #expect(item.byteCount == 69 && item.sealed == true)
        #expect(item.originKind == .published)
        #expect(item.copies == [AgentArtifactCopy(artifactId: "<inline-artifact>")])

        let row = AgentArtifactMerge.row(for: item)
        #expect(row.id == "artifact:<inline-artifact>")
        #expect(row.title == "pixel.png")
        #expect(row.kind == .image)
        #expect(row.detail == "PNG · 69 bytes")
        #expect(AgentPageTab.symbol(row.kind) == "photo")
        #expect(row.opening == .artifact(id: "<inline-artifact>", askID: nil))
        #expect(AgentPageTab.opens(row))
        #expect(!row.opensAsPage, "only a sealed HTML file opens as a page")
    }

    // MARK: get-inline.json and get-stream.json (`artifact.get`)

    @Test(arguments: [
        ("get-inline.json", "<inline-artifact>", "pixel.png", 69),
        ("get-stream.json", "<stream-artifact>", "tiles.png", 117),
    ])
    func aModuleMadeGetOpensAsAnImage(name: String, id: String, title: String, bytes: Int) async throws {
        let summary = try await Self.summary(name, id: id)
        #expect(summary.id == id)
        #expect(summary.title == title)
        #expect(summary.kind == "file")
        #expect(summary.mime == "image/png")
        #expect(summary.byteCount == bytes)
        #expect(summary.url == nil)
        #expect(summary.byteCount ?? 0 <= DocumentRead.largestShown)

        // The same classification the Artifacts tab uses for its rows.
        #expect(AgentArtifactKind.ofArtifact(kind: summary.kind, mime: summary.mime, title: summary.title) == .image)
        #expect(AgentPageTab.symbol(.image) == "photo")
        #expect(AskDetailView.isImage(mime: summary.mime))
        #expect(AskDetailView.attachmentIcon(for: summary.mime, title: summary.title) == "photo")

        // What the reader draws for bytes behind this type: an image page.
        // The samples carry metadata, not bytes, so the bytes are a probe PNG.
        #expect(DocumentReading.of(mime: summary.mime, title: summary.title,
                                   data: Self.probePNG, digest: "") == .image(Self.probePNG))
    }

    /// `madeBy` is on the wire for both gets and neither fails because of it.
    @Test(arguments: ["get-inline.json", "get-stream.json"])
    func madeByIsIgnoredNotRefused(name: String) throws {
        let decoded = try FedManagementClient.decodeReply(
            body: Self.replyBody(name), method: FedOperation.artifactGet.rawValue)
        let object = try #require(try JSONSerialization.jsonObject(with: decoded) as? [String: Any])
        #expect(object["madeBy"] as? String == "colliculus")
    }

    // MARK: Support

    /// The production `artifact.get` read (`artifactSummary`) against this
    /// sample's reply, served through the live client's reply decoding.
    static func summary(_ name: String, id: String) async throws -> ArtifactSummary {
        let body = try Self.replyBody(name)
        let client = ModuleMakerReplies(body)
        let summary = try await client.artifactSummary(id: id)
        let requests = await client.requests
        #expect(requests.map(\.method) == [FedOperation.artifactGet.rawValue])
        #expect(requests.first?.params["artifact_id"] as? String == id)
        return summary
    }
}

/// Answers `artifact.get` with one sample's reply, decoded the way the live
/// client decodes it, and records each call's method and params.
private actor ModuleMakerReplies: ManagementClient {
    let reply: Data
    private(set) var requests: [(method: String, params: [String: any Sendable])] = []

    init(_ reply: Data) {
        self.reply = reply
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append((method: method, params: params))
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}
