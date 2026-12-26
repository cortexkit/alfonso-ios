import Foundation
import SubcFed
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

enum ModuleNoticeTestData {
    static func object(_ name: String) throws -> [String: Any] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/module-notice-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func samples() throws -> [[String: Any]] {
        try #require(object("module-notice")["samples"] as? [[String: Any]])
    }

    static func sample(_ name: String) throws -> [String: Any] {
        try #require(samples().first { $0["name"] as? String == name })
    }

    static func page() throws -> NoticePage {
        try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(#require(sample("app-list")["result"])))
    }

    static func push() throws -> [String: Any] {
        try #require(sample("push-plaintext")["payload"] as? [String: Any])
    }
}

@Suite @MainActor struct ModuleNoticeTests {
    @Test func everyProducerSampleReplaysThroughProductionDecodersAndBell() async throws {
        let samples = try ModuleNoticeTestData.samples()
        #expect(samples.count == 9)
        var lists = 0
        var replies = 0
        var pushes = 0
        for sample in samples {
            if let payload = sample["payload"] as? [String: Any] {
                let notice = try #require(PushPayloadReader.notice(inPlaintext: NoticeTestData.bytes(payload)))
                #expect(notice.sender.kind == "module")
                #expect(notice.sender.id == "reserved:callosum")
                #expect(notice.sender.attributedAgentID == nil)
                var pictures: [String] = []
                let delivered = try deliver(payload) { pictures.append($0); return nil }
                #expect(delivered.title == "Connected Devices")
                #expect(delivered.body == "Test iPhone registered another approval key")
                #expect(delivered.threadIdentifier.isEmpty)
                #expect(delivered.subtitle.isEmpty)
                #expect(pictures.isEmpty)
                #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(1))
                #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedNotice)
                pushes += 1
                continue
            }
            let method = try #require(sample["method"] as? String)
            let envelope = try sample["reply"] ?? ["result": #require(sample["result"])]
            if sample["name"] as? String == "non-allowlisted" {
                do {
                    _ = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(envelope), method: method)
                    Issue.record("The refused module post must remain an error")
                } catch {
                    #expect(error.managementCode == "notice.module_principal_refused")
                }
                replies += 1
                continue
            }
            let body = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(envelope), method: method)
            switch method {
            case "notice.list":
                let page = try JSONDecoder().decode(NoticePage.self, from: body)
                #expect(page.notices.count == 1)
                #expect(page.mutes.count == (sample["name"] as? String == "app-list-muted" ? 1 : 0))
                try await checkBell(page)
                lists += 1
            case "notice.mute":
                let mute = try JSONDecoder().decode(NoticeMute.self, from: body)
                #expect(mute.senderKind == "module")
                #expect(mute.senderId == "reserved:callosum")
                #expect(mute.senderName == "Connected Devices")
                #expect(mute.prefix == nil)
                replies += 1
            default:
                let reply = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                if method == "notice.post" {
                    #expect(reply["id"] as? Int == 1)
                    #expect(reply["outcome"] as? String == (sample["name"] as? String == "post-key-update" ? "updated" : "created"))
                } else {
                    #expect(method == "notice.resolve")
                    #expect(reply["id"] as? Int == 1)
                }
                replies += 1
            }
        }
        #expect(lists == 2)
        #expect(replies == 6)
        #expect(pushes == 1)

        let watch = try ModuleNoticeTestData.object("notice-watch")
        let hints = [try #require(watch["reply"])] + (try #require(watch["changes"] as? [Any]))
        #expect(hints.count == 4)
        var states: [String] = []
        var muteCounts: [Int] = []
        for value in hints {
            let hint = try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes(value))
            #expect(hint.isValid)
            for change in hint.changed ?? [] {
                try await checkBell(change.row)
                states += change.row.notices.map(\.state)
                muteCounts.append(change.row.mutes.count)
            }
        }
        #expect(states == ["unread", "unread", "resolved"])
        #expect(muteCounts == [0, 1, 1])
    }

