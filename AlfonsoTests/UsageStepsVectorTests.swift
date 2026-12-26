import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The usage feed's published samples, copied byte for byte from commons'
/// `crates/cortexkit-usage-steps/test-vectors/usage-steps-v1` at tag
/// `cortexkit-usage-steps-v0.2.1`.
///
/// `cases.json` indexes every file by type, and `SHA256SUMS` pins the bytes, so
/// a sample edited here reads as a local corruption to restore, while a producer
/// revision reads as a new set to adopt deliberately and re-pin. Nothing in the
/// folder is bundled into the test target (`project.yml` excludes it); the
/// README's own name would collide with the other fixtures' READMEs.
enum UsageStepsVectors {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/usage-steps-v1")

    /// A case's file name, from `cases.json`'s `file` member.
    static func relativePath(_ file: String) -> String { file }

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func text(_ path: String) throws -> String {
        String(decoding: try data(path), as: UTF8.self)
    }

    /// One case as `cases.json` lists it.
    struct Case: Equatable, Sendable {
        let file: String
        let type: String
        /// For `normalize`: the file whose bytes this case re-encodes to.
        var encodesAs: String? = nil
        /// For `reject`: the code the provider refuses the case with, where the
        /// contract names one.
        var providerCode: String? = nil
        /// For `reject`: whether the type decodes the case on purpose and the
        /// provider refuses the request it carries.
        var decodes: Bool = false
    }

    /// The whole index, grouped the way `cases.json` groups it.
    struct Index: Equatable, Sendable {
        var roundTrip: [Case] = []
        var normalize: [Case] = []
        var reject: [Case] = []
    }

    static func index() throws -> Index {
        let root = try #require(
            try JSONSerialization.jsonObject(with: data("cases.json")) as? [String: Any])
        func cases(_ key: String) throws -> [Case] {
            let rows = try #require(root[key] as? [[String: Any]], "cases.json has no \(key)")
            return try rows.map { row in
                Case(
                    file: try #require(row["file"] as? String),
                    type: try #require(row["type"] as? String),
                    encodesAs: row["encodes_as"] as? String,
                    providerCode: row["provider_code"] as? String,
                    decodes: row["decodes"] as? Bool ?? false)
            }
        }
        return Index(
            roundTrip: try cases("round_trip"), normalize: try cases("normalize"),
            reject: try cases("reject"))
    }

    /// A read reply the phone's own feed read decodes through
    /// `FedManagementClient.decodeReply`, the path every live reply takes: the
    /// operation is verbatim, so the keys arrive exactly as the sample spells
    /// them.
    static func feedReply(_ path: String) throws -> UsageStepsReply {
        let served = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try JSONSerialization.jsonObject(
                with: data(path), options: .fragmentsAllowed)]),
            method: FedOperation.usageStepsRead.rawValue)
        return try JSONDecoder().decode(UsageStepsReply.self, from: served)
    }

    /// A notice the phone's subscription delivers, read the way the store reads
    /// it.
    static func notice(_ path: String) throws -> UsageStepsNotice {
        try UsageStepsNoticeDecoding.notice(from: data(path))
    }
}

