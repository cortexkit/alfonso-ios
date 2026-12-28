import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// `page.bundle`: its request body, its reply and its refusals.
struct PageBundleClientTests {
    @Test func theRequestCarriesExactlyHarnessSessionAndPath() async throws {
        let client = PageArtifactClient()
        _ = try await client.pageBundle(harness: "claude", session: "ses_target", path: "reports/today.html")
        let call = try #require(client.calls.first)
        #expect(call.method == "page.bundle")
        #expect(call.params as NSDictionary == ["harness": "claude", "session": "ses_target", "path": "reports/today.html"])
    }

    /// The fed client adds nothing of this device's to the body: no
    /// `sessionId`, no `callerDirectory`, and the target agent's `harness`
    /// and `session` are left as given.
    @Test func theWireBodyIsExactlyTheThreeKeys() throws {
        let wire = try FedManagementClient.wireParams(
            PageBundleReply.requestParams(harness: "claude", session: "ses_target", path: "index.html"),
            harness: "phone", sessionID: "phone-session", callerDirectory: "/phone",
            method: FedOperation.pageBundle.rawValue)
        let body = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? NSDictionary)
        #expect(body == ["harness": "claude", "session": "ses_target", "path": "index.html"])
    }

    @Test func theStandInReplyDecodes() throws {
        let reply = try PageBundleReply.decode(PageStandIn.replyJSON)
        #expect(reply.bundle == "art_manifest01")
        #expect(reply.entry == "index.html")
        #expect(reply.files == 3 && reply.bytes == 129)
        #expect(reply.reused == false)
        #expect(reply.omitted.map(\.reason) == [.notRelative, .remote, .overFileLimit, .other("something_new")])
        #expect(reply.omitted.last?.reason.phrase == "reason unknown")
    }

    @Test(arguments: [
        #"{"entry": "i.html", "files": 1, "bytes": 1, "omitted": []}"#,
        #"{"bundle": 1, "entry": "i.html", "files": 1, "bytes": 1, "omitted": []}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": "1", "bytes": 1, "omitted": []}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": true, "omitted": []}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": 1, "omitted": [{"path": "x"}]}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": 1}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": 1, "omitted": []}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": 1, "omitted": [], "reused": 0}"#,
        #"{"bundle": "art_1", "entry": "i.html", "files": 1, "bytes": 1, "omitted": [], "reused": "false"}"#,
    ])
    func anIncompleteReplyIsRefused(json: String) {
        #expect(throws: (any Error).self) { try PageBundleReply.decode(Data(json.utf8)) }
    }

    @Test(arguments: [
        ("session_unknown", PageBundleRefusal.sessionUnknown),
        ("no_page_provider", .noPageProvider),
        ("entry_unreadable", .entryUnreadable),
        ("entry_too_large", .entryTooLarge),
        ("entry_not_html", .entryNotHTML),
        ("session_not_bound", .sessionNotBound),
        ("session_route_ambiguous", .sessionRouteAmbiguous),
        ("busy", .busy),
        ("collect_mismatch", .collectMismatch),
        ("snapshot_unavailable", .snapshotUnavailable),
        ("invalid_request", .invalidRequest),
        ("page_caller_refused", .pageCallerRefused),
        ("operator_carrier_required", .operatorCarrierRequired),
        ("over_limit", .other(code: "over_limit")),
        ("something_else", .other(code: "something_else")),
    ])
    func aRefusalIsThrownByItsCode(code: String, expected: PageBundleRefusal) async throws {
        let client = PageArtifactClient()
        client.update { $0.pageBundleResult = .failure(ManagementCallError(message: "page.bundle: \(code)", code: code)) }
        await #expect(throws: expected) {
            _ = try await client.pageBundle(harness: "h", session: "s", path: "p.html")
        }
    }

    /// `busy` tells the reader to try again in a moment, and the phone never
    /// tries again by itself.
    @Test func busyIsNeverRetriedAutomatically() async throws {
        let client = PageArtifactClient()
        client.update { $0.pageBundleResult = .failure(ManagementCallError(message: "busy", code: "busy")) }
        await #expect(throws: PageBundleRefusal.busy) {
            _ = try await client.pageBundle(harness: "h", session: "s", path: "p.html")
        }
        #expect(client.calls(.pageBundle) == 1)
        #expect(PageBundleRefusal.busy.isTemporary)
        #expect(PageBundleRefusal.busy.sentence(computer: "home-mac") == "home-mac is busy preparing other pages.")
    }

    /// Each refusal has its own plain sentence, which never names an internal
    /// code and never says "Mac".
    @Test func everyRefusalHasAPlainSentence() {
        let codes = ["session_unknown", "no_page_provider", "entry_unreadable", "entry_too_large",
                     "entry_not_html", "session_not_bound", "session_route_ambiguous", "busy",
                     "collect_mismatch", "snapshot_unavailable", "invalid_request", "page_caller_refused",
                     "operator_carrier_required"]
        let refusals = codes.map(PageBundleRefusal.init(code:)) + [.other(code: "x_y")]
        let sentences = refusals.map { $0.sentence(computer: nil) }
        #expect(Set(sentences).count == sentences.count, "two refusals share a sentence")
        for sentence in sentences {
            #expect(!sentence.isEmpty)
            #expect(!sentence.contains("_"), "\(sentence) names a code")
            #expect(!sentence.contains("Mac"), "\(sentence) says Mac")
            // `busy` is also an ordinary English word, which the busy
            // sentence may use; every other code is spelled with underscores
            // and must never appear.
            for code in codes + ["x_y", "over_limit", "page.bundle"] where code != "busy" {
                #expect(!sentence.contains(code), "\(sentence) names \(code)")
            }
            #expect(sentence.hasSuffix("."))
        }
        #expect(PageBundleRefusal(code: "busy").errorDescription == PageBundleRefusal.busy.sentence(computer: nil))
    }

    /// A failure without a refusal code, such as a lost connection, is
    /// passed through as it came rather than dressed as a refusal.
    @Test func aFailureWithoutACodeIsPassedThrough() async {
        let client = PageArtifactClient()
        client.update { $0.pageBundleResult = .failure(URLError(.networkConnectionLost)) }
        await #expect(throws: URLError(.networkConnectionLost)) {
            _ = try await client.pageBundle(harness: "h", session: "s", path: "p.html")
        }
    }
}