    @Test func moduleMuteChoicesKeepPrefixFirstAndSenderRequestMatchesProducer() async throws {
        let page = try ModuleNoticeTestData.page()
        let notice = try #require(page.notices.first)
        #expect(notice.muteScopes == [.prefix, .sender])
        var unkeyed = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(notice)) as? [String: Any])
        unkeyed["key"] = NSNull()
        let noKey = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(unkeyed))
        #expect(noKey.muteScopes == [.sender])

        let sample = try ModuleNoticeTestData.sample("app-mute")
        let params = try #require(sample["params"] as? [String: Any])
        let reply = try FedManagementClient.decodeReply(
            body: NoticeTestData.bytes(["result": #require(sample["result"])]), method: "notice.mute")
        let client = NoticeTestClient(page: try JSONEncoder().encode(page))
        await client.enqueue(.noticeMute, .body(reply))
        let store = NoticeStore(computers: [.init(id: "fixture", client: client)])
        await store.refresh()
        let mutedPage = try NoticeTestData.bytes(#require(ModuleNoticeTestData.sample("app-list-muted")["result"]))
        await client.setPage(mutedPage)
        await store.mute(.init(computer: "fixture", noticeID: notice.id), scope: .sender, duration: .forever)
        let calls = await client.calls.filter { $0.0 == "notice.mute" }
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        let wire = try FedManagementClient.wireParams(call.1, harness: "must-not-leak", sessionID: "must-not-leak",
            callerDirectory: "/must-not-leak", method: call.0)
        #expect(try wire.jsonData() == NoticeTestData.bytes(params))
        #expect(store.sentence == nil)
        #expect(store.notices.first?.notice.muted == true)
        let mute = try #require(store.mutes.first)
        #expect(mute.mute.senderKind == "module")
        #expect(mute.mute.senderId == "reserved:callosum")
        #expect(NoticeMuteCopy.muted(mute, notices: store.notices) == "All notices from Connected Devices")
    }

    @Test func futureSenderIsNeutralAndCannotBlankAListOrBorrowAnAgent() async throws {
        let module = try #require(ModuleNoticeTestData.page().notices.first)
        var future = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(module)) as? [String: Any])
        future["id"] = 2
        future["senderKind"] = "future-service"
        future["senderId"] = "ada"
        future["senderName"] = "Future Service"
        future["subjectAgentId"] = "ada"
        let agent = try NoticeTestData.row(id: 3)
        let agentFields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(agent))
        let moduleFields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(module))
        let body = try FedManagementClient.decodeReply(body: NoticeTestData.bytes(["result": [
            "notices": [moduleFields, future, agentFields, ["id": 4, "senderKind": "broken-row"]],
            "mutes": [], "nextCursor": NSNull(),
        ]]), method: "notice.list")
        let page = try JSONDecoder().decode(NoticePage.self, from: body)
        #expect(page.notices.map(\.id) == [1, 2, 3])
        let client = NoticeTestClient(page: body)
        let store = NoticeStore(computers: [.init(id: "fixture", client: client)])
        await store.refresh()
        #expect(Set(store.notices.map(\.notice.id)) == [1, 2, 3])
        #expect(store.readFailureSentences.isEmpty)
        let model = AttentionModel()
        model.notices = store
        let face = UIImage()
        model.noticeFaces = ["ada": face, "reserved:callosum": face]
        model.noticeNames = ["ada": "Renamed agent", "reserved:callosum": "Wrong agent"]
        let directory = AgentCreatureDirectory()
        directory.update([], projects: ["ada": ProjectInformation(id: "agent-project")])
        for row in store.notices where row.notice.senderKind != "agent" {
            for expanded in [false, true] {
                var card = NoticeCard(row: row, model: model, now: .now, expanded: expanded)
                card.referenceDirectory = directory
                #expect(card.name == (row.notice.id == 1 ? "Connected Devices" : "Future Service"))
                #expect(card.neutralSenderIcon == "sparkle")
                #expect(card.face == nil)
                #expect(card.referenceProject == nil)
                #expect(row.notice.attributedAgentID == nil)
            }
        }
        let agentRow = try #require(store.notices.first { $0.notice.id == 3 })
        let agentCard = NoticeCard(row: agentRow, model: model, now: .now)
        #expect(agentCard.name == "Renamed agent")
        #expect(agentCard.face === face)
        #expect(agentCard.neutralSenderIcon == nil)
        let system = try NoticeTestData.row(system: true)
        #expect(NoticeCard(row: .init(id: .init(computer: "fixture", noticeID: system.id), notice: system),
            model: model, now: .now).neutralSenderIcon == "sparkle")

        var payload = try ModuleNoticeTestData.push()
        payload["sender"] = ["kind": "future-service", "id": "ada", "name": "Future Service", "subject": "ada"]
        #expect(try PushPayloadReader.notice(inPlaintext: NoticeTestData.bytes(payload))?.sender.attributedAgentID == nil)
        var pictures: [String] = []
        let delivered = try deliver(payload) { pictures.append($0); return nil }
        #expect(delivered.title == "Future Service")
        #expect(delivered.threadIdentifier.isEmpty)
        #expect(pictures.isEmpty)
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(1))
    }

    private func checkBell(_ page: NoticePage) async throws {
        let client = NoticeTestClient(page: try JSONEncoder().encode(page))
        let store = NoticeStore(computers: [.init(id: "fixture", client: client)])
        await store.refresh()
        #expect(store.notices.count == 1)
        #expect(store.mutes.count == page.mutes.count)
        #expect(store.readFailureSentences.isEmpty)
        let row = try #require(store.notices.first)
        #expect(row.notice.senderKind == "module")
        #expect(row.notice.senderId == "reserved:callosum")
        #expect(row.notice.attributedAgentID == nil)
        let model = AttentionModel()
        model.notices = store
        model.noticeNames = ["reserved:callosum": "Not a Fonso"]
        model.noticeFaces = ["reserved:callosum": UIImage()]
        for expanded in [false, true] {
            let card = NoticeCard(row: row, model: model, now: .now, expanded: expanded)
            #expect(card.name == "Connected Devices")
            #expect(card.face == nil)
            #expect(card.referenceProject == nil)
            #expect(card.neutralSenderIcon == "sparkle")
        }
        await client.enqueue(.noticeRead, .body(try NoticeTestData.bytes(["id": row.notice.id, "state": "read"])))
        await store.open(row.id)
        #expect(store.opened == row.id)
        for mute in store.mutes {
            #expect(NoticeMuteCopy.muted(mute, notices: store.notices) == "All notices from Connected Devices")
        }
    }

    private func deliver(_ payload: [String: Any], picture: @escaping (String) -> Data?) throws -> UNNotificationContent {
        let harness = AuthenticatedPushHarness()
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "You have a new notice"
        content.userInfo = [PushPayloadKeys.sealedBlob: try harness.seal(NoticeTestData.bytes(payload)).base64EncodedString()]
        var result: UNNotificationContent?
        let service = NotificationService(
            sealingKeys: { [harness.phone] }, senderComputers: { try harness.computers() },
            replayMarks: { harness.marks }, pictureDataForAgent: picture)
        service.didReceive(UNNotificationRequest(identifier: "notice-1", content: content, trigger: nil)) { result = $0 }
        return try #require(result)
    }
}