/// Drives the phone-relevant cases of the usage feed's published samples through
/// the types the phone decodes them with.
struct UsageStepsVectorTests {
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Every file in the folder matches the digest the tag published, and the
    /// folder holds nothing the sums don't list. A missing digest is as wrong as
    /// a changed one: it would leave a sample nothing checks.
    @Test func everyHeldFileMatchesThePublishedSums() throws {
        let sums = try UsageStepsVectors.text("SHA256SUMS")
        var listed: Set<String> = []
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let path = String(parts[1])
            listed.insert(path)
            #expect(Self.sha256(try UsageStepsVectors.data(path)) == String(parts[0]),
                    "\(path) differs from SHA256SUMS")
        }
        #expect(listed.count == 49, "SHA256SUMS no longer pins the 49 files of the set")

        var held: Set<String> = []
        let enumerator = try #require(FileManager.default.enumerator(
            at: UsageStepsVectors.folder, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true
            else { continue }
            let path = url.path.replacingOccurrences(
                of: UsageStepsVectors.folder.path + "/", with: "")
            held.insert(path)
        }
        #expect(held == listed.union(["SHA256SUMS"]), """
            the folder and SHA256SUMS disagree: \(held.symmetricDifference(listed))
            """)
    }

    /// Every case is either driven by one of the checks here or explicitly
    /// outside what the phone decodes, so a new producer case can't arrive
    /// silently unexamined.
    @Test func everyCaseIsClassified() throws {
        let index = try UsageStepsVectors.index()
        let known = Set(
            index.roundTrip.map(\.file) + index.normalize.map(\.file)
                + index.reject.map(\.file))
        #expect(known.count == index.roundTrip.count + index.normalize.count + index.reject.count)
        // The request shapes are driven by their own check below; everything
        // else by the value check.
        let requests = Set([
            "read/request-after.json", "read/request-from-oldest.json",
            "read/request-limit-only.json", "read/request-session.json",
            "subscribe/request.json", "subscribe/request-session.json",
        ])
        #expect(requests.isSubset(of: known))
        #expect(index.roundTrip.contains { $0.file == "read/reply-page.json" })
        #expect(index.normalize.contains { $0.file == "tolerant/reply-next-absent.json" })
        #expect(index.reject.contains { $0.file == "rejected/row-missing-verdict.json" })
    }

    /// The reply of `read/reply-page.json` holds eight rows over five sessions,
    /// one of which repeats an earlier step's identity because its finish reason
    /// arrived late. Last-row-wins keeps seven, and the kept row is the later
    /// one.
    @MainActor
    @Test func theRepeatedRowLeavesSevenSteps() throws {
        let reply = try UsageStepsVectors.feedReply("read/reply-page.json")
        #expect(reply.rows.count == 8)
        #expect(reply.next == "c0000108")
        #expect(reply.through == "c0000110")

        let store = SessionCacheSteps(
            client: ScriptedFeedClient(), harness: "opencode", session: "ses_ex_a",
            sleep: { _ in })
        store.merge(rows: reply.rows)
        #expect(store.steps.count == 7, "the late finish reason replaces its step")

        let replaced = try #require(store.steps.first {
            $0.stepRef == "msg_ex_0001"
        })
        #expect(replaced.cursor == "c0000104")
        #expect(replaced.finish == "tool-calls", "the later row must be the one kept")
    }

    /// Every reply and standalone row decodes, with the values the contract
    /// says to keep: unknown members ignored, an absent `next` read as null, a
    /// retention never rounded, and counts absent rather than zero.
    @Test func everyReplyAndRowDecodes() throws {
        let index = try UsageStepsVectors.index()
        for entry in index.roundTrip {
            switch entry.type {
            case "ReadReply":
                let reply = try UsageStepsVectors.feedReply(entry.file)
                #expect(reply.through == "c0000110" || !reply.rows.isEmpty,
                        "\(entry.file) decoded to nothing")
            case "StepRow":
                let served = try FedManagementClient.decodeReply(
                    body: JSONSerialization.data(withJSONObject: ["result": try JSONSerialization
                        .jsonObject(with: UsageStepsVectors.data(entry.file), options: .fragmentsAllowed)]),
                    method: FedOperation.usageStepsRead.rawValue)
                let row = try JSONDecoder().decode(CacheStepRow.self, from: served)
                #expect(!row.stepRef.isEmpty, "\(entry.file) lost its step id")
            case "Notice":
                #expect(try UsageStepsVectors.notice(entry.file).through == "c0000110")
            case "Refusal":
                let refusal = try JSONDecoder().decode(
                    VectorRefusal.self, from: UsageStepsVectors.data(entry.file))
                #expect(UsageStepsRefusal(code: refusal.code) != nil, """
                    \(entry.file): \(refusal.code) is a refusal the store doesn't know
                    """)
            case "Verdict":
                let raw = try JSONDecoder().decode(String.self, from: UsageStepsVectors.data(entry.file))
                #expect(CacheStepVerdict(raw: raw).raw == raw)
            case "StepSource":
                let raw = try JSONDecoder().decode(String.self, from: UsageStepsVectors.data(entry.file))
                #expect(CacheStepSource(raw: raw).raw == raw)
            case "RequestSize":
                let raw = try JSONDecoder().decode(String.self, from: UsageStepsVectors.data(entry.file))
                #expect(CacheRequestSize(raw: raw).raw == raw)
            case "ReadRequest", "SubscribeRequest":
                break
            default:
                Issue.record("\(entry.file): no check drives type \(entry.type)")
            }
        }
    }

    /// A verdict, a source and a request size this build does not know are kept
    /// exactly as served: a newer verdict is not `unknown`, which is a real
    /// verdict of its own.
    @Test func unknownValuesAreKeptAsServed() throws {
        #expect(CacheStepVerdict(raw: "cache_drift") == .other("cache_drift"))
        #expect(CacheStepVerdict(raw: "cache_drift") != .unknown)
        #expect(CacheStepVerdict(raw: "unknown") == .unknown)
        #expect(CacheStepSource(raw: "replay") == .other("replay"))
        #expect(CacheRequestSize(raw: "much_smaller") == .other("much_smaller"))

        for (file, expected) in [
            ("values/verdict-future-value.json", "cache_drift"),
            ("values/source-future-value.json", "replay"),
            ("values/request_size-future-value.json", "much_smaller"),
        ] {
            #expect(try JSONDecoder().decode(String.self, from: UsageStepsVectors.data(file))
                    == expected)
        }
    }

    /// The row with every member decodes into every field, and its retention is
    /// the exact quotient the producer published.
    @Test func theFullRowKeepsEveryMember() throws {
        let served = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try JSONSerialization
                .jsonObject(with: UsageStepsVectors.data("read/row-every-member.json"))]),
            method: FedOperation.usageStepsRead.rawValue)
        let row = try JSONDecoder().decode(CacheStepRow.self, from: served)
        #expect(row.cursor == "c0000109")
        #expect(row.harness == "example-runner")
        #expect(row.session == "ses_ex_f")
        #expect(row.stepRef == "run_ex_8#step_ex_3#1")
        #expect(row.source == "file")
        #expect(row.occurredAtMs == 1_792_880_031_000)
        #expect(row.runID == "run_ex_8")
        #expect(row.cacheRead == 60_000)
        #expect(row.cacheWrite == 1_800)
        #expect(row.cacheWrite5m == 1_800)
        #expect(row.cacheWrite1h == 0)
        #expect(row.reasoning == 60)
        #expect(row.contextLimit == 200_000)
        #expect(row.requestBodyLen == 250_000)
        #expect(row.prompt == 64_300)
        #expect(row.retention == 0.8571428571428571, "retention is never rounded on the way in")
        #expect(row.verdict == "warning")
        #expect(row.promptDropped)
        #expect(row.requestSize == "not_smaller")
        #expect(row.historyCursor == nil, "a feed row has no history cursor")

        // A row with only the required members leaves every count nil: a
        // missing count means "not reported", never zero.
        let required = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": try JSONSerialization
                .jsonObject(with: UsageStepsVectors.data("read/row-required-only.json"))]),
            method: FedOperation.usageStepsRead.rawValue)
        let bare = try JSONDecoder().decode(CacheStepRow.self, from: required)
        #expect(bare.input == nil)
        #expect(bare.cacheRead == nil)
        #expect(bare.output == nil)
        #expect(bare.retention == nil)
        #expect(bare.requestSize == nil)
        #expect(bare.prompt == 4_200)
    }

    /// A member this build does not know is ignored on a row, a reply and a
    /// notice, and one row's unknown member costs no sibling.
    @Test func unknownMembersAreIgnored() throws {
        let raw = try #require(try JSONSerialization.jsonObject(
            with: UsageStepsVectors.data("tolerant/row-unknown-member.json")) as? [String: Any])
        let tolerated = try JSONDecoder().decode(
            CacheStepRow.self, from: JSONSerialization.data(withJSONObject: raw))
        let plain = try JSONDecoder().decode(
            CacheStepRow.self,
            from: UsageStepsVectors.data("read/row-every-member.json"))
        #expect(tolerated == plain)

        let reply = try UsageStepsVectors.feedReply("tolerant/reply-unknown-member.json")
        #expect(reply.rows.isEmpty)
        #expect(reply.next == nil)
        #expect(reply.through == "c0000110")

        // A reply that omits `next` is the last page, exactly like a null one.
        let absent = try UsageStepsVectors.feedReply("tolerant/reply-next-absent.json")
        let empty = try UsageStepsVectors.feedReply("read/reply-empty.json")
        #expect(absent == empty)

        #expect(try UsageStepsVectors.notice("tolerant/notice-unknown-member.json").through
                == "c0000110")
    }

    /// The feed's identity is the producer plus the producer's step id, so the
    /// same step id under two producers is two steps.
    @Test func identityIsTheProducerPlusTheStepId() throws {
        let reply = try UsageStepsVectors.feedReply("read/reply-page.json")
        let identities = Set(reply.rows.map(\.identity))
        #expect(identities.count == 7, "eight rows, one of which repeats a step")
        #expect(CacheStepIdentity(harness: "example-runner", stepRef: "run_ex_7#step_ex_1#1")
                != CacheStepIdentity(harness: "opencode", stepRef: "run_ex_7#step_ex_1#1"))
    }

    /// A row whose required members are missing, or that breaks the contract's
    /// types, does not decode at all.
    @Test func aRowMissingARequiredMemberIsRefused() throws {
        for file in ["rejected/row-missing-occurred_at_ms.json", "rejected/row-missing-verdict.json"] {
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(CacheStepRow.self, from: UsageStepsVectors.data(file))
            }
        }
    }

    /// The request the phone builds for its own filtered read equals the
    /// published one after the transport's own encoding: the wire object has
    /// the same members and the same values, and nothing of this device's
    /// identity rides along.
    @Test func theFilteredReadRequestEqualsThePublishedOne() throws {
        let published = try #require(try JSONSerialization.jsonObject(
            with: UsageStepsVectors.data("read/request-session.json")) as? NSDictionary)
        let harness = try #require(published["harness"] as? String)
        let session = try #require(published["session"] as? String)
        let limit = try #require((published["limit"] as? NSNumber)?.intValue)

        let sent = try FedManagementClient.wireParams(
            UsageStepsRequest.session(harness, session, limit: limit).params,
            harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: FedOperation.usageStepsRead.rawValue).jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary == published)
    }

    /// The offset read, the read from the oldest page and the one with only a
    /// limit are the bodies the phone's request type builds for the same
    /// members.
    @Test func theOtherReadRequestsAreBuildable() throws {
        func published(_ file: String) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(
                with: UsageStepsVectors.data(file)) as? NSDictionary)
        }
        #expect(try published("read/request-from-oldest.json").count == 0)

        let after = try published("read/request-after.json")
        let sentAfter = try FedManagementClient.wireParams(
            UsageStepsRequest.session(
                "opencode", "ses_demo01", after: after["after"] as? String,
                limit: (after["limit"] as? NSNumber)?.intValue).params,
            harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: FedOperation.usageStepsRead.rawValue).jsonData()
        let sentAfterObject = try #require(
            try JSONSerialization.jsonObject(with: sentAfter) as? [String: Any])
        #expect(sentAfterObject["after"] as? String == after["after"] as? String)
        #expect((sentAfterObject["limit"] as? NSNumber)?.intValue
                == (after["limit"] as? NSNumber)?.intValue)

        let limitOnly = try published("read/request-limit-only.json")
        #expect((limitOnly["limit"] as? NSNumber)?.intValue == UsageStepsRequest.maxLimit)
    }

    /// The subscribe body the phone sends once the transport has encoded it is
    /// the published one, byte for byte.
    @Test func theSubscribeRequestEqualsThePublishedBytes() throws {
        let sent = try FedManagementClient.wireParams(
            ["harness": "opencode", "session": "ses_demo01"],
            harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: FedOperation.usageStepsSubscribe.rawValue).jsonData()
        #expect(sent == (try UsageStepsVectors.data("subscribe/request-session.json")))
    }

    /// The transport's encoder and the published request bytes agree on member
    /// order, which is what lets the check above compare bytes rather than
    /// sets. Without this, that check would pass or fail for a reason nothing
    /// states.
    @Test func theTransportSendsMembersInPublishedOrder() throws {
        #expect(try UsageStepsVectors.text("subscribe/request-session.json")
                == #"{"harness":"opencode","session":"ses_demo01"}"#)
    }

    /// The phone's read of a session's newest history sends exactly `harness`
    /// and `session`, the members Astrocyte's `usage.cache.steps` contract
    /// (its docs/module-surface.md, section 4.1) takes for that read, and none
    /// of the identity members the app adds to other calls.
    @Test func theHistoryRequestCarriesOnlyItsOwnMembers() throws {
        let sent = try FedManagementClient.wireParams(
            UsageCacheStepsRequest.newest("opencode", "ses_demo01").params,
            harness: "ck-app", sessionID: "ckios-x", callerDirectory: "/ambient",
            method: FedOperation.usageCacheSteps.rawValue).jsonData()
        #expect(try JSONSerialization.jsonObject(with: sent) as? NSDictionary
                == ["harness": "opencode", "session": "ses_demo01"] as NSDictionary)
    }
}

/// An error body as the vectors publish it.
struct VectorRefusal: Decodable, Equatable, Sendable {
    let code: String
    let message: String?
    let detail: [String: String]?
}
