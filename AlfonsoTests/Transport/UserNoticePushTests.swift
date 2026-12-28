import AvatarKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

struct UserNoticePushTests {
    @Test @MainActor func agentMessagePushShowsSenderAndExcerpt() throws {
        let sample = try agentMessageSample("attention_with_key")
        let delivered = try deliver(sample.fields, collapseID: sample.collapseID)
        #expect(delivered.title == "head-a")
        #expect(delivered.body == "Release is blocked")
        #expect(delivered.threadIdentifier == "head-a")
    }

    private struct AgentMessageSample {
        let fields: [String: Any]
        let collapseID: String
        let level: UNNotificationInterruptionLevel
        var plaintext: Data { get throws { try JSONSerialization.data(withJSONObject: fields) } }
    }

    private func agentMessageRecords() throws -> [[String: Any]] {
        let file = Self.folder.deletingLastPathComponent()
            .appendingPathComponent("agent-message-push-v1/agent-message-push-samples.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
    }

    private func agentMessageSample(_ tag: String) throws -> AgentMessageSample {
        let record = try #require(try agentMessageRecords().first { $0["tag"] as? String == tag })
        let fields = try #require(record["plaintext"] as? [String: Any])
        let submit = try #require(record["submit"] as? [String: Any])
        let params = try #require(submit["params"] as? [String: Any])
        let collapseID = try #require(params["collapse_id"] as? String)
        let level = try #require(params["interruption_level"] as? String)
        return AgentMessageSample(fields: fields, collapseID: collapseID,
            level: level == "time-sensitive" ? .timeSensitive : .active)
    }

    @Test @MainActor func everyAgentMessageVectorDecodesAndUsesTheProducerCollapseID() throws {
        let expectedBodies = [
            "attention_with_key": "Release is blocked", "attention_without_key": "Attention without a key",
            "urgent": "Urgent without a key", "key_update_escalation": "Needs approval now",
            "key_update_coalesced": "Build needs input",
        ]
        let records = try agentMessageRecords()
        #expect(Set(records.compactMap { $0["tag"] as? String })
            == Set(expectedBodies.keys).union(["key_retraction", "attention_summary", "desktop"]))
        for record in records {
            let tag = try #require(record["tag"] as? String)
            if tag == "desktop" {
                #expect(record["deliver"] as? String == "desktop")
                #expect(record["plaintext"] == nil && record["submit"] is NSNull)
                continue
            }
            let sample = try agentMessageSample(tag)
            let plaintext = try sample.plaintext
            switch tag {
            case "key_retraction":
                #expect(PushPayloadReader.retraction(inPlaintext: plaintext)
                    == .agentMessage(sample.collapseID, agentID: "head-a", eventAtMs: 102))
            case "attention_summary":
                let summary = try #require(PushPayloadReader.noticeSummary(inPlaintext: plaintext))
                #expect(summary.count == 2 && summary.noticeIds == [4, 3])
                let delivered = try deliver(sample.fields, collapseID: sample.collapseID)
                #expect(delivered.title == "Alfonso" && delivered.body == "2 notices from head-a.")
                #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(nil))
            default:
                let message = try #require(PushPayloadReader.agentMessage(inPlaintext: plaintext))
                #expect(message.collapseID == sample.collapseID)
                var pictures: [String] = []
                let delivered = try deliver(sample.fields, collapseID: sample.collapseID, interruptionLevel: sample.level) {
                    pictures.append($0)
                    return nil
                }
                #expect(delivered.title == "head-a" && delivered.body == expectedBodies[tag])
                #expect(delivered.subtitle.isEmpty && delivered.threadIdentifier == "head-a")
                #expect(delivered.interruptionLevel == sample.level)
                #expect(pictures == ["head-a"])
                #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .agentMessage(AgentMessageRoute(
                    agentID: "head-a", callKey: try #require(sample.fields["callKey"] as? String), sessionID: "session-1")))
            }
        }
    }

    @Test @MainActor func agentMessageShowsPlainTextAndDoesNotConsumeRefusedStamps() throws {
        let sample = try agentMessageSample("attention_with_key")
        let harness = AuthenticatedPushHarness()
        var fields = sample.fields
        fields["excerpt"] = "**Release** \u{202E}needs `review` of the [build](https://example.com)."
        let wrongCollapse = try deliver(fields, collapseID: "other", harness: harness)
        #expect(wrongCollapse.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.collapseIDMismatch)
        let malformed = fields.merging(["askId": "unrelated"]) { _, extra in extra }
        let refused = try deliver(malformed, collapseID: sample.collapseID, harness: harness)
        #expect(NotificationTapClaim(userInfo: refused.userInfo) == .nothing)
        let accepted = try deliver(fields, collapseID: sample.collapseID, harness: harness)
        #expect(accepted.body == "Release needs review of the build.")
    }

    @Test @MainActor func newerAgentMessagesReplaceTheConditionAndReplayKeepsTheNewerBanner() throws {
        for tag in ["key_update_escalation", "key_update_coalesced"] {
            let newer = try agentMessageSample(tag)
            let older = try agentMessageSample("attention_with_key")
            let harness = AuthenticatedPushHarness()
            var start = older.fields
            start["key"] = newer.fields["key"]
            let first = try deliver(start, collapseID: newer.collapseID, harness: harness)
            #expect(first.body == "Release is blocked")
            let changed = try deliver(newer.fields, collapseID: newer.collapseID,
                interruptionLevel: newer.level, harness: harness)
            #expect(changed.body != first.body && changed.interruptionLevel == .timeSensitive)
            let prior = UNNotificationRequest(identifier: newer.collapseID, content: changed, trigger: nil)
            for replay in [start, newer.fields] {
                let kept = try deliver(replay, collapseID: newer.collapseID, harness: harness,
                    previouslyDelivered: [prior])
                #expect(kept.body == changed.body && kept.interruptionLevel == .timeSensitive)
                #expect(NotificationTapClaim(userInfo: kept.userInfo) == NotificationTapClaim(userInfo: changed.userInfo))
            }
        }
    }

    @Test @MainActor func retractionRequiresTheSameAgentAndACurrentStampAndClearsOnlyItsBanner() throws {
        let start = try agentMessageSample("attention_with_key")
        let newer = try agentMessageSample("key_update_escalation")
        let retraction = try agentMessageSample("key_retraction")
        let harness = AuthenticatedPushHarness()
        let previous = try deliver(newer.fields, collapseID: newer.collapseID, harness: harness)
        let stored = try #require(NotificationReconcileRunner.agentMessage(in: previous.userInfo))
        func open(_ fields: [String: Any]) throws -> AppPushOpening.Outcome {
            let blob = try harness.seal(JSONSerialization.data(withJSONObject: fields))
            return AppPushOpening.open(blob, sealingKeys: { [harness.phone] },
                senderComputers: { try harness.computers() }, marks: harness.marks)
        }
        let wrongAgent = retraction.fields.merging(["agentId": "head-b", "eventAtMs": 103]) { _, value in value }
        #expect(try open(wrongAgent) == .refused(PushExtensionStage.replay))
        let stale = retraction.fields.merging(["eventAtMs": 101]) { _, value in value }
        #expect(try open(stale) == .refused(PushExtensionStage.replay))
        guard case let .opened(plaintext, origin) = try open(retraction.fields),
              case let .retraction(route) = SilentPushRoute(plaintext: plaintext) else {
            Issue.record("Expected an authenticated retraction"); return
        }
        let computer = try #require(origin)
        let release = start.collapseID
        let delivered = [
            DeliveredNotification(id: release, askID: nil, agentMessage: stored, verifiedComputerID: computer),
            DeliveredNotification(id: release, askID: release, verifiedComputerID: computer),
            DeliveredNotification(id: release, askID: nil, elicitationID: release, verifiedComputerID: computer),
            DeliveredNotification(id: "other", askID: nil, agentMessage: stored, verifiedComputerID: computer),
            DeliveredNotification(id: release, askID: nil,
                agentMessage: .init(collapseID: release, agentID: "head-b", eventAtMs: 101), verifiedComputerID: computer),
            DeliveredNotification(id: release, askID: nil,
                agentMessage: .init(collapseID: release, agentID: "head-a", eventAtMs: 103), verifiedComputerID: computer),
        ]
        #expect(NotificationReconcile.notificationIDs(clearedBy: route, delivered: delivered, computerID: computer) == [release])
        #expect(try open(retraction.fields) == .refused(PushExtensionStage.replay))
        let lateDelivery = try deliver(start.fields, collapseID: start.collapseID, harness: harness)
        #expect(lateDelivery.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.replay)
    }

    @Test @MainActor func agentMessageFailuresKeepOnlyContentFreeDiagnostics() throws {
        let sample = try agentMessageSample("attention_with_key")
        let harness = AuthenticatedPushHarness()
        let history = PushFailureHistory(fileURL: harness.marks.fileURL.deletingLastPathComponent()
            .appendingPathComponent("push-failures.json"))
        var fields = sample.fields
        fields["excerpt"] = "private excerpt"
        _ = try deliver(fields, collapseID: sample.collapseID, harness: harness, failureHistory: history)
        #expect(history.entries().isEmpty)
        _ = try deliver(fields, collapseID: sample.collapseID, harness: harness, failureHistory: history)
        _ = try deliver(fields, collapseID: "wrong", harness: harness, failureHistory: history)
        fields["sender"] = nil
        _ = try deliver(fields, collapseID: sample.collapseID, harness: harness, failureHistory: history)
        #expect(history.entries().map(\.stage) == [PushExtensionStage.noAskID,
            PushExtensionStage.collapseIDMismatch, PushExtensionStage.replay])
        #expect(history.entries().map(\.kind) == ["agent_message", "agent_message", "agent_message"])
        let stored = try String(contentsOf: history.fileURL, encoding: .utf8)
        for privateValue in ["private excerpt", "release", "key-start", "head-a", "session-1"] {
            #expect(!stored.contains(privateValue))
        }
    }

    @Test @MainActor func exportsAgentMessageLockScreenPreviews() async throws {
        let avatar = ResolvedAgentAvatar(agentId: "head-a", fingerprint: "agent-message-preview",
            genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
            type: classicAvatarType, version: 2)
        let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 60, height: 60), scale: 3)
        await AvatarRenderer.shared.prepare([request])
        let creature = try #require(AvatarRenderer.shared.cachedImage(request))
        let bytes = try #require(NotificationPictureWriter.picture(creature: creature))
        let picture = try #require(UIImage(data: bytes))
        let folder = try TestRenders.folder("agent-message-push")
        for (tag, name) in [("attention_with_key", "attention"), ("urgent", "urgent")] {
            let sample = try agentMessageSample(tag)
            let banner = try deliver(sample.fields, collapseID: sample.collapseID, interruptionLevel: sample.level) {
                $0 == "head-a" ? bytes : nil
            }
            #expect(banner.userInfo[PushPayloadKeys.senderPictureAgentID] as? String == "head-a")
            for dark in [false, true] {
                let renderer = ImageRenderer(content: AgentMessageLockScreenPreview(
                    banner: banner, picture: picture, dark: dark))
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                let appearance = dark ? "dark" : "light"
                if let folder { try data.write(to: folder.appendingPathComponent("\(name)-\(appearance).png"), options: .atomic) }
            }
        }
    }

    private static let folder = TestFolders.fixtures
        .appendingPathComponent("user-notice-push-v1")

    private func samples() throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            Self.folder.appendingPathComponent("user-notice-push-samples.json"))) as? [[String: Any]])
    }

    @MainActor
    private func deliver(
        _ fields: [String: Any], collapseID: String,
        interruptionLevel: UNNotificationInterruptionLevel = .active,
        harness: AuthenticatedPushHarness = AuthenticatedPushHarness(),
        failureHistory: PushFailureHistory? = nil,
        previouslyDelivered: [UNNotificationRequest] = [],
        pictureDataForAgent: @escaping (String) -> Data? = { _ in nil }
    ) throws -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = fields["kind"] as? String == "notice_summary"
            ? "You have new notices" : "You have a new notice"
        content.interruptionLevel = interruptionLevel
        content.userInfo = [PushPayloadKeys.sealedBlob:
            try harness.seal(JSONSerialization.data(withJSONObject: fields)).base64EncodedString()]
        let request = UNNotificationRequest(identifier: collapseID, content: content, trigger: nil)
        var result: UNNotificationContent?
        let service = NotificationService(
            sealingKeys: { [harness.phone] }, senderComputers: { try harness.computers() },
            replayMarks: { harness.marks }, pictureDataForAgent: pictureDataForAgent,
             failureHistory: { failureHistory }, deliveredNotifications: { $0(previouslyDelivered) },
             tapKey: { SymmetricKey(data: Data(repeating: 42, count: 32)) }, computerName: { _ in "Studio" })
        service.didReceive(request) { result = $0 }
        return try #require(result, "the extension must deliver even when a notice is unreadable")
    }

    /// The sender's recordings of notices and summaries that name their
    /// computer in the id. Every one must open and keep its place.
    @Test @MainActor func recordedNoticesThatNameTheirComputerOpen() throws {
        var opened = 0
        for name in ["user-notice-push", "agent-message-push"] {
            let file = Self.folder.deletingLastPathComponent().appendingPathComponent("\(name)-v1/\(name)-samples.json")
            let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
            for record in records {
                guard let fields = record["plaintext"] as? [String: Any], let id = fields["notificationId"] as? String else { continue }
                let params = try #require((record["submit"] as? [String: Any])?["params"] as? [String: Any])
                #expect(params["collapse_id"] as? String == id)
                let delivered = try deliver(fields, collapseID: id)
                #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedNotice, "\(id)")
                let bare = String(id.prefix { $0 != "." })
                let mismatched = try deliver(fields, collapseID: bare)
                #expect(mismatched.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.notificationIDMismatch)
                opened += 1
            }
        }
        #expect(opened == 6)
    }

    /// A notice can carry `words`, its text as codes. The app and the alert write it from them, with the name of its computer.
    @Test @MainActor func aNoticeWithCodesForItsTextNamesItsComputer() throws {
        let folder = Self.folder.deletingLastPathComponent().appendingPathComponent("notice-words-v1")
        func cases(_ file: String) throws -> [[String: Any]] {
            try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(file))) as? [[String: Any]])
        }
        func page(_ rows: [[String: Any]]) throws -> NoticePage {
            try JSONDecoder().decode(NoticePage.self, from: JSONSerialization.data(withJSONObject: ["notices": rows, "mutes": [Any]()]))
        }
        let rows = try cases("app.json").map { try #require($0["row"] as? [String: Any]) }
        let shown = try page(rows)
        #expect(rows.count == 43 && rows.count { $0["words"] != nil } == 42)
        #expect(shown.notices.map(\.title) == rows.map { $0["title"] as? String })
        #expect(shown.notices.map(\.body) == rows.map { $0["body"] as? String })
        let wordless = try page(rows.map { $0.filter { $0.key != "words" } }).notices
        #expect(shown.notices.map { var notice = $0; notice.words = nil; return notice } == wordless)
        // An older computer sends no words. Its notices stay as they came.
        #expect(wordless.map { $0.said(by: "Studio") } == wordless)

        // The list says them anew, so that a computer has its name in the place of "this computer" and "here".
        let said = shown.notices.map { $0.said(by: "Studio", languages: ["en"]) }
        for (notice, filed) in zip(said, wordless) {
            let text = "\(notice.title) \(notice.body ?? "")", came = "\(filed.title) \(filed.body ?? "")"
            #expect(!text.contains("this computer"), "\(text)")
            let namesIt = ["this computer", "chat is here", "chats are here", "projects are here", "The copy here"].contains { came.contains($0) }
            #expect(text.contains("Studio") == namesIt, "\(text)")
            #expect((notice.body == nil) == (filed.body == nil))
        }
        let gone = try #require(rows.firstIndex { ($0["title"] as? String) == "Key Guard was turned off on this computer." })
        #expect(said[gone].title == "Key Guard was turned off on Studio.")
        #expect(shown.notices[gone].said(by: "Studio", languages: ["de"]).title != said[gone].title)

        let pushes = try cases("push.json")
        #expect(pushes.count == 2)
        for push in pushes {
            let fields = try #require(push["plaintext"] as? [String: Any])
            let params = try #require((push["submit"] as? [String: Any])?["params"] as? [String: Any])
            let delivered = try deliver(fields, collapseID: try #require(params["collapse_id"] as? String))
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedNotice)
            let title = try #require(fields["title"] as? String), body = try #require(fields["body"] as? String)
            let lines = delivered.body.components(separatedBy: "\n")
            #expect(delivered.title == "Alfonso" && lines.first?.isEmpty == false)
            // With codes the text is the shared library's, which can be newer than the computer's.
            if fields["words"] == nil { #expect(delivered.body == "\(title)\n\(body)") }
            #expect(lines.count == "\(title)\n\(body)".components(separatedBy: "\n").count)
        }
        #expect(pushes.count { ($0["plaintext"] as? [String: Any])?["words"] != nil } == 1)

        // The same alert for a notice that says "this computer".
        var fields = try #require(pushes[0]["plaintext"] as? [String: Any])
        for name in ["title", "body", "words"] { fields[name] = rows[gone][name] }
        let params = try #require((pushes[0]["submit"] as? [String: Any])?["params"] as? [String: Any])
        let delivered = try deliver(fields, collapseID: try #require(params["collapse_id"] as? String))
        #expect(delivered.body.hasPrefix("Key Guard was turned off on Studio.") && !delivered.body.contains("this computer"))
    }

    @Test @MainActor func urgentAgentSampleShowsItsSenderAndWords() throws {
        let sample = try #require(try samples().first { $0["tag"] as? String == "urgent_agent_notice" })
        let fields = try #require(sample["plaintext"] as? [String: Any])
        let params = try #require((sample["submit"] as? [String: Any])?["params"] as? [String: Any])
        let delivered = try deliver(fields, collapseID: try #require(params["collapse_id"] as? String))
        #expect(delivered.title == "Ada")
        #expect(delivered.body == "Release validation failed\nThe checkout smoke test failed. Please review the release before publishing.")
        #expect(delivered.threadIdentifier == "agent-a")
    }

    @Test @MainActor func allFiveProducerSamplesReplayThroughTheDecoderAndExtension() throws {
        let records = try samples()
        #expect(records.count == 5)
        for record in records {
            let tag = try #require(record["tag"] as? String)
            let fields = try #require(record["plaintext"] as? [String: Any])
            let submit = try #require(record["submit"] as? [String: Any])
            let params = try #require(submit["params"] as? [String: Any])
            let collapseID = try #require(params["collapse_id"] as? String)
            let level: UNNotificationInterruptionLevel = params["interruption_level"] as? String == "time-sensitive"
                ? .timeSensitive : .active
            var pictureIDs: [String] = []
            let delivered = try deliver(fields, collapseID: collapseID, interruptionLevel: level) {
                pictureIDs.append($0)
                return nil
            }
            let plaintext = try JSONSerialization.data(withJSONObject: fields)
            #expect(delivered.subtitle.isEmpty)
            #expect(delivered.interruptionLevel == level)
            #expect(delivered.userInfo[PushPayloadKeys.machineID] as? String == "machine-from-hello")
            #expect(delivered.userInfo[PushPayloadKeys.askID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.elicitationID] == nil)
            let noticeID = (fields["noticeId"] as? NSNumber)?.int64Value
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(noticeID))
            #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedNotice)
            switch tag {
            case "urgent_agent_notice":
                let notice = try #require(PushPayloadReader.notice(inPlaintext: plaintext))
                #expect(notice.sender.id == "agent-a")
                #expect(delivered.title == "Ada")
                #expect(delivered.body == "Release validation failed\nThe checkout smoke test failed. Please review the release before publishing.")
                #expect(pictureIDs == ["agent-a"])
                #expect(delivered.threadIdentifier == "agent-a")
                #expect(delivered.userInfo[PushPayloadKeys.noticeID] as? UInt64 == 1)
            case "urgent_system_notice":
                let notice = try #require(PushPayloadReader.notice(inPlaintext: plaintext))
                #expect(notice.sender.kind == "system")
                #expect(delivered.title == "Alfonso")
                #expect(delivered.body == "Nightly backup failed\nThe backup disk is full. Free space before the next scheduled backup.")
                #expect(delivered.interruptionLevel == .timeSensitive)
                #expect(pictureIDs.isEmpty)
                #expect(delivered.threadIdentifier.isEmpty)
                #expect(delivered.userInfo[PushPayloadKeys.noticeID] as? UInt64 == 5)
            case "notice_budget_2000_character_body":
                let notice = try #require(PushPayloadReader.notice(inPlaintext: plaintext))
                let sealedBody = try #require(fields["body"] as? String)
                #expect(notice.title.count == 120)
                #expect(delivered.title == "agent-a")
                #expect(delivered.body == String(repeating: "\"界", count: 60) + "\n" + sealedBody)
                #expect(pictureIDs == ["agent-a"])
                #expect(delivered.threadIdentifier == "agent-a")
                #expect(delivered.userInfo[PushPayloadKeys.noticeID] as? UInt64 == 1)
            case "attention_summary_three_notices_two_senders":
                let summary = try #require(PushPayloadReader.noticeSummary(inPlaintext: plaintext))
                #expect(summary.count == 3)
                #expect(delivered.title == "Alfonso")
                #expect(delivered.body == "3 notices from Ada and Grace.")
                #expect(delivered.userInfo[PushPayloadKeys.noticeIDs] as? [UInt64] == [4, 3, 2])
                #expect(pictureIDs.isEmpty)
            case "notice_summary_budget_180_notices":
                let summary = try #require(PushPayloadReader.noticeSummary(inPlaintext: plaintext))
                #expect(summary.count == 180)
                #expect(summary.senderNames.count < 180)
                #expect(delivered.title == "Alfonso")
                #expect(delivered.body == "180 notices from head-179, head-178 and others.")
                #expect(delivered.userInfo[PushPayloadKeys.noticeIDs] as? [UInt64] == summary.noticeIds)
                #expect(pictureIDs.isEmpty)
            default: Issue.record("unasserted notice sample: \(tag)")
            }
        }
    }

    @Test @MainActor func missingRequiredFieldsKeepApplesFixedLine() throws {
        for record in try samples() {
            var fields = try #require(record["plaintext"] as? [String: Any])
            let submit = try #require(record["submit"] as? [String: Any])
            let params = try #require(submit["params"] as? [String: Any])
            let isSummary = fields["kind"] as? String == "notice_summary"
            fields[isSummary ? "count" : "title"] = nil
            let delivered = try deliver(fields, collapseID: #require(params["collapse_id"] as? String))
            #expect(delivered.title == "Alfonso")
            #expect(delivered.body == (isSummary ? "You have new notices" : "You have a new notice"))
            #expect(delivered.userInfo[PushPayloadKeys.noticeID] == nil)
            #expect(delivered.userInfo[PushPayloadKeys.noticeIDs] == nil)
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .nothing)
        }
    }

    @Test @MainActor func unknownStringsAndAnUnbudgeted2000CharacterBodyStillDisplay() throws {
        let record = try samples()[2]
        let collapseID = try #require(((record["submit"] as? [String: Any])?["params"] as? [String: Any])?["collapse_id"] as? String)
        var fields = try #require(record["plaintext"] as? [String: Any])
        fields["severity"] = "future-severity"
        fields["body"] = String(repeating: "界", count: 2000)
        var sender = try #require(fields["sender"] as? [String: Any])
        sender["kind"] = "future-sender-kind"
        fields["sender"] = sender
        var pictures: [String] = []
        let delivered = try deliver(fields, collapseID: collapseID) { pictures.append($0); return nil }
        #expect(delivered.title == "Ada")
        #expect(delivered.body == "Release validation failed\n" + String(repeating: "界", count: 2000))
        #expect(pictures.isEmpty)
        fields["body"] = nil
        #expect(try deliver(fields, collapseID: collapseID).body == "Release validation failed")
    }

    @Test @MainActor func summaryGrammarDoesNotPromiseACompleteLongSenderList() throws {
        let cases: [(UInt64, [String], String)] = [
            (1, ["Ada"], "1 notice from Ada."),
            (2, ["Ada"], "2 notices from Ada."),
            (3, ["Ada", "Grace"], "3 notices from Ada and Grace."),
            (3, ["Ada", "Grace", "Lin"], "3 notices from Ada, Grace and others."),
            (180, ["Ada", "Grace", "Lin", "Host"], "180 notices from Ada, Grace and others."),
            (1, [], "1 notice."),
            (180, [], "180 notices."),
        ]
        for (count, names, expected) in cases {
            let fields: [String: Any] = ["kind": "notice_summary", "count": count,
                "senderNames": names, "noticeIds": [], "eventAtMs": 1]
            #expect(try deliver(fields, collapseID: "notice-summary").body == expected)
        }
    }

    @Test func noticeSamplesAreByteExact() throws {
        let hashes = [
            "SHA256SUMS": "147af4f74d2309f8126ed97a783dbd554770c2437c5ba5db5c63ec7c6a2016cd",
            "user-notice-push-samples.json": "ac71828da8222d5d1570852710f43746a1e73c0faaba18547c576c958254c0df",
            "README.md": "80715e4cfd20d28e9e0515841b2200abe1e6bfc2e6f2b1b3d8c3bd523ece5a17",
        ]
        for (name, expected) in hashes {
            let bytes = try Data(contentsOf: Self.folder.appendingPathComponent(name))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            #expect(digest == expected, "\(name) must stay byte-exact")
        }
    }

    @Test @MainActor func anAgentPictureKeepsTheFullBodyAndNoticePointers() throws {
        var fields = try #require(try samples()[2]["plaintext"] as? [String: Any])
        fields["body"] = String(repeating: "a", count: 2000)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        }
        var pictures: [String] = []
        let record = try samples()[2]
        let collapseID = try #require(((record["submit"] as? [String: Any])?["params"] as? [String: Any])?["collapse_id"] as? String)
        let delivered = try deliver(fields, collapseID: collapseID, interruptionLevel: .timeSensitive) {
            pictures.append($0)
            return image
        }
        #expect(pictures == ["agent-a"])
        #expect(delivered.title == "Ada")
        #expect(delivered.body == "Release validation failed\n" + String(repeating: "a", count: 2000))
        #expect(delivered.interruptionLevel == .timeSensitive)
        #expect(delivered.userInfo[PushPayloadKeys.noticeID] as? UInt64 == 1)
        #expect(delivered.userInfo[PushPayloadKeys.machineID] as? String == "machine-from-hello")
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .notice(1))
    }

    @Test @MainActor func noticePointersCannotBecomeOtherRecords() throws {
        let record = try samples()[2]
        let collapseID = try #require(((record["submit"] as? [String: Any])?["params"] as? [String: Any])?["collapse_id"] as? String)
        let notice = try #require(record["plaintext"] as? [String: Any])
        for key in [PushPayloadKeys.askID, PushPayloadKeys.elicitationID, PushPayloadKeys.reviewID,
                    PushPayloadKeys.roomID, PushPayloadKeys.postSeq, PushPayloadKeys.noticeIDs] {
            var fields = notice
            fields[key] = "unrelated-record"
            let plaintext = try JSONSerialization.data(withJSONObject: fields)
            #expect(PushPayloadReader.subject(inPlaintext: plaintext) == nil)
            let delivered = try deliver(fields, collapseID: collapseID)
            #expect(delivered.body == "You have a new notice")
            #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .nothing)
        }
        let ask = Data(#"{"askId":"ask-1","noticeId":1,"kind":"delivery"}"#.utf8)
        #expect(PushPayloadReader.askID(inPlaintext: ask) == nil)
    }

    @Test func noticeReplayAndCollapseIDsStaySeparateFromAsksAndSummaries() throws {
        let harness = AuthenticatedPushHarness()
        func opened(_ fields: [String: Any]) throws -> AuthenticatedPushOpener.Opened {
            let blob = try harness.seal(JSONSerialization.data(withJSONObject: fields))
            return try AuthenticatedPushOpener.open(blob, trying: [harness.phone], senders: harness.computers())
        }
        let single = try opened(["kind": "notice", "noticeId": 1, "eventAtMs": 100])
        do {
            _ = try AuthenticatedPushGate.check(single, requestIdentifier: "1", marks: harness.marks)
            Issue.record("a notice must use its notice-prefixed collapse id")
        } catch { #expect(error.stage == PushExtensionStage.collapseIDMismatch) }
        #expect(try AuthenticatedPushGate.check(single, requestIdentifier: "notice-1", marks: harness.marks) == .notice(1))
        do {
            _ = try AuthenticatedPushGate.check(single, requestIdentifier: "notice-1", marks: harness.marks)
            Issue.record("a notice replay must be refused")
        } catch { #expect(error.stage == PushExtensionStage.replay) }
        let ask = try opened(["kind": "delivery", "askId": "1", "eventAtMs": 100])
        #expect(try AuthenticatedPushGate.check(ask, requestIdentifier: "1", marks: harness.marks) == .ask("1"))
        let other = try opened(["kind": "notice", "noticeId": 2, "eventAtMs": 100])
        #expect(try AuthenticatedPushGate.check(other, requestIdentifier: "notice-2", marks: harness.marks) == .notice(2))
        let summary = try opened(["kind": "notice_summary", "eventAtMs": 100])
        #expect(try AuthenticatedPushGate.check(summary, requestIdentifier: "notice-summary", marks: harness.marks) == .noticeSummary)
        do {
            _ = try AuthenticatedPushGate.check(summary, requestIdentifier: "notice-summary", marks: harness.marks)
            Issue.record("a summary replay must be refused")
        } catch { #expect(error.stage == PushExtensionStage.replay) }
    }

    /// Every computer counts its notices from one, so an id with the computer
    /// in it keeps two computers' alerts from replacing each other.
    @Test func aNoticeCanNameItsComputerInItsID() throws {
        let harness = AuthenticatedPushHarness()
        let machine = "machine-a"
        let suffix = SHA256.hash(data: Data(machine.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        func check(_ fields: [String: Any], as identifier: String) throws -> PushSubject {
            let blob = try harness.seal(harness.plaintext(fields.merging(["machineId": machine]) { $1 }))
            let opened = try AuthenticatedPushOpener.open(blob, trying: [harness.phone], senders: harness.computers())
            return try AuthenticatedPushGate.check(opened, requestIdentifier: identifier, marks: harness.marks)
        }
        for (fields, bare, subject) in [(["kind": "notice", "noticeId": 1], "notice-1", PushSubject.notice(1)),
                                        (["kind": "notice_summary"], "notice-summary", .noticeSummary)] as [([String: Any], String, PushSubject)] {
            let scoped = "\(bare).\(suffix)"
            let named = fields.merging(["notificationId": scoped]) { $1 }
            #expect(try check(named, as: scoped) == subject)
            #expect(try check(fields, as: bare) == subject)
            for (sent, identifier) in [(named, bare), (fields.merging(["notificationId": "\(bare).0000000000000000"]) { $1 }, scoped),
                                       (fields.merging(["notificationId": "notice-2.\(suffix)"]) { $1 }, "notice-2.\(suffix)")] {
                do {
                    _ = try check(sent, as: identifier)
                    Issue.record("an id that doesn't name this notice and its computer was accepted")
                } catch let error as AuthenticatedPushRefusal {
                    #expect(error.stage == PushExtensionStage.notificationIDMismatch)
                }
            }
        }
    }

    @Test @MainActor func unreadableNoticesDiscardUnsealedRoutingPointers() throws {
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "You have a new notice"
        content.userInfo = [PushPayloadKeys.noticeID: 99, PushPayloadKeys.noticeIDs: [99, 98],
            PushPayloadKeys.machineID: "unsealed-machine", PushPayloadKeys.askID: "unsealed-ask",
            PushPayloadKeys.elicitationID: "unsealed-card"]
        let request = UNNotificationRequest(identifier: "notice-99", content: content, trigger: nil)
        var result: UNNotificationContent?
        AuthenticatedPushHarness().service().didReceive(request) { result = $0 }
        let delivered = try #require(result)
        #expect(delivered.title == "Alfonso")
        #expect(delivered.body == "You have a new notice")
        for key in PushPayloadKeys.extensionOutputs { #expect(delivered.userInfo[key] == nil) }
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .nothing)
    }
}

/// A visual fixture for the lock screen, fed by content from the real extension.
private struct AgentMessageLockScreenPreview: View {
    let banner: UNNotificationContent
    let picture: UIImage
    let dark: Bool

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 28)
            Text("9:41")
                .font(.system(size: 84, weight: .semibold, design: .rounded))
                .padding(.bottom, 26)
            HStack(spacing: 12) {
                Image(uiImage: picture)
                    .resizable()
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: banner.title).font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text("now").font(.system(size: 13)).opacity(0.65)
                    }
                    Text(verbatim: banner.body).font(.system(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .foregroundStyle(dark ? Color.white : Color.black)
            .background(dark ? Color(white: 0.15).opacity(0.94) : Color.white.opacity(0.86),
                in: RoundedRectangle(cornerRadius: 26))
            .padding(.horizontal, 12)
            Spacer()
        }
        .foregroundStyle(dark ? Color.white.opacity(0.88) : Color(red: 0.16, green: 0.24, blue: 0.36))
        .frame(width: 402, height: 360)
        .background(LinearGradient(
            colors: dark ? [Color(red: 0.17, green: 0.24, blue: 0.36), Color(white: 0.08)]
                : [Color(red: 0.71, green: 0.82, blue: 0.91), Color(red: 0.88, green: 0.91, blue: 0.96)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
