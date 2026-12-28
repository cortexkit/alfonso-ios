import Foundation
import Testing
import SubcFed
@testable import Alfonso

enum NoticeTestData {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("notice-app-v1")
    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name + ".json"))) as? [String: Any])
    }
    static func bytes(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) }
    static func samples() throws -> [[String: Any]] { try #require(object("notice-app")["samples"] as? [[String: Any]]) }
    static func row(id: Int64 = 1, updated: Int64 = 10, state: String = "unread", system: Bool = false,
                    key: String? = "release:build", title: String = "Release validation failed") throws -> UserNotice {
        let first = try #require(samples().first?["reply"] as? [String: Any])
        let result = try #require(first["result"] as? [String: Any])
        var row = try #require((result["notices"] as? [[String: Any]])?.first)
        row["id"] = id; row["updatedAt"] = updated; row["createdAt"] = updated
        row["state"] = state; row["key"] = key as Any? ?? NSNull()
        row["senderId"] = system ? "system" : "ada"; row["senderName"] = system ? "Alfonso" : "Ada"
        row["senderKind"] = system ? "system" : "agent"; row["title"] = title
        return try JSONDecoder().decode(UserNotice.self, from: bytes(row))
    }
    static func page(_ rows: [UserNotice], cursor: String? = nil, mutes: [NoticeMute] = []) throws -> Data {
        try JSONEncoder().encode(NoticePage(notices: rows, mutes: mutes, nextCursor: cursor))
    }

    static func labeledSystemNotice() throws -> UserNotice {
        for sample in try samples() {
            let request = sample["request"] as? [String: Any]
            guard request?["method"] as? String == "notice.list",
                  let reply = sample["reply"] as? [String: Any], reply["result"] != nil else { continue }
            let body = try FedManagementClient.decodeReply(body: bytes(#require(sample["reply"])), method: "notice.list")
            let page = try JSONDecoder().decode(NoticePage.self, from: body)
            if let notice = page.notices.first(where: { $0.id == 23 }) { return notice }
        }
        return try #require(Optional<UserNotice>.none, "missing labeled system notice")
    }
}

enum SayNoticeTestData {
    static func sample() throws -> [String: Any] {
        let file = NoticeTestData.folder.deletingLastPathComponent()
            .appendingPathComponent("say-notice-app-v1/say-notice-app.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func listReply() throws -> [String: Any] {
        let list = try #require(sample()["list"] as? [String: Any])
        return try #require(list["reply"] as? [String: Any])
    }

    static func decodeList(_ result: [String: Any]) throws -> Data {
        try FedManagementClient.decodeReply(body: NoticeTestData.bytes(["result": result]), method: "notice.list")
    }
}

actor NoticeTestClient: ManagementClient {
    enum Reply: Sendable { case body(Data), error(FedFailure) }
    private var replies: [String: [Reply]] = [:]
    private var fallback: Data
    private var cursorPages: [String: Data] = [:]
    private(set) var calls: [(String, [String: any Sendable])] = []
    init(page: Data) { fallback = page }
    func enqueue(_ method: FedOperation, _ reply: Reply) { replies[method.rawValue, default: []].append(reply) }
    func setPage(_ page: Data) { fallback = page }
    func setCursorPage(_ page: Data, cursor: String) { cursorPages[cursor] = page }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append((method, params))
        guard var queue = replies[method], !queue.isEmpty else {
            if method == FedOperation.noticeList.rawValue, let cursor = params["cursor"] as? String,
               let page = cursorPages[cursor] { return page }
            return fallback
        }
        let reply = queue.removeFirst(); replies[method] = queue
        switch reply { case let .body(data): return data; case let .error(error): throw error }
    }
    func count(_ operation: FedOperation) -> Int { calls.filter { $0.0 == operation.rawValue }.count }
}
