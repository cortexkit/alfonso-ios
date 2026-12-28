import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The stamp on a stored assistant message: `richUi` with a dialect and a
/// catalog digest, with the row's own `network` beside it. Occipital serves
/// `richUi: {dialect, catalogDigest}` on assistant rows (see
/// `broca_entries.rs`, which builds exactly that shape) and the store-time
/// network in the row's `network` field (see the tagged sample
/// `phone-session-facts-v2/newest-page-network.json`, which serves
/// `"network": "yes"|"no"|"unknown"` on every row). No tagged sample
/// carries a stamp yet, so these tests decode exactly the agreed names.
@Suite("Rich reply stamps")
struct ReplyStampTests {
    private static func decode(_ message: [String: Any]) -> AgentTranscriptMessage? {
        AgentTranscriptDecoder.decode(["messages": [message]]).messages.first
    }

    private static func stamped(
        dialect: Any = "1.0", digest: Any = "digest", network: Any? = "unknown",
        role: Any = "assistant", extra: [String: Any] = [:]
    ) -> [String: Any] {
        var stamp: [String: Any] = ["dialect": dialect, "catalogDigest": digest]
        for (key, value) in extra { stamp[key] = value }
        var message: [String: Any] = [
            "ordinal": 1, "role": role, "messageId": "m1", "text": "A reply.",
            "richUi": stamp,
        ]
        if let network { message["network"] = network }
        return message
    }

    @Test func stampedRowDecodesItsStampAndNetwork() throws {
        let message = try #require(Self.decode(Self.stamped()))
        #expect(message.richUi == RichReplyStamp(dialect: "1.0", catalogDigest: "digest"))
        #expect(message.network == "unknown")
        #expect(message.richNetwork == .unknown)
    }

    @Test func unknownStampFieldsAreIgnored() throws {
        let message = try #require(Self.decode(Self.stamped(extra: ["catalogVersion": "v9", " taught": true])))
        #expect(message.richUi == RichReplyStamp(dialect: "1.0", catalogDigest: "digest"))
    }

    @Test func missingStampDecodesToNil() throws {
        var raw = Self.stamped()
        raw.removeValue(forKey: "richUi")
        let message = try #require(Self.decode(raw))
        #expect(message.richUi == nil)
    }

    @Test func halfStampIsNoStamp() throws {
        var dialectOnly = Self.stamped()
        dialectOnly["richUi"] = ["dialect": "1.0"]
        #expect(Self.decode(dialectOnly)?.richUi == nil)
        var digestOnly = Self.stamped()
        digestOnly["richUi"] = ["catalogDigest": "digest"]
        #expect(Self.decode(digestOnly)?.richUi == nil)
        var wrongTypes = Self.stamped()
        wrongTypes["richUi"] = ["dialect": 1, "catalogDigest": ["digest"]]
        #expect(Self.decode(wrongTypes)?.richUi == nil)
    }

    @Test func networkReadsYesNoAndUnknown() throws {
        #expect(Self.decode(Self.stamped(network: "yes"))?.richNetwork == .yes)
        #expect(Self.decode(Self.stamped(network: "no"))?.richNetwork == .no)
        #expect(Self.decode(Self.stamped(network: "unknown"))?.richNetwork == .unknown)
    }

    @Test func networkFailsClosedToUnknown() throws {
        #expect(Self.decode(Self.stamped(network: "maybe"))?.richNetwork == .unknown)
        #expect(Self.decode(Self.stamped(network: 1))?.richNetwork == .unknown)
        var missing = Self.stamped()
        missing.removeValue(forKey: "network")
        #expect(Self.decode(missing)?.richNetwork == .unknown)
    }

