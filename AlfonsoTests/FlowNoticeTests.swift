import Foundation
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

enum FlowNoticeTestData {
    static func object(_ name: String) throws -> [String: Any] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/flow-notice-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func sample(_ name: String) throws -> [String: Any] {
        let samples = try #require(object("flow-notice")["samples"] as? [[String: Any]])
        return try #require(samples.first { $0["name"] as? String == name })
    }

    static func page() throws -> NoticePage {
        try JSONDecoder().decode(NoticePage.self, from: NoticeTestData.bytes(#require(sample("app-read")["result"])))
    }

    static func push() throws -> [String: Any] {
        try #require(sample("phone-push")["payload"] as? [String: Any])
    }
}

@Suite @MainActor struct FlowNoticeTests {
    @Test func appAndWatchSamplesKeepTheFlowAndItsSubjectSeparate() throws {
        let row = try #require(FlowNoticeTestData.page().notices.first)
        #expect(row.senderKind == "flow")
        #expect(row.senderId == "flow-x")
        #expect(row.subjectAgentId == "ag_test")
        #expect(row.senderName == "TEST (flow: Nightly build check)")

        let watch = try FlowNoticeTestData.object("notice-watch")
        let resync = try JSONDecoder().decode(UserNoticeWatchHint.self,
            from: NoticeTestData.bytes(#require(watch["reply"])))
        #expect(resync.isValid)
        let changes = try #require(watch["changes"] as? [Any])
        #expect(changes.count == 1)
        let hint = try JSONDecoder().decode(UserNoticeWatchHint.self, from: NoticeTestData.bytes(changes[0]))
        #expect(hint.isValid)
        let watched = try #require(hint.changed?.first?.row.notices.first)
        #expect(watched.senderKind == "flow")
        #expect(watched.senderId == "flow-watch")
        #expect(watched.subjectAgentId == "ag_flow_author")
        #expect(watched.senderName == "TEST (flow: Nightly build check)")
    }

    @Test func flowCardUsesTheSubjectFaceAndProjectButKeepsTheCoreName() throws {
        let row = try #require(FlowNoticeTestData.page().notices.first)
        let model = AttentionModel()
        let face = UIImage()
        model.noticeFaces = ["ag_test": face, "flow-x": UIImage()]
        model.noticeNames = ["ag_test": "Renamed agent", "flow-x": "Not the flow label"]
        let directory = AgentCreatureDirectory()
        let project = ProjectInformation(id: "subject-project", name: "Release")
        directory.update([], projects: ["ag_test": project, "flow-x": ProjectInformation(id: "wrong-project")])
        var card = NoticeCard(row: .init(id: .init(computer: "fixture", noticeID: row.id), notice: row),
            model: model, now: .now)
        card.referenceDirectory = directory
        #expect(card.face === face)
        #expect(card.referenceProject == project)
        #expect(card.name == "TEST (flow: Nightly build check)")
    }

    @Test func absentOrUnknownSubjectHasNoPictureOrProject() throws {
        let row = try #require(FlowNoticeTestData.page().notices.first)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        let model = AttentionModel()
        model.noticeFaces = ["flow-x": UIImage()]
        let directory = AgentCreatureDirectory()
        directory.update([], projects: ["flow-x": ProjectInformation(id: "wrong-project")])
        for subject in [nil, "unknown-agent"] as [String?] {
            fields["subjectAgentId"] = subject
            let decoded = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
            #expect(decoded.subjectAgentId == subject)
            var card = NoticeCard(row: .init(id: .init(computer: "fixture", noticeID: row.id), notice: decoded),
                model: model, now: .now)
            card.referenceDirectory = directory
            #expect(card.face == nil)
            #expect(card.referenceProject == nil)
            #expect(card.name == "TEST (flow: Nightly build check)")
        }
    }

    @Test func flowMuteUsesNoticeIDAndDecodedMuteName() async throws {
        let notice = try #require(FlowNoticeTestData.page().notices.first)
        #expect(notice.muteScopes == [.prefix])
        let reply = try NoticeTestData.bytes([
            "muteId": 9, "senderKind": "flow", "senderId": "flow-x",
            "senderName": "TEST (flow: Nightly build check)", "prefix": "cost", "until": NSNull(),
        ])
        let mute = try JSONDecoder().decode(NoticeMute.self, from: reply)
        #expect(mute.senderKind == notice.senderKind)
        #expect(mute.senderId == notice.senderId)
        let client = NoticeTestClient(page: try NoticeTestData.page([notice], mutes: [mute]))
        await client.enqueue(.noticeMute, .body(reply))
        let store = NoticeStore(computers: [.init(id: "fixture", client: client)])
        await store.refresh()
        await store.mute(.init(computer: "fixture", noticeID: notice.id), scope: .prefix, duration: .day)
        let calls = await client.calls.filter { $0.0 == "notice.mute" }
        #expect(calls.count == 1)
        let params = try #require(calls.first?.1)
        #expect(params.count == 3)
        #expect(params["noticeId"] as? Int64 == 1)
        #expect(params["scope"] as? String == "prefix")
        #expect(params["duration"] as? String == "1d")
        let muted = try #require(store.mutes.first)
        #expect(NoticeMuteCopy.muted(muted, notices: store.notices) == "Some notices from TEST (flow: Nightly build check)")
    }

    @Test func pushSampleUsesSubjectAttributionAndExistingNoticeTap() throws {
        let payload = try FlowNoticeTestData.push()
        let notice = try #require(PushPayloadReader.notice(inPlaintext: NoticeTestData.bytes(payload)))
        #expect(notice.sender.kind == "flow")
        #expect(notice.sender.id == "flow-x")
        #expect(notice.sender.subject == "ag_test")
        #expect(notice.sender.name == "TEST (flow: Nightly build check)")
        var pictures: [String] = []
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        let delivered = try deliver(payload) { pictures.append($0); return image }
        #expect(pictures == ["ag_test"])
        #expect(delivered.title == "TEST (flow: Nightly build check)")
        #expect(delivered.threadIdentifier == "ag_test")
        #expect(delivered.body == "Nightly build failed on main\nThe release build stopped at the link step.")
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedNotice)
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(1))
    }

    @Test func pushSubjectLimitCountsUTF8BytesAndNeverFallsBackToFlowID() throws {
        for subject in [nil, String(repeating: "é", count: 32), String(repeating: "é", count: 33)] as [String?] {
            var payload = try FlowNoticeTestData.push()
            var sender = try #require(payload["sender"] as? [String: Any])
            sender["subject"] = subject
            payload["sender"] = sender
            var pictures: [String] = []
            let delivered = try deliver(payload) { pictures.append($0); return nil }
            let accepted = subject != nil && subject!.utf8.count <= 64
            #expect(pictures == (accepted ? [subject!] : []))
            #expect(delivered.threadIdentifier == (accepted ? subject! : ""))
            #expect(delivered.title == "TEST (flow: Nightly build check)")
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(1))
        }
    }

    private func deliver(_ fields: [String: Any], picture: @escaping (String) -> Data?) throws -> UNNotificationContent {
        let harness = AuthenticatedPushHarness()
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "You have a new notice"
        content.userInfo = [PushPayloadKeys.sealedBlob: try harness.seal(NoticeTestData.bytes(fields)).base64EncodedString()]
        var result: UNNotificationContent?
        let service = NotificationService(
            sealingKeys: { [harness.phone] }, senderComputers: { try harness.computers() },
            replayMarks: { harness.marks }, pictureDataForAgent: picture)
        service.didReceive(UNNotificationRequest(identifier: "notice-1", content: content, trigger: nil)) { result = $0 }
        return try #require(result)
    }
}
