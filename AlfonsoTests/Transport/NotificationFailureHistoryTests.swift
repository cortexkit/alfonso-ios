import CryptoKit
import Darwin
import Foundation
import Testing
import UserNotifications
@testable import Alfonso
@testable import AlfonsoTestSupport

struct NotificationFailureHistoryTests {
    @Test func appFailureHistoryIsWrittenOnlyUnderTheReplayAssertion() throws {
        let root = TestFolders.repository
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Push/PushAppDelegate.swift"), encoding: .utf8)
        let first = try #require(source.range(of: "private nonisolated static func admitAppPush("))
        let after = try #require(source.range(of: "nonisolated static func foregroundPresentation(", range: first.upperBound..<source.endIndex))
        let transaction = String(source[first.lowerBound..<after.lowerBound])
        let refusal = try #require(transaction.range(of: "return .refused(stage)"))
        let finish = try #require(transaction.range(of: "endBackgroundTask(task)"))
        let append = try #require(transaction.range(of: "PushFailureHistory.shared()?.append(entry)"))
        #expect(refusal.upperBound < append.lowerBound && append.upperBound < finish.lowerBound)
        #expect(source.components(separatedBy: "PushFailureHistory.shared()?.append(entry)").count == 2)
    }

    private func history() -> PushFailureHistory {
        PushFailureHistory(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("push-failures-\(UUID().uuidString)/history.json"))
    }

    @Test func keepsOnlyTheNewestFiftyAndReadsNewestFirst() throws {
        let history = history()
        defer { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }
        for index in 0..<63 {
            history.append(.init(time: Date(timeIntervalSince1970: Double(index)),
                                 stage: PushExtensionStage.decryptFailed))
        }
        let entries = history.entries()
        #expect(entries.count == 50)
        #expect(entries.map(\.time.timeIntervalSince1970) == (13..<63).reversed().map(Double.init))
        history.clear()
        #expect(history.entries().isEmpty)
    }

    @Test func concurrentAppendsInOneProcessAllLand() {
        let history = history()
        defer { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }
        DispatchQueue.concurrentPerform(iterations: 24) { index in
            history.append(.init(time: Date(timeIntervalSince1970: Double(index)),
                                 stage: PushExtensionStage.noSealedBlob))
        }
        #expect(history.entries().count == 24)
        #expect(Set(history.entries().map(\.time.timeIntervalSince1970)) == Set((0..<24).map(Double.init)))
    }

    /// The notification extension can hold the lock just then. A phone that leaves its account may not keep the file because of that.
    @Test func forgettingWaitsForTheLockAndSaysWhenItNeverComes() async throws {
        let history = history()
        defer { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }
        func lock() throws -> Int32 {
            let descriptor = open(history.fileURL.path + ".lock", O_RDWR | O_CREAT, 0o600)
            try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
            return descriptor
        }
        history.append(.init(stage: PushExtensionStage.entered))
        let brief = try lock()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(300)) { close(brief) }
        try history.forgetAll()
        #expect(!FileManager.default.fileExists(atPath: history.fileURL.path))
        try history.forgetAll()

