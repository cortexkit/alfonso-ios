import CryptoKit
import Foundation
import Security
import Testing
import UserNotifications
@testable import Alfonso

/// What the notification extension does with a version 2 push, driven through
/// the extension itself.
///
/// The corpus envelope proves the extension opens version 2 against stored
/// sender keys. Its plaintext names no record, so routing, replay and the
/// collapse id are driven through `didReceive(_:opened:withContentHandler:)`
/// with the producer's plaintext samples.
@MainActor
@Suite(.serialized)
struct NotificationServiceAuthenticatedTests {
    private let tapKey = SymmetricKey(data: Data(repeating: 42, count: 32))
    private final class Box {
        var content: UNNotificationContent?
    }

    private func request(identifier: String, userInfo: [AnyHashable: Any]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Alfonso"
        content.body = "needs you"
        content.threadIdentifier = "sender-thread"
        content.userInfo = userInfo
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func service(
        senders: [PushSenderComputer], marks: PushReplayMarks?
    ) throws -> NotificationService {
        let phone = try AuthenticatedPushFixtures.phoneKey()
        return NotificationService(
            sealingKeys: { [phone] }, senderComputers: { senders }, replayMarks: { marks },
            tapKey: { [tapKey] in tapKey })
    }

    /// Delivers the corpus envelope `name` through the full extension.
    private func deliverEnvelope(
        _ name: String, senders: [PushSenderComputer], extra: [AnyHashable: Any] = [:]
    ) throws -> UNNotificationContent {
        var info = extra
        info[PushPayloadKeys.sealedBlob] = try AuthenticatedPushFixtures.envelope(name).base64EncodedString()
        let box = Box()
        try service(senders: senders, marks: AuthenticatedPushFixtures.freshMarks())
            .didReceive(request(identifier: UUID().uuidString, userInfo: info)) { box.content = $0 }
        return try #require(box.content, "the extension never delivered a notification")
    }

    /// Delivers a producer plaintext sample as an opened version 2 push.
    private func deliverOpened(
        _ sample: String,
        identifier: String,
        sender: PushSender? = nil,
        marks: PushReplayMarks = AuthenticatedPushFixtures.freshMarks(),
        extra: [AnyHashable: Any] = [:]
    ) throws -> UNNotificationContent {
        let opened = AuthenticatedPushOpener.Opened(
            plaintext: try PushPlaintextVectorCorpus.bytes("\(sample).jcs"),
            sender: try sender ?? .computer(AuthenticatedPushFixtures.macComputer()))
        let box = Box()
        try service(senders: [], marks: marks).didReceive(
            request(identifier: identifier, userInfo: extra), opened: opened) { box.content = $0 }
        return try #require(box.content, "the extension never delivered a notification")
    }

    private func stage(_ content: UNNotificationContent) -> String? {
        content.userInfo[PushPayloadKeys.extensionStage] as? String
    }

    /// The generic notice: the sender's alert as sent, with no id a tap
    /// could act on.
    private func expectGeneric(_ content: UNNotificationContent, _ comment: String) {
        #expect(content.title == "Alfonso", "\(comment)")
        #expect(content.threadIdentifier == "sender-thread", "\(comment)")
        for key in PushPayloadKeys.extensionOutputs {
            #expect(content.userInfo[key] == nil, "\(key) attached to a refused push: \(comment)")
        }
    }

    @Test func aV2PushFromAStoredComputerOpensInTheExtension() throws {
        let delivered = try deliverEnvelope(
            "ep-valid-auth-mode", senders: [AuthenticatedPushFixtures.macComputer()])
        // It opened and verified; the corpus plaintext names no record.
        #expect(stage(delivered) == PushExtensionStage.noAskID)
        expectGeneric(delivered, "a push that names no record")
    }

    @Test func bothPushOpenersRefuseAnUnpairedComputerEvenIfItsKeychainRowSurvived() throws {
        let sender = try AuthenticatedPushFixtures.macComputer()
        let phone = try AuthenticatedPushFixtures.phoneKey()
        let blob = try AuthenticatedPushFixtures.envelope("ep-valid-auth-mode")
        let store = PushSenderKeyStore(service: "alfonso.tests.push-membership.\(UUID().uuidString)", accessGroup: nil)
        defer { try? store.retain(only: []) }
        try store.replaceKeys(sender.keys, forComputer: sender.computerID)
        let defaultsName = "alfonso.tests.push-pairing.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let prefs = SharedPreferences(shared: defaults, legacy: defaults)
        func readSenders() throws -> [PushSenderComputer] {
            try PairedComputerList.pushSenderRows(preferences: prefs, senderKeys: store)
        }
        let marks = AuthenticatedPushFixtures.freshMarks()
        let service = NotificationService(sealingKeys: { [phone] }, senderComputers: readSenders, replayMarks: { marks })
        let paired = PairedComputer(peerPublicKeyHex: sender.computerID, name: "Desk")
        let cases: [([PairedComputer], String)] = [([paired], PushExtensionStage.noAskID), ([], PushExtensionStage.unknownSenderKey)]
        for (pairs, expected) in cases {
            // Change only the recorded pairing. Keep the Keychain row, as it
            // would be if deleting it during unpairing had failed.
            defaults.set(try JSONEncoder().encode(pairs), forKey: PairedComputerList.defaultsKey)
            try #require(try store.computer(sender.computerID) != nil)
            #expect(AppPushOpening.open(blob, sealingKeys: { [phone] }, senderComputers: readSenders,
                                       marks: marks) == .refused(expected))
            let box = Box()
            service.didReceive(request(identifier: "fixture", userInfo: [PushPayloadKeys.sealedBlob: blob.base64EncodedString()])) {
                box.content = $0
            }
            #expect(stage(try #require(box.content)) == expected)
        }
        PairedComputerList.retrySenderKeyPrune(preferences: prefs, senderKeys: store)
        #expect(try store.computer(sender.computerID) == nil)
    }

    /// Even a valid unsigned envelope cannot license attribution or routing.
    @Test func aV1PushIsRefusedInTheExtension() throws {
        let planted: [AnyHashable: Any] = Dictionary(
            uniqueKeysWithValues: PushPayloadKeys.extensionOutputs.map { ($0 as AnyHashable, "planted" as Any) })
        for name in ["ep-valid-base-mode-downgrade", "ep-reject-mode-confusion-v1-as-auth"] {
            let delivered = try deliverEnvelope(
                name, senders: [AuthenticatedPushFixtures.macComputer()], extra: planted)
            #expect(stage(delivered) == PushExtensionStage.unsignedRefused)
            expectGeneric(delivered, "unsigned version 1")
            #expect(delivered.body == "needs you")
        }
        let box = Box()
        NotificationService(
            sealingKeys: { Issue.record("an unsigned push read the phone's keys"); return [] },
            senderComputers: { Issue.record("an unsigned push read sender keys"); return [] })
            .didReceive(request(identifier: "unsigned", userInfo: [
                PushPayloadKeys.sealedBlob: Data([SealedPushPayload.baseModeVersion]).base64EncodedString(),
            ])) { box.content = $0 }
        #expect(stage(try #require(box.content)) == PushExtensionStage.unsignedRefused)
    }

    @Test func aV2PushFromNoStoredComputerShowsTheGenericNotice() throws {
        let delivered = try deliverEnvelope(
            "ep-valid-auth-mode", senders: [AuthenticatedPushFixtures.otherComputer()])
        #expect(stage(delivered) == PushExtensionStage.unknownSenderKey)
        expectGeneric(delivered, "unknown sender key")
    }

    @Test func aV2PushWhoseStoredKeyDoesNotVerifyIsADecryptFailure() throws {
        let delivered = try deliverEnvelope(
            "ep-reject-wrong-sender-static", senders: [AuthenticatedPushFixtures.macComputer()])
        #expect(stage(delivered) == PushExtensionStage.decryptFailed)
        expectGeneric(delivered, "a stored key that didn't verify")
    }

    /// Ids placed in the clear by a sender are removed before anything is
    /// decided, so a refused push can't carry them to a tap.
    @Test func aRefusedPushCarriesNoIdsEvenWhenTheSenderAddedThem() throws {
        let planted: [AnyHashable: Any] = [
            PushPayloadKeys.reviewID: "review_planted",
            PushPayloadKeys.askID: "ask_planted", PushPayloadKeys.elicitationID: "el_planted",
            PushPayloadKeys.roomID: "rm_planted", PushPayloadKeys.postSeq: 4,
            PushPayloadKeys.machineID: "machine-planted", PushPayloadKeys.verifiedComputer: "aa".repeated(32),
        ]
        let delivered = try deliverEnvelope(
            "ep-valid-auth-mode", senders: [AuthenticatedPushFixtures.otherComputer()], extra: planted)
        expectGeneric(delivered, "ids planted in the clear")
    }

    /// The tap reads the record from the computer whose key verified, and the
    /// sealed machine ID is not passed on for the app to route by.
    @Test func aVerifiedAskCarriesItsComputerNotItsMachineID() throws {
        let delivered = try deliverOpened("ask-delivery", identifier: "ask_pointer_only")
        #expect(stage(delivered) == PushExtensionStage.opened)
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == "aa".repeated(32))
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
        #expect(delivered.title == "Ada")
        #expect(NotificationTapClaim(userInfo: delivered.userInfo) == .ask("ask_pointer_only"))
    }

    @Test func verifiedPushPointersCannotUsePhoneLocalCardKeys() throws {
        let key = ElicitationRecord.key("card", computer: 0)
        let owner = "bb".repeated(32)
        var info: [AnyHashable: Any] = [PushPayloadKeys.extensionStage: PushExtensionStage.openedElicitation,
            PushPayloadKeys.verifiedComputer: owner, PushPayloadKeys.elicitationID: key]
        info[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(identifier: "fixture", info: info, key: tapKey)
        let tap = NotificationTapRouting(identifier: "fixture", userInfo: info,
            pairedComputerIDs: ["aa".repeated(32), owner], tapKey: { tapKey })
        #expect(tap.claim == .nothing)
    }

    @Test func anOpenedCardCarriesAnExtensionAuthenticationTag() throws {
        let plaintext = try PushPlaintextVectorCorpus.bytes("elicitation-delivery.jcs")
        let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: plaintext))
        let delivered = try deliverOpened("elicitation-delivery", identifier: identifier)
        #expect(delivered.userInfo["nseRouteMAC"] != nil)
        let other = "bb".repeated(32)
        let owner = "aa".repeated(32)
        func route(_ identifier: String, _ info: [AnyHashable: Any], computers: [String]) -> NotificationTapRouting {
            NotificationTapRouting(identifier: identifier, userInfo: info, pairedComputerIDs: computers, tapKey: { tapKey })
        }
        let routed = route(identifier, delivered.userInfo, computers: [other, owner])
        #expect(routed.claim == .elicitation("el_head"))
        #expect(routed.verifiedComputerID == owner)

        let differentRequest = route("other-notification", delivered.userInfo, computers: [other, owner])
        #expect(differentRequest.claim == .nothing)
        #expect(differentRequest.verifiedComputerID == nil)

        var originalInfo = delivered.userInfo
        originalInfo.removeValue(forKey: PushPayloadKeys.routeMAC)
        let unverified = route(identifier, originalInfo, computers: [other, owner])
        #expect(unverified.claim == .nothing)
        #expect(unverified.verifiedComputerID == nil)
        let unverifiedSingle = route(identifier, originalInfo, computers: [owner])
        #expect(unverifiedSingle.claim == .nothing)
        #expect(unverifiedSingle.verifiedComputerID == nil)

        // Only a legacy request with the bare card id can route without a tag.
        let legacy = route("el_head", originalInfo, computers: [owner])
        #expect(legacy.claim == .elicitation("el_head"))
        #expect(legacy.verifiedComputerID == nil)

        let removed = route(identifier, delivered.userInfo, computers: [other])
        #expect(removed.claim == .nothing)
        #expect(removed.verifiedComputerID == nil)
    }

    @Test func simultaneousKeychainReadersUseOneInstallationKey() async throws {
        let service = "io.cortexkit.alfonso.tests.push-tap.\(UUID().uuidString)"
        defer {
            let query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                         kSecUseDataProtectionKeychain as String: true] as [String: Any]
            SecItemDelete(query as CFDictionary)
        }
        let tags = try await withThrowingTaskGroup(of: Data.self, returning: [Data].self) { group in
            for _ in 0..<2 {
                group.addTask {
                    let key = try PushTapKeyStore(service: service, accessGroup: nil).key()
                    return Data(HMAC<SHA256>.authenticationCode(for: Data("check".utf8), using: key))
                }
            }
            var results: [Data] = []
            for try await tag in group { results.append(tag) }
            return results
        }
        #expect(tags.count == 2)
        #expect(Set(tags).count == 1)
    }

    @Test func aVerifiedCardCarriesItsComputer() throws {
        let plaintext = try PushPlaintextVectorCorpus.bytes("elicitation-delivery.jcs")
        let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: plaintext))
        let delivered = try deliverOpened("elicitation-delivery", identifier: identifier)
        #expect(stage(delivered) == PushExtensionStage.openedElicitation)
        #expect(delivered.userInfo[PushPayloadKeys.elicitationID] as? String == "el_head")
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] as? String == "aa".repeated(32))
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
    }

    @Test func reviewRepliesUseTheSameCollapseAndReplayRules() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let first = try deliverOpened("review-reply-one-note", identifier: "rv_reply", marks: marks)
        #expect(stage(first) == PushExtensionStage.openedReview)
        #expect(first.title == "Ada" && first.body == "Replied to your note on plan.md")
        #expect(first.userInfo[PushPayloadKeys.reviewID] as? String == "rv_reply")
        #expect(first.userInfo[PushPayloadKeys.verifiedComputer] as? String == "aa".repeated(32))
        #expect(first.userInfo[PushPayloadKeys.machineID] == nil)
        let replayed = try deliverOpened("review-reply-one-note", identifier: "rv_reply", marks: marks)
        #expect(stage(replayed) == PushExtensionStage.replay)
        expectGeneric(replayed, "review replay")
        let wrongCollapse = try deliverOpened("review-reply-multi-note", identifier: "other-review", marks: marks)
        #expect(stage(wrongCollapse) == PushExtensionStage.collapseIDMismatch)
        expectGeneric(wrongCollapse, "review collapse id")
        let newer = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        #expect(stage(newer) == PushExtensionStage.openedReview)
        #expect(newer.body == "Replied to 3 notes on plan.md")
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .review("rv_reply")) == 5001)
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .ask("rv_reply")) == nil)
    }

    /// Each room post keeps its own collapse id and replay mark, so one
    /// mention never replaces another and a replay of one never blocks the
    /// next. The floor handover shows its fixed excerpt; the unregistered
    /// author's mention keeps the sender's thread, so no creature is drawn,
    /// but still carries its room and post.
    @Test func roomMentionsUsePerPostCollapseAndReplay() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let first = try deliverOpened("room-mention", identifier: "rm_mention:4", marks: marks)
        #expect(stage(first) == PushExtensionStage.openedRoom)
        #expect(first.title == "Host in Release planning" && first.body == "Deploy window moved @operator, please confirm")
        #expect(first.userInfo[PushPayloadKeys.roomID] as? String == "rm_mention")
        #expect((first.userInfo[PushPayloadKeys.postSeq] as? NSNumber)?.uint64Value == 4)
        #expect(first.userInfo[PushPayloadKeys.verifiedComputer] as? String == "aa".repeated(32))
        #expect(first.userInfo[PushPayloadKeys.machineID] == nil)
        #expect(NotificationTapClaim(userInfo: first.userInfo)
            == .room(RoomRoute(roomID: "rm_mention", postSeq: 4)))
        let replayed = try deliverOpened("room-mention", identifier: "rm_mention:4", marks: marks)
        #expect(stage(replayed) == PushExtensionStage.replay)
        expectGeneric(replayed, "room replay")
        let wrongCollapse = try deliverOpened("room-mention", identifier: "rm_mention:5", marks: marks)
        #expect(stage(wrongCollapse) == PushExtensionStage.collapseIDMismatch)
        expectGeneric(wrongCollapse, "room collapse id")
        let floor = try deliverOpened("room-mention-floor", identifier: "rm_mention:5", marks: marks)
        #expect(stage(floor) == PushExtensionStage.openedRoom)
        #expect(floor.title == "Host in Release planning" && floor.body == "You have the floor")
        #expect(marks.mark(computerID: "aa".repeated(32),
            subject: .room(roomID: "rm_mention", postSeq: 4)) == 6000)
        #expect(marks.mark(computerID: "aa".repeated(32),
            subject: .room(roomID: "rm_mention", postSeq: 5)) == 6001)
        // Each post is marked separately, so the first post's replay still
        // refuses after the second post arrives.
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .ask("rm_mention")) == nil)
        let unregistered = try deliverOpened("room-mention-unregistered", identifier: "rm_mention:6", marks: marks)
        #expect(stage(unregistered) == PushExtensionStage.openedRoom)
        #expect(unregistered.threadIdentifier == "sender-thread")
        #expect(NotificationTapClaim(userInfo: unregistered.userInfo)
            == .room(RoomRoute(roomID: "rm_mention", postSeq: 6)))
    }

    /// A key two computers hold opens, but the tap routes as from an unknown
    /// computer: neither a verified computer nor the machine ID is passed on.
    @Test func aPushUnderASharedKeyRoutesAsUnknownOrigin() throws {
        let sender = PushSender.shared([
            try AuthenticatedPushFixtures.macComputer(id: "aa".repeated(32)),
            try AuthenticatedPushFixtures.macComputer(id: "cc".repeated(32)),
        ])
        let delivered = try deliverOpened("ask-delivery", identifier: "ask_pointer_only", sender: sender)
        #expect(stage(delivered) == PushExtensionStage.opened)
        #expect(delivered.userInfo[PushPayloadKeys.askID] as? String == "ask_pointer_only")
        #expect(delivered.userInfo[PushPayloadKeys.verifiedComputer] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.machineID] == nil)
    }

    /// A push the extension accepts leaves a hand-off, so the foreground
    /// handler accepts it once at the stamp the extension just marked.
    @Test func theExtensionLeavesAHandOffForWhatItAccepts() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let delivered = try deliverOpened("ask-thread-update", identifier: "ask_pointer_only", marks: marks)
        #expect(stage(delivered) == PushExtensionStage.opened)
        #expect(try marks.admit(
            2000, computerIDs: ["aa".repeated(32)], subject: .ask("ask_pointer_only"), rule: .consumingHandOff),
                "the foreground handler can't accept a push the extension accepted")
    }

    /// Without a delivered notification to preserve, each refusal shows the
    /// generic notice and records its own stage.
    @Test func eachRefusalShowsTheGenericNoticeWithItsOwnStage() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let first = try deliverOpened("ask-thread-update", identifier: "ask_pointer_only", marks: marks)
        #expect(stage(first) == PushExtensionStage.opened)

        let replayed = try deliverOpened("ask-thread-update", identifier: "ask_pointer_only", marks: marks)
        #expect(stage(replayed) == PushExtensionStage.replay)
        expectGeneric(replayed, "replay")

        let relabelled = try deliverOpened("ask-delivery-unresolved", identifier: "ask_pointer_only")
        #expect(stage(relabelled) == PushExtensionStage.collapseIDMismatch)
        expectGeneric(relabelled, "collapse id")

        let elsewhere = try deliverOpened(
            "ask-delivery", identifier: "ask_pointer_only",
            sender: .computer(AuthenticatedPushFixtures.macComputer(machineID: "another-machine")))
        #expect(stage(elsewhere) == PushExtensionStage.machineIDMismatch)
        expectGeneric(elsewhere, "machine ID")

        let stages = [PushExtensionStage.unknownSenderKey, PushExtensionStage.machineIDMismatch,
                      PushExtensionStage.noEventStamp, PushExtensionStage.replay,
                      PushExtensionStage.replayUnavailable, PushExtensionStage.collapseIDMismatch]
        #expect(Set(stages).count == stages.count, "two refusals share a stage")
    }

    private func replayService(
        marks: PushReplayMarks,
        picture: @escaping (String) -> Data? = { _ in nil },
        lookup: @escaping NotificationService.DeliveredNotifications
    ) -> NotificationService {
        NotificationService(
            sealingKeys: { [] }, replayMarks: { marks },
            pictureDataForAgent: picture, deliveredNotifications: lookup, tapKey: { [tapKey] in tapKey })
    }

    private func receiveReviewReplay(
        using service: NotificationService,
        handler: @escaping (UNNotificationContent) -> Void
    ) throws {
        let opened = AuthenticatedPushOpener.Opened(
            plaintext: try PushPlaintextVectorCorpus.bytes("review-reply-one-note.jcs"),
            sender: .computer(try AuthenticatedPushFixtures.macComputer()))
        service.didReceive(
            request(identifier: "rv_reply", userInfo: ["arriving": "not the shown notification"]),
            opened: opened, withContentHandler: handler)
    }

    @Test func aReplayKeepsTheOpenedBannerAndRedrawsItsPictureWithoutRaisingMarks() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let previous = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let saved = try #require(previous.mutableCopy() as? UNMutableNotificationContent)
        saved.subtitle = "Already shown subtitle"
        saved.userInfo["shown"] = "keep this"
        #expect(saved.userInfo[PushPayloadKeys.senderPictureName] as? String == "Ada")
        #expect(saved.userInfo[PushPayloadKeys.senderPictureAgentID] as? String == "agent-ada")
        let mark = marks.mark(computerID: "aa".repeated(32), subject: .review("rv_reply"))
        var pictures: [String] = []
        var deliveries: [UNNotificationContent] = []
        var answer: (([UNNotificationRequest]) -> Void)?
        let service = replayService(marks: marks, picture: { id in
            pictures.append(id)
            // A one-pixel PNG is enough to exercise the communication intent.
            return Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")
        }, lookup: { answer = $0 })
        try receiveReviewReplay(using: service) { deliveries.append($0) }
        #expect(deliveries.isEmpty)
        let completion = try #require(answer)
        completion([UNNotificationRequest(identifier: "rv_reply", content: saved, trigger: nil)])
        let delivered = try #require(deliveries.first)
        #expect(delivered.title == saved.title)
        #expect(delivered.subtitle == saved.subtitle)
        #expect(delivered.body == "Replied to 3 notes on plan.md")
        #expect(delivered.threadIdentifier == saved.threadIdentifier)
        #expect(NSDictionary(dictionary: delivered.userInfo).isEqual(to: saved.userInfo))
        #expect(stage(delivered) == PushExtensionStage.openedReview)
        #expect(pictures == ["agent-ada"])
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .review("rv_reply")) == mark)
        #expect(try !marks.admit(
            5000, computerIDs: ["aa".repeated(32)], subject: .review("rv_reply"), rule: .consumingHandOff),
                "the refused replay must not leave a foreground hand-off")
        service.serviceExtensionTimeWillExpire()
        #expect(deliveries.count == 1, "expiry delivered again after the lookup finished")
    }

    @Test func aReplayDoesNotRestoreAnUntaggedDeliveredRecord() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        _ = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let unrelated = UNMutableNotificationContent()
        unrelated.title = "Unverified record"
        unrelated.userInfo = [PushPayloadKeys.extensionStage: PushExtensionStage.openedReview]
        let service = replayService(marks: marks, lookup: { completion in
            completion([UNNotificationRequest(identifier: "rv_reply", content: unrelated, trigger: nil)])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        let delivered = try #require(box.content)
        #expect(stage(delivered) == PushExtensionStage.replay)
        #expect(delivered.title != unrelated.title)
    }

    @Test func changedPictureAttributionInvalidatesReplayRedraw() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let opened = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let copy = try #require(opened.mutableCopy() as? UNMutableNotificationContent)
        copy.userInfo[PushPayloadKeys.senderPictureAgentID] = "different-agent"
        let service = replayService(marks: marks, picture: { _ in
            Issue.record("Unauthenticated attribution reached picture loading")
            return nil
        }, lookup: { completion in
            completion([UNNotificationRequest(identifier: "rv_reply", content: copy, trigger: nil)])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        #expect(stage(try #require(box.content)) == PushExtensionStage.replay)
    }

    @Test func aReplayWithNothingDeliveredKeepsTheGenericReplayNotice() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        _ = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        var lookups = 0
        let service = replayService(marks: marks, lookup: { completion in
            lookups += 1
            completion([])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        let delivered = try #require(box.content)
        expectGeneric(delivered, "no delivered notification")
        #expect(delivered.body == "needs you")
        #expect(stage(delivered) == PushExtensionStage.replay)
        #expect(lookups == 1)
        #expect(marks.mark(computerID: "aa".repeated(32), subject: .review("rv_reply")) == 5001)
    }

    @Test(arguments: [PushExtensionStage.opened, PushExtensionStage.openedElicitation,
                      PushExtensionStage.openedReview, PushExtensionStage.openedRoom,
                      PushExtensionStage.openedNotice])
    func aReplayCanKeepEveryOpenedStage(_ openedStage: String) throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        _ = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let previous = UNMutableNotificationContent()
        previous.title = "Kept title"
        previous.userInfo = [PushPayloadKeys.extensionStage: openedStage]
        previous.userInfo[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(
            identifier: "rv_reply", info: previous.userInfo, key: tapKey)
        let service = replayService(marks: marks, lookup: { completion in
            completion([UNNotificationRequest(identifier: "rv_reply", content: previous, trigger: nil)])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        let delivered = try #require(box.content)
        #expect(delivered.title == "Kept title")
        #expect(stage(delivered) == openedStage)
    }

    @Test(arguments: [PushExtensionStage.replay, PushExtensionStage.entered, "opened-future", ""])
    func aReplayDoesNotReuseAnUnopenedNotification(_ untrustedStage: String) throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        _ = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let previous = UNMutableNotificationContent()
        previous.title = "Must not be reused"
        previous.userInfo = [PushPayloadKeys.extensionStage: untrustedStage,
                             PushPayloadKeys.senderPictureName: "Planted",
                             PushPayloadKeys.senderPictureAgentID: "planted"]
        let service = replayService(marks: marks, picture: { _ in
            Issue.record("unopened attribution was used")
            return nil
        }, lookup: { completion in
            let other = UNMutableNotificationContent()
            other.title = "A different record"
            other.userInfo = [PushPayloadKeys.extensionStage: PushExtensionStage.openedReview]
            completion([UNNotificationRequest(identifier: "rv_reply", content: previous, trigger: nil),
                        UNNotificationRequest(identifier: "other", content: other, trigger: nil)])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        let delivered = try #require(box.content)
        expectGeneric(delivered, "unopened or another identifier")
        #expect(stage(delivered) == PushExtensionStage.replay)
    }

    @Test func aReplayLookupThatMissesTheDeadlineDeliversGenericContentOnlyOnce() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        let previous = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        var answer: (([UNNotificationRequest]) -> Void)?
        var deliveries: [UNNotificationContent] = []
        let service = replayService(marks: marks, picture: { _ in
            Issue.record("a late lookup tried to redraw the picture")
            return nil
        }, lookup: { answer = $0 })
        try receiveReviewReplay(using: service) { deliveries.append($0) }
        #expect(deliveries.isEmpty)
        service.serviceExtensionTimeWillExpire()
        let delivered = try #require(deliveries.first)
        expectGeneric(delivered, "lookup timed out")
        #expect(delivered.body == "needs you")
        #expect(stage(delivered) == PushExtensionStage.replay)
        let completion = try #require(answer)
        completion([UNNotificationRequest(identifier: "rv_reply", content: previous, trigger: nil)])
        service.serviceExtensionTimeWillExpire()
        #expect(deliveries.count == 1)
    }

    @Test func anUnknownSenderDoesNotLookUpDeliveredNotificationsAndStripsPlantedPictureKeys() throws {
        let phone = try AuthenticatedPushFixtures.phoneKey()
        let service = NotificationService(
            sealingKeys: { [phone] }, senderComputers: { [] },
            deliveredNotifications: { _ in Issue.record("a non-replay refusal queried delivered notifications") })
        let info: [AnyHashable: Any] = [
            PushPayloadKeys.sealedBlob: try AuthenticatedPushFixtures.envelope("ep-valid-auth-mode").base64EncodedString(),
            PushPayloadKeys.senderPictureName: "Planted name",
            PushPayloadKeys.senderPictureAgentID: "planted-id",
        ]
        let box = Box()
        service.didReceive(request(identifier: "rv_reply", userInfo: info)) { box.content = $0 }
        let delivered = try #require(box.content)
        expectGeneric(delivered, "unknown sender with planted picture attribution")
        #expect(delivered.body == "needs you")
        #expect(stage(delivered) == PushExtensionStage.unknownSenderKey)
        #expect(delivered.userInfo[PushPayloadKeys.senderPictureName] == nil)
        #expect(delivered.userInfo[PushPayloadKeys.senderPictureAgentID] == nil)
    }

    @Test func anAuthenticatedNotificationWithoutPictureAttributionKeepsItsAttachments() throws {
        let marks = AuthenticatedPushFixtures.freshMarks()
        _ = try deliverOpened("review-reply-multi-note", identifier: "rv_reply", marks: marks)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("creature.png")
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!.write(to: image)
        let previous = UNMutableNotificationContent()
        previous.title = "Already opened"
        previous.userInfo = [PushPayloadKeys.extensionStage: PushExtensionStage.openedReview]
        previous.userInfo[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(
            identifier: "rv_reply", info: previous.userInfo, key: tapKey)
        previous.attachments = [try UNNotificationAttachment(identifier: "creature", url: image)]
        let service = replayService(marks: marks, picture: { _ in
            Issue.record("missing attribution was guessed")
            return nil
        }, lookup: { completion in
            completion([UNNotificationRequest(identifier: "rv_reply", content: previous, trigger: nil)])
        })
        let box = Box()
        try receiveReviewReplay(using: service) { box.content = $0 }
        let delivered = try #require(box.content)
        #expect(delivered.title == "Already opened")
        #expect(delivered.attachments.map(\.identifier) == ["creature"])
        #expect(stage(delivered) == PushExtensionStage.openedReview)
    }
}

/// A tap on a version 2 notification reads its record from the computer whose
/// key verified it.
struct AuthenticatedTapWiringTests {
    private static func source(_ path: String) throws -> String {
        let text = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func aSecondKindOfTapCannotOverwriteTheFirstTapsOriginSlot() throws {
        let delegate = try Self.source("Alfonso/Push/PushAppDelegate.swift")
        let root = try Self.source("Alfonso/Navigation/RootRouter.swift")
        #expect(!delegate.contains("pendingPushComputerID"))
        #expect(!root.contains("pendingPushComputerID"))
    }

    @MainActor @Test func theQueueClaimsTwoKindsWithTheirOwnOriginsAndKeepsTheAgentMessageSource() throws {
        let report = PushRegistrationReport()
        let first = NotificationTapRouting(claim: .elicitation("card"), verifiedComputerID: "A", round: 4)
        let second = NotificationTapRouting(claim: .agentMessage(.init(agentID: "agent", callKey: "call", sessionID: "chat")),
                                            verifiedComputerID: "B")
        report.enqueueTap(first)
        report.enqueueTap(second)
        let taps = report.takeTaps()
        #expect(taps == [first, second])
        #expect(taps.first?.verifiedComputerID == "A" && taps.first?.round == 4)
        #expect(taps.last?.agentMessageRoute?.verifiedComputerID == "B")
        #expect(!first.canRoute(to: ["B"]))
        #expect(second.canRoute(to: ["B"]))
        #expect(report.takeTaps().isEmpty)
    }

    @Test func bothLivePushOpenersUseOnlyStillPairedSenderRows() throws {
        let delegate = try Self.source("Alfonso/Push/PushAppDelegate.swift")
        let service = try Self.source("AlfonsoNotificationService/NotificationService.swift")
        #expect(!delegate.contains("PushSenderKeyStore.shared.computers()"))
        #expect(!service.contains("PushSenderKeyStore.shared.computers()"))
        #expect(delegate.contains("senderComputers: { try PairedComputerList.pushSenderRows() }"))
        #expect(service.contains("senderComputers = { try PairedComputerList.pushSenderRows() }"))
        #expect(delegate.contains("PairedComputerList.retrySenderKeyPrune()"))
    }

    @Test func theTapCarriesTheComputerWhoseKeyVerifiedThePush() throws {
        let delegate = try Self.source("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("NotificationTapRouting(identifier: request.identifier, userInfo: userInfo,"))
        #expect(delegate.contains("PushRegistrationReport.shared.enqueueTap(routing)"))

        let root = try Self.source("Alfonso/Navigation/RootRouter.swift")
        #expect(root.contains("for tap in report.takeTaps() { claimNotificationTap(tap) }"))
        #expect(root.contains("guard canRoute(tap) else { return }"))
        #expect(root.contains("PushOrigin.computer(verifiedComputerID: tap.verifiedComputerID,"))
        #expect(root.contains("environment.rooms.notePushOrigin(roomID: route.roomID, computer: computer)"),
                "a room tap doesn't read the room from the computer that sent it")
    }
}
