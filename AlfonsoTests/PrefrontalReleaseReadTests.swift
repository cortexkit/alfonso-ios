import Foundation
import Testing
@testable import Alfonso

private func releaseFixtures(_ folder: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(folder)")
}

struct PrefrontalSpendLimitNoticeReadTests {
    /// The notice list keeps the unread system attention row for a refused spend.
    @Test func theBellKeepsTheSystemAttentionNotice() throws {
        let sample = try sample("app-refused")
        let envelope = try JSONSerialization.data(withJSONObject: ["result": #require(sample["result"])])
        let body = try FedManagementClient.decodeReply(body: envelope, method: FedOperation.noticeList.rawValue)
        let page = try JSONDecoder().decode(NoticePage.self, from: body)
        #expect(page.notices.count == 1, "A successfully decoded page must not silently drop the spend limit row.")
        let notice = try #require(page.notices.first)
        #expect(notice.id == 1)
        #expect(notice.senderKind == "system")
        #expect(notice.attributedAgentID == nil)
        #expect(notice.prefix == "spend-limit")
        #expect(notice.title == "Spend limit reached")
        #expect(notice.body?.contains("Paid work that would cross it is refused") == true)
        #expect(notice.isUnread && notice.severity == "attention")
    }

    /// The phone recognizes the spend limit push as a system attention notice.
    @Test func thePushUsesTheExistingNoticeKind() throws {
        let sample = try sample("phone-push-refused")
        let payload = try #require(sample["payload"] as? [String: Any])
        let plaintext = try JSONSerialization.data(withJSONObject: payload)
        let notice = try #require(PushPayloadReader.notice(inPlaintext: plaintext))
        #expect(notice.noticeId == 1)
        #expect(notice.sender.kind == "system")
        #expect(notice.notificationTitle == "Spend limit reached")
        #expect(notice.severity == "attention")
    }

    private func sample(_ name: String) throws -> [String: Any] {
        let url = releaseFixtures("spend-limit-notice-v1").appendingPathComponent("spend-limit-notice.json")
        let data = try Data(contentsOf: url)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let samples = try #require(object["samples"] as? [[String: Any]])
        return try #require(samples.first { $0["name"] as? String == name })
    }
}

struct PrefrontalWakeRecordsReadTests {
    /// The session wake reader preserves the published items, omission counts, and reference keys.
    @Test func everyPublishedWakeBodyDecodesThroughTheSessionReader() throws {
        let directory = releaseFixtures("wake-records-v1")
        let samples = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(!samples.isEmpty)
        for sample in samples {
            do {
                try checkWake(sample)
            } catch {
                Issue.record("\(sample.lastPathComponent): \(error)")
            }
        }
    }

    private func checkWake(_ sample: URL) throws {
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
        let write = try #require(fields["write"] as? [String: Any])
        let body = try #require(write["body"] as? [String: Any])
        let sendID = try #require(write["send_id"] as? String)

        // The producer samples are display.write arguments. The phone reads
        // the stored body by send id via Occipital's session.wake_records.
        let envelope = try JSONSerialization.data(withJSONObject: ["result": ["messages": [sendID: body]]])
        let result = try FedManagementClient.decodeReply(body: envelope, method: FedOperation.recordedObjects.rawValue)
        let reply = try SessionWakeRecordsReply.decode(result)
        let wake = try #require(reply.messages[sendID])
        let items = try #require(body["items"] as? [[String: Any]])
        #expect(wake.items.count == items.count, "\(sample.lastPathComponent)")
        #expect(wake.omittedItems == body["omittedItems"] as? Int, "\(sample.lastPathComponent)")
        for (item, wire) in zip(wake.items, items) {
            #expect(item.kind == wire["kind"] as? String, "\(sample.lastPathComponent)")
            #expect(item.excerpt == wire["excerpt"] as? String, "\(sample.lastPathComponent)")
            if let refs = wire["refs"] as? [String: Any] {
                #expect(Set(item.refs.keys) == Set(refs.keys), "\(sample.lastPathComponent)")
            }
        }

        if sample.lastPathComponent == "spend_limit_reached.json" {
            guard case let .notice(card)? = wake.items.first?.card,
                  case let .notice(title) = card.content else {
                Issue.record("The spend limit wake did not produce a notice card.")
                return
            }
            #expect(title == "Spend limit")
        }
    }
}