        history.append(.init(stage: PushExtensionStage.entered))
        let held = try lock()
        defer { close(held) }
        #expect(throws: (any Error).self) { try history.forgetAll() }
        #expect(FileManager.default.fileExists(atPath: history.fileURL.path))
    }

    @Test func arbitraryLabelsAndNonEightByteKeysCannotReachStoredBytes() throws {
        let history = history()
        defer { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }
        history.append(.init(stage: "secret-stage-text", kind: "secret-kind-text",
                             senderKeyID: Data("secret-key-text".utf8)))
        let bytes = try String(contentsOf: history.fileURL, encoding: .utf8)
        #expect(!bytes.contains("secret"))
        #expect(history.entries().first?.stage == PushExtensionStage.entered)
        #expect(history.entries().first?.kind == nil)
        #expect(history.entries().first?.key == nil)
    }

    @Test func contendedFileLockDoesNotPreventReturning() throws {
        let history = history()
        defer { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: history.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(history.fileURL.path + ".lock", O_RDWR | O_CREAT, 0o600)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        defer { flock(descriptor, LOCK_UN) }
        history.append(.init(stage: PushExtensionStage.decryptFailed))
        #expect(history.entries().isEmpty)
    }

    @Test func aTimeoutKeepsTheLastStageAndCompletesOnlyOnce() throws {
        let record = PushFailureRecord()
        record.reached(PushExtensionStage.unknownSenderKey)
        record.timeOut()
        guard case let .deliver(entry) = record.complete() else {
            Issue.record("the timeout did not deliver")
            return
        }
        #expect(try #require(entry).stage == "timed-out (unknown-sender-key)")
        guard case .alreadyDelivered = record.complete() else {
            Issue.record("the same push completed twice")
            return
        }
    }

    /// Two silent pushes about one settled ask can arrive the other way round. Nobody missed anything then.
    @Test func aLateWithdrawalIsNotAnUnreadableNotification() throws {
        func entry(_ stage: String, _ kind: String, timedOut: Bool = false) throws -> PushFailureHistory.Entry? {
            let record = PushFailureRecord()
            record.readKind(inPlaintext: try JSONSerialization.data(withJSONObject: ["kind": kind, "askId": "ask"]))
            record.reached(stage)
            if timedOut { record.timeOut() }
            guard case let .deliver(entry) = record.complete() else { return nil }
            return entry
        }
        for kind in [PushPayloadKeys.kindRetraction, PushPayloadKeys.kindAskResolved] {
            #expect(try entry(PushExtensionStage.replay, kind) == nil)
            #expect(try entry(PushExtensionStage.decryptFailed, kind)?.stage == PushExtensionStage.decryptFailed)
            #expect(try entry(PushExtensionStage.replay, kind, timedOut: true) != nil)
        }
        #expect(try entry(PushExtensionStage.replay, PushPayloadKeys.kindAgentMessage)?.stage == PushExtensionStage.replay)
    }

    private final class Fixture {
        let phone = Curve25519.KeyAgreement.PrivateKey()
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let history: PushFailureHistory
        let marks: PushReplayMarks

        init() {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("notification-failure-\(UUID().uuidString)")
            history = PushFailureHistory(fileURL: folder.appendingPathComponent("history.json"))
            marks = PushReplayMarks(fileURL: folder.appendingPathComponent("marks.json"))
        }

        deinit { try? FileManager.default.removeItem(at: history.fileURL.deletingLastPathComponent()) }

        var computer: PushSenderComputer {
            PushSenderComputer(computerID: "test-computer", machineID: "machine-a", keys: [
                PushSenderKey(keyID: SealedPushPayload.keyID(for: sender.publicKey),
                              publicKey: sender.publicKey.rawRepresentation, state: .current),
            ])
        }

        func service(
            replayAvailable: Bool = true,
            computers: [PushSenderComputer]? = nil,
            keys: (() throws -> [Curve25519.KeyAgreement.PrivateKey])? = nil
        ) -> NotificationService {
            NotificationService(
                sealingKeys: keys ?? { [self.phone] },
                senderComputers: { computers ?? [self.computer] },
                replayMarks: { replayAvailable ? self.marks : nil },
                pictureDataForAgent: { _ in nil }, failureHistory: { self.history })
        }

        func seal(_ fields: [String: Any]) throws -> Data {
            let header = Data([SealedPushPayload.authenticatedModeVersion])
                + SealedPushPayload.keyID(for: sender.publicKey)
            var sealer = try HPKE.Sender(
                recipientKey: phone.publicKey, ciphersuite: SealedPushPayload.ciphersuite,
                info: SealedPushPayload.authenticatedInfo, authenticatedBy: sender)
            return try header + sealer.encapsulatedKey + sealer.seal(
                JSONSerialization.data(withJSONObject: fields), authenticating: header)
        }

        func opened(_ fields: [String: Any]) throws -> AuthenticatedPushOpener.Opened {
            AuthenticatedPushOpener.Opened(
                plaintext: try JSONSerialization.data(withJSONObject: fields), sender: .computer(computer))
        }
    }

    private func request(identifier: String = "ask-private", blob: Data? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "private outer title"
        content.body = "private outer body"
        content.userInfo = [PushPayloadKeys.extensionStage: "forged-private-stage",
                            PushPayloadKeys.kind: "private-kind-text"]
        if let blob { content.userInfo[PushPayloadKeys.sealedBlob] = blob.base64EncodedString() }
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    /// Expiring again after delivery must neither append nor call iOS twice.
    private func deliver(
        _ service: NotificationService, request: UNNotificationRequest,
        opened: AuthenticatedPushOpener.Opened? = nil
    ) throws -> UNNotificationContent {
        var delivered: UNNotificationContent?
        var calls = 0
        let handler: (UNNotificationContent) -> Void = { delivered = $0; calls += 1 }
        if let opened { service.didReceive(request, opened: opened, withContentHandler: handler) }
        else { service.didReceive(request, withContentHandler: handler) }
        service.serviceExtensionTimeWillExpire()
        #expect(calls == 1)
        return try #require(delivered)
    }

    @Test func everyEnvelopeFailureAppendsExactlyOnce() throws {
        let fixture = Fixture()
        let unknownKeyBlob = try fixture.seal(["askId": "ask-private", "eventAtMs": 1])
        var damagedBlob = unknownKeyBlob
        damagedBlob[damagedBlob.count - 1] ^= 1
        let cases: [(Data?, String, [PushSenderComputer]?)] = [
            (nil, PushExtensionStage.noSealedBlob, nil),
            (Data([SealedPushPayload.baseModeVersion]), PushExtensionStage.unsignedRefused, nil),
            (Data(), PushExtensionStage.decryptFailed, nil),
            (Data([255]), PushExtensionStage.unsupportedVersion, nil),
            (Data([SealedPushPayload.authenticatedModeVersion, 1]), PushExtensionStage.decryptFailed, nil),
            (Data(unknownKeyBlob.prefix(9)), PushExtensionStage.decryptFailed, nil),
            (damagedBlob, PushExtensionStage.decryptFailed, nil),
            (unknownKeyBlob, PushExtensionStage.unknownSenderKey, []),
        ]
        for (index, value) in cases.enumerated() {
            let (blob, stage, computers) = value
            let content = try deliver(fixture.service(computers: computers), request: request(blob: blob))
            #expect(content.userInfo[PushPayloadKeys.extensionStage] as? String == stage)
            #expect(fixture.history.entries().count == index + 1)
            #expect(fixture.history.entries().first?.stage == stage)
        }
        let key = SealedPushPayload.keyID(for: fixture.sender.publicKey)
            .map { String(format: "%02x", $0) }.joined()
        #expect(fixture.history.entries().first?.key == key)
        #expect(fixture.history.entries().allSatisfy { $0.kind == nil })
    }

    @Test func everyPostOpeningFailureAppendsExactlyOnce() throws {
        let fixture = Fixture()
        let cases: [([String: Any], String, Bool, String)] = [
            (["kind": "delivery", "agentName": "private-agent-name"], "ask-private", true,
             PushExtensionStage.noAskID),
            (["askId": "ask-private", "eventAtMs": 1, "machineId": "other-machine"], "ask-private", true,
             PushExtensionStage.machineIDMismatch),
            (["askId": "ask-private"], "ask-private", true, PushExtensionStage.noEventStamp),
            (["askId": "ask-private", "eventAtMs": 1], "wrong-collapse", true,
             PushExtensionStage.collapseIDMismatch),
            (["askId": "ask-private", "eventAtMs": 1], "ask-private", false,
             PushExtensionStage.replayUnavailable),
            // This notice has an ID, but missing display fields leave no
            // usable opened record for the delivery branch.
            (["kind": "notice", "noticeId": 7, "eventAtMs": 1], "notice-7", true,
             PushExtensionStage.noAskID),
        ]
        for (index, value) in cases.enumerated() {
            let (fields, identifier, replayAvailable, stage) = value
            let content = try deliver(fixture.service(replayAvailable: replayAvailable),
                                      request: request(identifier: identifier), opened: fixture.opened(fields))
            #expect(content.userInfo[PushPayloadKeys.extensionStage] as? String == stage)
            #expect(fixture.history.entries().count == index + 1)
            #expect(fixture.history.entries().first?.stage == stage)
        }
        let ask = try fixture.opened(["askId": "ask-private", "eventAtMs": 3])
        _ = try deliver(fixture.service(), request: request(), opened: ask)
        #expect(fixture.history.entries().count == cases.count)
        let replayed = try deliver(fixture.service(), request: request(), opened: ask)
        #expect(replayed.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.replay)
        #expect(fixture.history.entries().count == cases.count + 1)
        #expect(fixture.history.entries().first?.stage == PushExtensionStage.replay)
    }

    @Test func everyOpenedExitAppendsNothing() throws {
        let fixture = Fixture()
        let cases: [([String: Any], String, String)] = [
            (["askId": "ask-private", "eventAtMs": 1], "ask-private", PushExtensionStage.opened),
            (["elicitationId": "card-private", "kind": "elicitation", "eventAtMs": 1],
             "card-private", PushExtensionStage.openedElicitation),
            (["reviewId": "review-private", "kind": "review_reply", "eventAtMs": 1,
              "fileName": "private.swift", "repliedNotes": 1], "review-private", PushExtensionStage.openedReview),
            (["roomId": "room-private", "postSeq": 1, "kind": "room_mention", "eventAtMs": 1],
             "room-private:1", PushExtensionStage.openedRoom),
            (["kind": "notice", "noticeId": 3, "eventAtMs": 1, "severity": "info", "title": "private text",
              "sender": ["id": "private-agent-id", "kind": "agent", "name": "private-agent-name"]],
             "notice-3", PushExtensionStage.openedNotice),
            (["kind": "notice_summary", "count": 1, "noticeIds": [3], "senderNames": ["private-agent-name"],
              "eventAtMs": 1], "notice-summary", PushExtensionStage.openedNotice),
        ]
        for (fields, identifier, stage) in cases {
            let content = try deliver(fixture.service(), request: request(identifier: identifier),
                                      opened: fixture.opened(fields))
            #expect(content.userInfo[PushPayloadKeys.extensionStage] as? String == stage)
            #expect(fixture.history.entries().isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.history.fileURL.path))
    }

    @Test func failedPayloadIDsAndTextNeverReachHistoryBytes() throws {
        let fixture = Fixture()
        let fields: [String: Any] = [
            "askId": "ask-secret-needle", "elicitationId": "card-secret-needle",
            "reviewId": "review-secret-needle", "roomId": "room-secret-needle",
            "noticeId": 987654321, "agentName": "agent-secret-needle", "agentId": "agent-id-secret-needle",
            "question": "question-secret-needle", "subject": "subject-secret-needle", "kind": "delivery",
        ]
        let delivered = try deliver(fixture.service(), request: request(blob: fixture.seal(fields)))
        #expect(delivered.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.noAskID)
        let bytes = try String(contentsOf: fixture.history.fileURL, encoding: .utf8)
        for forbidden in ["secret-needle", "987654321", "private outer", "forged-private-stage", "private-kind-text"] {
            #expect(!bytes.contains(forbidden))
        }
        let entry = try #require(fixture.history.entries().first)
        #expect(entry.kind == "delivery")
        #expect(entry.key?.count == 16)
        let object = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: fixture.history.fileURL)) as? [[String: Any]])
        #expect(Set(try #require(object.first).keys) == Set(["time", "stage", "kind", "key"]))
    }

    @Test func expiryDuringOpeningRecordsOnceWithLastStageAndHeaderKey() throws {
        let fixture = Fixture()
        var service: NotificationService!
        defer { service = nil }
        service = fixture.service(keys: {
            service.serviceExtensionTimeWillExpire()
            throw SealedPushPayload.OpenFailure.keyUnavailable
        })
        let blob = try fixture.seal(["askId": "ask-secret-needle", "agentName": "agent-secret-needle"])
        _ = try deliver(service, request: request(blob: blob))
        let entries = fixture.history.entries()
        #expect(entries.count == 1)
        #expect(entries.first?.stage == "timed-out (entered)")
        #expect(entries.first?.kind == nil)
        #expect(entries.first?.key?.count == 16)
    }

    @Test func formattedLineHasOnlyTimeStageKindAndKey() {
        let entry = PushFailureHistory.Entry(stage: PushExtensionStage.replay, kind: "delivery",
                                            senderKeyID: Data([0, 1, 2, 3, 4, 5, 254, 255]))
        let fields = entry.line.components(separatedBy: " · ")
        #expect(fields.count == 4)
        #expect(fields[0].count == 5)
        #expect(fields[1] == "replay")
        #expect(fields[2] == "delivery")
        #expect(fields[3] == "000102030405feff")
    }
}
