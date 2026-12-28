import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum NoticeAttachmentTestData {
    // Preserve the live notice's original string attachment. Other required
    // fields follow Fixtures/notice-app-v1/notice-app.json beside this test.
    static let notice32 = #"""
    {
      "id": 32,
      "senderKind": "agent",
      "senderId": "Maple",
      "senderName": "Maple",
      "key": "host:x",
      "title": "fixture",
      "body": null,
      "attachments": ["https://github.com/example/harbor/actions/runs/10000000002"],
      "requestedSeverity": "attention",
      "severity": "attention",
      "rateLimited": "none",
      "state": "unread",
      "resolution": null,
      "muted": false,
      "createdAt": 10,
      "updatedAt": 10,
      "readAt": null,
      "resolvedAt": null
    }
    """#

    static func page32() -> Data {
        Data("{\"notices\":[\(notice32)],\"mutes\":[],\"nextCursor\":null}".utf8)
    }

    static func artifactDescription(id: String, title: String?, mime: String = "application/octet-stream") throws -> Data {
        var fields: [String: Any] = ["artifactId": id, "kind": "file", "mime": mime, "byteCount": 42]
        fields["title"] = title
        return try NoticeTestData.bytes(fields)
    }
}
