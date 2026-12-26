import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// `usage.cache.steps`'s published samples, copied byte for byte from
/// cortexkit/astrocyte at tag `usage-cache-steps-v1`, which names commit
/// `6db5f14ddc9116499835745f97331404f733f712`
/// (`crates/astrocyte-module/test-vectors/usage-cache-steps-v1/`).
///
/// Each file is one whole frame body as the module's own handler serves it:
/// `{"result": <reply>}` for an answer, `{"error": {code, message}}` for a
/// refusal. `SHA256SUMS` pins every file. A byte edited here is a local
/// corruption to restore; a newer producer revision is a set to adopt
/// deliberately and re-pin. Nothing in the folder is bundled into the test
/// target (`project.yml` excludes it): its README and SHA256SUMS names would
/// collide with the other sample folders' in the flat bundle.
enum UsageCacheStepsVectors {
    /// The digest of `SHA256SUMS` itself, so a file added to the folder and to
    /// the sums together is still caught.
    static let expectedSumsDigest = "7a2fb2335f02355307eafb59652597818c53349eb64b54cb9eef9e9bef294308"

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/usage-cache-steps-v1")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A sample reply as the store's history read receives it: the result
    /// member of the frame, through the transport's reply decoding, which keeps
    /// this operation's keys exactly as served.
    static func reply(_ name: String) throws -> Data {
        let frame = try #require(
            try JSONSerialization.jsonObject(with: data("\(name).json")) as? [String: Any])
        let result = try #require(frame["result"], "\(name) is not a reply")
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": result]),
            method: FedOperation.usageCacheSteps.rawValue)
    }

    /// A sample refusal's code, as the frame carries it.
    static func refusalCode(_ path: String) throws -> String {
        let frame = try #require(
            try JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
        let error = try #require(frame["error"] as? [String: Any], "\(path) is not a refusal")
        return try #require(error["code"] as? String)
    }

    /// The reply samples, by file name without its extension.
    static let replies = [
        "reply-context-window", "reply-earlier-steps", "reply-row-every-member",
        "reply-row-required-only", "reply-streaming", "reply-undated-steps",
    ]
}

/// Drives `usage.cache.steps`'s published samples through the decoder the
/// store's history read uses.
struct UsageCacheStepsVectorTests {
    /// Every file matches the tag's `SHA256SUMS`, that file is itself the
    /// published one, and the folder holds nothing the sums don't list.
    @Test func everyHeldFileMatchesThePublishedSums() throws {
        let sums = try String(decoding: UsageCacheStepsVectors.data("SHA256SUMS"), as: UTF8.self)
        #expect(UsageCacheStepsVectors.sha256(Data(sums.utf8)) == UsageCacheStepsVectors.expectedSumsDigest,
                "SHA256SUMS is not the published one")

        var listed: Set<String> = []
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2, "unreadable SHA256SUMS line: \(line)")
            let path = String(parts[1])
            listed.insert(path)
            #expect(UsageCacheStepsVectors.sha256(try UsageCacheStepsVectors.data(path))
                    == String(parts[0]), "\(path) differs from SHA256SUMS")
        }
        #expect(listed.count == 10, "SHA256SUMS pins ten files")

        var held: Set<String> = []
        let enumerator = try #require(FileManager.default.enumerator(
            at: UsageCacheStepsVectors.folder, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { continue }
            held.insert(url.path.replacingOccurrences(
                of: UsageCacheStepsVectors.folder.path + "/", with: ""))
        }
        #expect(held == listed.union(["SHA256SUMS", "README.md"]), """
            the folder holds a file the sums don't list: \
            \(held.symmetricDifference(listed))
            """)
    }

    /// Every reply sample decodes through the store's history decoder, with its
    /// steps keeping the members it carries.
    @Test func everyReplySampleDecodes() throws {
        for name in UsageCacheStepsVectors.replies {
            let reply = try JSONDecoder().decode(
                UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply(name))
            #expect(!reply.harness.isEmpty, "\(name) lost its harness")
            #expect(!reply.session.isEmpty, "\(name) lost its session")
            #expect(!reply.steps.isEmpty, "\(name) decoded to no step")
            for step in reply.steps {
                #expect(!step.stepRef.isEmpty, "\(name) lost a step id")
                #expect(step.cursor == nil, "\(name): a history step has no feed cursor")
                #expect(step.historyCursor != nil, "\(name): a history step keeps its integer cursor")
                #expect(step.harness == reply.harness, "\(name): the reply names the harness")
                #expect(step.session == reply.session, "\(name): the reply names the session")
            }
        }
    }

    /// The samples of each shape carry the values the contract describes: a
    /// step with only required members leaves every optional count nil, an
    /// unrounded retention is kept exactly, and the reply's counts of earlier
    /// and undated steps are read.
    @Test func theSamplesCarryWhatTheirNamesDescribe() throws {
        let required = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-row-required-only"))
        let bare = try #require(required.steps.first)
        #expect(required.undatedSteps == 1)
        #expect(bare.input == nil)
        #expect(bare.cacheRead == nil)
        #expect(bare.output == nil)
        #expect(bare.retention == nil)
        #expect(bare.prompt == 0)

        let earlier = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-earlier-steps"))
        #expect(earlier.earlierSteps, "the sample says the session has earlier steps")

        let streaming = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-streaming"))
        #expect(streaming.steps.map(\.verdict) == ["cold_start", "stable", "bust"])
        let bust = try #require(streaming.steps.last)
        #expect(bust.retention == 0.3761755485893417, "retention is never rounded")
        #expect(bust.historyCursor == 3)

        let every = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-row-every-member"))
        #expect(every.steps.map(\.stepRef) == ["every-0", "every-1", "every-2"])
        #expect(every.steps.last?.promptDropped == true)
        #expect(every.steps.last?.retention == 0.0, "zero retention is a value, not absent")

        let window = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-context-window"))
        #expect(window.harness == "codex")
        #expect(window.steps.allSatisfy { $0.contextLimit == 258_400 })
        #expect(window.steps.last?.retention == 0.8571428571428571)

        let undated = try JSONDecoder().decode(
            UsageCacheStepsReply.self, from: UsageCacheStepsVectors.reply("reply-undated-steps"))
        #expect(undated.undatedSteps == 2)
        #expect(undated.steps.count == 1)
    }

    /// The three refused samples name the code the store decides by.
    @Test func everyRefusalSampleNamesAKnownCode() throws {
        let expected = [
            "rejected/reply-zero-limit.json": "invalid_request",
            "rejected/reply-unknown-harness.json": "unknown_harness",
            "rejected/reply-unknown-member.json": "malformed",
        ]
        for (path, code) in expected {
            #expect(try UsageCacheStepsVectors.refusalCode(path) == code)
            #expect(UsageStepsRefusal(code: code) != nil)
        }
    }

    /// The request sample carries the members the phone's history request
    /// builds, with `after_cursor` a number from the history's own space.
    @Test func theRequestSampleCarriesTheDocumentedMembers() throws {
        let frame = try #require(try JSONSerialization.jsonObject(
            with: UsageCacheStepsVectors.data("request-after-cursor.json")) as? [String: Any])
        #expect(frame["method"] as? String == FedOperation.usageCacheSteps.rawValue)
        let params = try #require(frame["params"] as? [String: Any])
        #expect(Set(params.keys) == ["harness", "session", "limit", "after_cursor"])
        #expect((params["after_cursor"] as? NSNumber)?.int64Value == 1)
    }
}