    @Test func eligibilityNeedsDialectOneAndTheEmbeddedDigest() throws {
        let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
        func message(dialect: String = "1.0", digest: String? = nil) -> AgentTranscriptMessage {
            AgentTranscriptMessage(
                ordinal: 1, role: "assistant", messageID: "m1", text: "A reply.",
                blockSummaries: [],
                richUi: RichReplyStamp(dialect: dialect, catalogDigest: digest ?? "other"),
                network: "yes",
                createdAtMs: 1_770_000_000_000)
        }
        let expected = digest
        #expect(RichReplyEligibility.stamp(
            for: message(digest: expected), expectedDigest: expected) != nil)
        // Another dialect, another catalog, and nothing at all stay Markdown.
        let debugWas = RichReplyDebug.treatsUnstampedAsRich
        RichReplyDebug.treatsUnstampedAsRich = false
        defer { RichReplyDebug.treatsUnstampedAsRich = debugWas }
        #expect(RichReplyEligibility.stamp(
            for: message(dialect: "2.0", digest: expected), expectedDigest: expected) == nil)
        #expect(RichReplyEligibility.stamp(
            for: message(digest: "other"), expectedDigest: expected) == nil)
        var unstamped = message(digest: expected)
        unstamped.richUi = nil
        #expect(RichReplyEligibility.stamp(for: unstamped, expectedDigest: expected) == nil)
    }

    @Test func userTurnsNeverDrawRich() throws {
        let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
        let debugWas = RichReplyDebug.treatsUnstampedAsRich
        RichReplyDebug.treatsUnstampedAsRich = true
        defer { RichReplyDebug.treatsUnstampedAsRich = debugWas }
        let user = AgentTranscriptMessage(
            ordinal: 1, role: "user", messageID: "m1", text: "A question.",
            blockSummaries: [],
            richUi: RichReplyStamp(dialect: "1.0", catalogDigest: digest),
            network: "yes",
            createdAtMs: 1_770_000_000_000)
        #expect(RichReplyEligibility.stamp(for: user, expectedDigest: digest) == nil)
    }

    @Test func debugToggleTreatsUnstampedAssistantRepliesAsRich() throws {
        let digest = try #require(PushAppDelegate.richUIVersion?.catalog.digest)
        let debugWas = RichReplyDebug.treatsUnstampedAsRich
        defer { RichReplyDebug.treatsUnstampedAsRich = debugWas }
        var message = AgentTranscriptMessage(
            ordinal: 1, role: "assistant", messageID: "m1", text: "A reply.",
            blockSummaries: [], createdAtMs: 1_770_000_000_000)
        RichReplyDebug.treatsUnstampedAsRich = true
        let stamp = RichReplyEligibility.stamp(for: message, expectedDigest: digest)
        #expect(stamp == RichReplyStamp(dialect: "1.0", catalogDigest: digest))
        #expect(RichReplyEligibility.network(for: message) == .unknown)
        message.network = "no"
        RichReplyDebug.treatsUnstampedAsRich = false
        #expect(RichReplyEligibility.stamp(for: message, expectedDigest: digest) == nil)
    }

    /// Only the debug fixture displays the toggle. The flag is a constant false in Release.
    @Test func debugToggleIsCompiledOutOfRelease() throws {
        let root = EngineFixtures.repository
        let settings = try String(
            contentsOf: root.appendingPathComponent("AlfonsoTests/Pages/SettingsPortReferenceTests.swift"),
            encoding: .utf8)
        let toggle = try #require(settings.range(of: "toggle(\"Treat unstamped replies as rich\""))
        let debugStart = settings[..<toggle.lowerBound].range(of: "#if DEBUG", options: .backwards)
        #expect(debugStart != nil, "the toggle is not inside a debug gate")
        let endif = settings[toggle.upperBound...].range(of: "#endif")
        #expect(endif != nil, "the toggle's debug gate never closes")
        if let debugStart {
            let between = settings[debugStart.upperBound..<toggle.lowerBound]
            #expect(!between.contains("#endif"), "the toggle sits after its gate closed")
        }
        for path in ["Alfonso/Fed/ConnectionSettingsView.swift", "Alfonso/Settings/ExperimentsPage.swift"] {
            let page = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: root.appendingPathComponent(path))
            #expect(!page.contains("Treat unstamped replies as rich"))
        }
        let flag = try String(
            contentsOf: root.appendingPathComponent("Alfonso/RichUI/Reply/RichReplyDebug.swift"),
            encoding: .utf8)
        #expect(flag.contains("#if DEBUG"))
        #expect(flag.contains("static let treatsUnstampedAsRich = false"))
    }

    /// Nothing under `Alfonso/RichUI/` may fetch from the network: media
    /// come only from bytes the transcript client fetched through the
    /// harness, decoded with ImageIO under the raster caps.
    @Test func richUIHasNoNetworkClients() throws {
        let root = EngineFixtures.repository.appendingPathComponent("Alfonso/RichUI")
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            Issue.record("cannot enumerate Alfonso/RichUI")
            return
        }
        var count = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            count += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for forbidden in [
                "URLSession", "WKWebView", "AsyncImage",
                "UIImage(contentsOfURL:", "sd_setImage", "kf.setImage",
                "URLRequest", "dataTask", "downloadTask",
            ] {
                #expect(!text.contains(forbidden), "\(url.lastPathComponent): \(forbidden)")
            }
        }
        #expect(count > 0)
    }
}
