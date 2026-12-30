import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

enum ReviewVectors {
    static let directory = TestFolders.fixtures
        .appendingPathComponent("reviews-v1")
    static let computer = "<computer>"
    static let location = ReviewLocation(computer: computer, review: "<review-1>")
    static let path = "<project-root>/plan.md"
    static let sha = String(repeating: "a", count: 64)
    static let key = ReviewDraftKey(computer: computer, subject: .file(path: path, sha256: sha))
    static let target = ReviewSubmission.Target.create(agent: "<head-agent-id>", subject: .file(path: path, sha256: sha))

    static func data(_ file: String, _ path: [String] = []) throws -> Data {
        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(file)))
        for key in path { value = try #require((value as? [String: Any])?[key]) }
        return try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    }

    static func decode<T: Decodable>(_ type: T.Type, _ file: String, _ path: [String] = []) throws -> T {
        try JSONDecoder().decode(type, from: data(file, path))
    }

    static func anchor(_ exact: String = "three phases", prefix: String = "in ", suffix: String = ".",
                       start: Int = 10, end: Int = 22, startLine: Int = 3, endLine: Int = 5) throws -> ReviewAnchor {
        try ReviewAnchor(file: MarkdownAnchor(exact: exact, prefix: prefix, suffix: suffix,
                                             start: start, end: end, startLine: startLine, endLine: endLine))
    }

    static func openNotes() throws -> [ReviewNoteDraft] {
        [ReviewNoteDraft(clientNoteId: "c1", kind: .comment, text: "Good overview."),
         ReviewNoteDraft(clientNoteId: "c2", kind: .question, anchor: try anchor(), text: "Why three?"),
         ReviewNoteDraft(clientNoteId: "c3", kind: .change,
                         anchor: try anchor("teh", prefix: "", suffix: "", start: 30, end: 33, startLine: 7, endLine: 7),
                         replacement: "the")]
    }

    static func askRecord() throws -> AskRequest {
        // The vector shows the review-specific ask fields, not a complete ask
        // envelope. Supply the SDK's required age metadata, leaving every
        // published field untouched, then use the real SDK decoder.
        var object = try #require(JSONSerialization.jsonObject(with: data("review-request-answered.json", ["ask"])) as? [String: Any])
        object["askedAt"] = 0
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// A fresh file in the test host's own temporary folder, so no run leaves
    /// files in the checkout.
    static func temporaryURL(_ name: String = "records.json") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("reviews-\(UUID().uuidString)/\(name)")
    }

    static func json(_ params: [String: any Sendable]) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: params))
    }

    static func expectRequest(_ call: ReviewTestClient.Call, file: String, path: [String]) throws {
        let request = try decode(JSONValue.self, file, path + ["request"])
        let actual = JSONValue.object(["method": .string(call.method), "params": try json(call.params)])
        #expect(actual == request)
    }

    static func waitUntil(_ predicate: @MainActor () async -> Bool) async throws {
        // A test machine under load can take many seconds for what takes milliseconds here.
        let end = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < end {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Review operation did not finish")
    }
}

actor ReviewTestClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }
    enum Reply: Sendable { case data(Data), failure(FedFailure), uncoded(String), lost }
    nonisolated let computerID: String?
    private(set) var calls: [Call] = []
    private var replies: [Reply]
    private(set) var subscriptions = 0

    /// Whether the computer serves ranged artifact reads, which check the
    /// bytes' checksum; without them attachments are read in unchecked pages.
    nonisolated let rangesOffered: Bool

    init(_ replies: [Reply], computer: String = ReviewVectors.computer, rangesOffered: Bool = true) {
        self.replies = replies
        computerID = computer
        self.rangesOffered = rangesOffered
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        rangesOffered || method != FedOperation.artifactReadRange.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        guard !replies.isEmpty else { throw ManagementCallError(message: "Unexpected review query: \(method)") }
        switch replies.removeFirst() {
        case let .data(data): return data
        case let .failure(error): throw error
        case .lost: throw URLError(.networkConnectionLost)
        case let .uncoded(message): throw ManagementCallError(message: message)
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        subscriptions += 1
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
    }
}
