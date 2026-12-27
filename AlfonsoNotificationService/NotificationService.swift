import CryptoKit
import Foundation
import Intents
import UserNotifications

/// Opens sealed routing and attribution before iOS displays an alert.
///
/// The agent name is sealed so Apple never sees it. After opening a payload
/// that names an ask, a consent request, a review reply, a room mention or a notice,
/// the extension may replace the generic title and group alerts by agent.
/// When it replaces display text, that text comes only from the opened
/// payload; for person-addressed cards the phone chooses the approval wording.
/// Unsigned version 1 pushes are refused. A version 2 push is sealed in HPKE
/// Auth mode with a sender key the phone stored for a
/// paired computer, so it opens only when that computer sealed it, and is then
/// checked for replay and relabelling (`AuthenticatedPushGate`). A
/// tap re-reads the real record from the user's computer rather than trusting
/// the alert.
/// When the app has left a picture of the agent's creature, the notification is
/// shown as a message from the agent, with that picture in place of the app icon.
/// Everything here runs inside the ~30s iOS allows before displaying the fallback.
final class NotificationService: UNNotificationServiceExtension {

    /// Reads on demand because the app may be suspended midway through key
    /// rotation, and this extension runs in a separate process with no shared
    /// memory. Tests replace the reader to exercise both keychain slots without
    /// touching the production item.
    private let sealingKeys: () throws -> [Curve25519.KeyAgreement.PrivateKey]

    /// The paired computers' sender keys, read for each version 2 push because
    /// the app replaces them whenever it reads a computer's keys again.
    private let senderComputers: () throws -> [PushSenderComputer]
    private let tapKey: () throws -> SymmetricKey
    /// What this phone calls the paired computer with this ID.
    private let computerName: (String) -> String?

    /// The replay marks shared with the app, or nil when the App Group
    /// container is unavailable, which refuses every version 2 push.
    private let replayMarks: () -> PushReplayMarks?

    /// Reads only the shared creature image; tests can supply bytes without
    /// writing into the app's shared folder.
    private let pictureDataForAgent: (String) -> Data?

    private let failureHistory: () -> PushFailureHistory?
    private var failureRecord = PushFailureRecord()

    /// Only the requests of delivered notifications are needed. Tests inject
    /// requests directly without reading the system notification center.
    typealias DeliveredNotifications = (@escaping ([UNNotificationRequest]) -> Void) -> Void
    private let deliveredNotifications: DeliveredNotifications

    override init() {
        sealingKeys = { try PushSealingKey.shared.privateKeys() }
        senderComputers = { try PairedComputerList.pushSenderRows() }
        tapKey = { try PushTapKeyStore.shared.key() }
        computerName = { id in PairedComputerList.load().first { $0.id == id }?.name }
        replayMarks = { PushReplayMarks.shared() }
        pictureDataForAgent = Self.readPicture
        failureHistory = { PushFailureHistory.shared() }
        deliveredNotifications = { completion in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                completion(notifications.map(\.request))
            }
        }
        super.init()
    }

    init(
        sealingKeys: @escaping () throws -> [Curve25519.KeyAgreement.PrivateKey],
        senderComputers: @escaping () throws -> [PushSenderComputer] = { [] },
        replayMarks: @escaping () -> PushReplayMarks? = { nil },
        pictureDataForAgent: ((String) -> Data?)? = nil,
        failureHistory: @escaping () -> PushFailureHistory? = { nil },
        deliveredNotifications: @escaping DeliveredNotifications = { $0([]) },
        tapKey: @escaping () throws -> SymmetricKey = { throw PushSealingKey.Failure.corruptStoredKey },
        computerName: @escaping (String) -> String? = { _ in nil }
    ) {
        self.sealingKeys = sealingKeys
        self.senderComputers = senderComputers
        self.tapKey = tapKey
        self.computerName = computerName
        self.replayMarks = replayMarks
        self.pictureDataForAgent = pictureDataForAgent ?? Self.readPicture
        self.failureHistory = failureHistory
        self.deliveredNotifications = deliveredNotifications
        super.init()
    }

    /// Held so `serviceExtensionTimeWillExpire` can deliver whatever was built
    /// before the deadline. iOS calls that method instead of the handler when
    /// time runs out, and a notification is shown either way.
    private var handler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private let deliveryLock = NSLock()

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let contentHandler = recording(contentHandler)
        guard let mutable = prepare(request, contentHandler) else {
            // Without a mutable copy, the extension-stage value cannot be added
            // to the alert. The separate failure history still records entry.
            // Deliver the original rather than dropping it: the placeholder is
            // uninformative but a silent drop loses the notification entirely.
            contentHandler(request.content)
            return
        }

        // Failures only add diagnostics; they never replace the sender's title
        // or grouping. Sealed attribution is used only after opening a payload
        // with a valid subject, so unreadable notifications keep the generic
        // fallback and remain recoverable by opening the app.
        guard let blob = PushPayloadReader.sealedBlob(in: request.content.userInfo) else {
            stage(mutable, PushExtensionStage.noSealedBlob)
            contentHandler(mutable)
            return
        }

        failureRecord.readEnvelope(blob)
        switch blob.first {
        case let version? where SealedPushPayload.signedVersions.contains(version):
            openAuthenticated(blob, request: request, into: mutable, contentHandler)
            return
        case SealedPushPayload.baseModeVersion:
            stage(mutable, PushExtensionStage.unsignedRefused)
        case nil:
            stage(mutable, PushExtensionStage.decryptFailed)
        default:
            stage(mutable, PushExtensionStage.unsupportedVersion)
        }
        contentHandler(mutable)
    }

    /// Delivers a version 2 push that has already been opened, as `didReceive`
    /// does after opening one.
    ///
    /// Split out so tests can drive the checks after opening with the producer's
    /// plaintext samples: CryptoKit chooses HPKE's ephemeral key itself, so a
    /// test can't seal an envelope byte-identical to the producer's, and the
    /// producer's version 2 envelope seals a plaintext that names no record.
    func didReceive(
        _ request: UNNotificationRequest,
        opened: AuthenticatedPushOpener.Opened,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let contentHandler = recording(contentHandler)
        guard let mutable = prepare(request, contentHandler) else {
            contentHandler(request.content)
            return
        }
        deliverAuthenticated(opened, request: request, into: mutable, contentHandler)
    }

    /// Takes a mutable copy of the arriving content, records that the
    /// extension ran, and removes every key the extension itself writes for the
    /// app. Nil when iOS gave no mutable copy.
    private func prepare(
        _ request: UNNotificationRequest,
        _ contentHandler: @escaping (UNNotificationContent) -> Void
    ) -> UNMutableNotificationContent? {
        handler = contentHandler
        let mutable = request.content.mutableCopy() as? UNMutableNotificationContent
        content = mutable
        guard let mutable else { return nil }

        // Recorded before any decision, then narrowed at each exit.
        //
        // Set here so it survives even a path that stops before deciding
        // anything: without it, an extension that ran and failed delivers the
        // sender's content unchanged and is indistinguishable from one the
        // system never invoked.
        //
        // Narrowed at each exit because the failures are not one failure.
        // They sit in different places — how the notification was composed, what
        // was sealed into it, which format was sent, whether the keys agree — and
        // a marker that only recorded "ran" would leave them looking identical.
        stage(mutable, PushExtensionStage.entered)

        // The app trusts these keys as the extension's own output: an id the
        // extension read out of a seal, and the computer whose key verified it.
        // A sender could put them in the clear, so they are removed before
        // anything is decided, and a refused or unreadable push then carries
        // no id a tap could act on.
        var info = mutable.userInfo
        for key in PushPayloadKeys.extensionOutputs { info[key] = nil }
        mutable.userInfo = info
        return mutable
    }

    /// Opens a version 2 push with the sender key stored for the computer its
    /// key id names, then delivers it through the checks.
    private func openAuthenticated(
        _ blob: Data,
        request: UNNotificationRequest,
        into mutable: UNMutableNotificationContent,
        _ contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let opened: AuthenticatedPushOpener.Opened
        do {
            opened = try AuthenticatedPushOpener.open(
                blob, trying: sealingKeys(), senders: senderComputers())
        } catch let refusal as AuthenticatedPushRefusal {
            // No stored computer holds the key: a push from a computer this
            // phone never stored keys for, or a forgery naming a made-up key.
            stage(mutable, refusal.stage)
            contentHandler(mutable)
            return
        } catch {
            // A stored key that didn't verify, a damaged blob, or keys that
            // can't be read before the first unlock.
            stage(mutable, PushExtensionStage.decryptFailed)
            contentHandler(mutable)
            return
        }
        deliverAuthenticated(opened, request: request, into: mutable, contentHandler)
    }

    /// Delivers an opened version 2 push if it passes the checks, or the
    /// sender's generic notice, with no ids attached, if it doesn't. A replay
    /// or scoped id mismatch can keep an already-opened notification under the same id.
    ///
    /// This extension can't hide an alert push (that needs Apple's filtering
    /// entitlement). Reusing a verified delivered notification keeps the generic
    /// notice from replacing a useful banner.
    private func deliverAuthenticated(
        _ opened: AuthenticatedPushOpener.Opened,
        request: UNNotificationRequest,
        into mutable: UNMutableNotificationContent,
        _ contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        failureRecord.readKind(inPlaintext: opened.plaintext)
        let marks = replayMarks()
        let confirmation = PushPayloadReader.confirmation(inPlaintext: opened.plaintext)
        if confirmation != nil {
            // Remembered before any check, so the app's open-time sweep can
            // remove whatever iOS ends up showing under this identifier.
            try? marks?.recordConfirmation(identifier: request.identifier)
        }
        do {
            // The gate binds the request identifier to the sealed payload.
            // An accepted push leaves a hand-off
            // so the app's foreground handler, which sees the same push next
            // when the app is open, can accept it once at the stamp just marked.
            _ = try AuthenticatedPushGate.check(
                opened, requestIdentifier: request.identifier, marks: marks, rule: .handingOff)
        } catch {
            stage(mutable, error.stage)
            if confirmation != nil {
                // A refused waiting confirmation shows only the fixed line,
                // with nothing to tap and no sender category or grouping.
                showRefusedConfirmation(mutable)
                contentHandler(mutable)
            } else if error == .replay || error == .notificationIDMismatch {
                redeliverOpenedNotification(identifier: request.identifier)
            } else {
                contentHandler(mutable)
            }
            return
        }
        // The key that verified decides where a tap reads the record, and the
        // sealed machine ID was checked against the computer's stored one.
        // Notices retain it for future routing, but do not yet open a record.
        // If two computers share the verifying key, it cannot identify which
        // computer sent the push.
        deliverOpened(
            opened.plaintext, identifier: request.identifier, verifiedComputerID: opened.sender.routeComputerID,
            into: mutable, contentHandler)
    }

    /// The content of a decrypted waiting confirmation the checks refused:
    /// the fixed line, no category or grouping, and a stage the app's
    /// open-time sweep recognises. It carries no reference, so a tap opens
    /// only the app.
    private func showRefusedConfirmation(_ mutable: UNMutableNotificationContent) {
        mutable.title = "Alfonso"
        mutable.subtitle = ""
        mutable.body = PushPayloadKeys.confirmationWaitingText
        mutable.categoryIdentifier = ""
        mutable.threadIdentifier = ""
        // Only the delivered item's stage changes: the refusal's own stage
        // was already recorded in the diagnostic `PushFailureHistory`.
        var info = mutable.userInfo
        info[PushPayloadKeys.extensionStage] = PushExtensionStage.refusedConfirmation
        mutable.userInfo = info
    }

    /// Uses only content already opened by this extension, never attribution
    /// or routing from the refused push. While the lookup and the picture
    /// restoration run, the generic content stays ready for
    /// `serviceExtensionTimeWillExpire`, which iOS calls when time runs out.
    private func redeliverOpenedNotification(identifier: String) {
        deliveredNotifications { [weak self] requests in
            guard let self, self.deliveryLock.withLock({ self.handler != nil }) else { return }
            let openedStages = [PushExtensionStage.opened, PushExtensionStage.openedElicitation,
                                PushExtensionStage.openedReview, PushExtensionStage.openedRoom,
                                PushExtensionStage.openedNotice, PushExtensionStage.openedAgentMessage,
                                PushExtensionStage.openedConfirmation]
            let previous = requests.first {
                $0.identifier == identifier
                    && openedStages.contains($0.content.userInfo[PushPayloadKeys.extensionStage] as? String ?? "")
                    && PushTapAuthentication.verifies(identifier: identifier, info: $0.content.userInfo, key: self.tapKey)
            }?.content
            let restored = previous.flatMap { self.restoringSenderPicture($0) }
            self.deliveryLock.lock()
            let handler = self.handler
            self.handler = nil
            let fallback = self.content
            self.deliveryLock.unlock()
            if let handler, let best = restored ?? fallback { handler(best) }
        }
    }

    private func restoringSenderPicture(_ previous: UNNotificationContent) -> UNNotificationContent? {
        guard let copy = previous.mutableCopy() as? UNMutableNotificationContent else { return nil }
        guard let name = previous.userInfo[PushPayloadKeys.senderPictureName] as? String,
              let agentID = previous.userInfo[PushPayloadKeys.senderPictureAgentID] as? String
        else {
            // An authenticated notification may have no picture attribution.
            // Its copy keeps any attachments iOS still makes available.
            return copy
        }
        let attributed = withSenderPicture(copy, attribution: Attribution(name: name, agentID: agentID))
        guard let restored = attributed.mutableCopy() as? UNMutableNotificationContent else { return copy }
        // The intent supplies only the picture; preserve the exact shown text,
        // grouping, routing and opened stage even if iOS changes display fields.
        restored.title = previous.title
        restored.subtitle = previous.subtitle
        restored.body = previous.body
        restored.threadIdentifier = previous.threadIdentifier
        restored.userInfo = previous.userInfo
        return restored
    }

    /// Carries an opened payload's record id and origin through to the app and
    /// applies its attribution.
    private func deliverOpened(
        _ plaintext: Data,
        identifier: String,
        verifiedComputerID: String?,
        into mutable: UNMutableNotificationContent,
        _ contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        // A waiting confirmation keeps the fixed generic line even after it
        // opens: no computer name, action, summary or request detail reaches
        // the lock screen. Only the reference, the verified computer and the
        // original expiry are left for the app, so a tap can find the matching
        // request on the live watch; the alert itself can't open or answer one.
        if let confirmation = PushPayloadReader.confirmation(inPlaintext: plaintext),
           let expiry = confirmation.expiresAtMs {
            var info = mutable.userInfo
            info[PushPayloadKeys.openedConfirmationRef] = confirmation.requestRef
            info[PushPayloadKeys.openedConfirmationComputer] = confirmation.computer
            info[PushPayloadKeys.openedConfirmationExpiresAtMs] = NSNumber(value: expiry)
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            mutable.title = "Alfonso"
            mutable.subtitle = ""
            mutable.body = PushPayloadKeys.confirmationWaitingText
            // No sender-supplied category, actions or grouping attach to it.
            mutable.categoryIdentifier = ""
            mutable.threadIdentifier = ""
            openedStage(mutable, PushExtensionStage.openedConfirmation, identifier: identifier)
            contentHandler(mutable)
            return
        }
        if let message = PushPayloadReader.agentMessage(inPlaintext: plaintext) {
            var info = mutable.userInfo
            info[PushPayloadKeys.agentMessageID] = message.collapseID
            info[PushPayloadKeys.agentMessageCallKey] = message.callKey
            info[PushPayloadKeys.agentMessageSessionID] = message.sessionId
            info[PushPayloadKeys.agentMessageAgentID] = message.agentId
            info[PushPayloadKeys.agentMessageEventAtMs] = message.eventAtMs
            info[PushPayloadKeys.machineID] = message.machineId
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            mutable.title = message.notificationTitle ?? "Alfonso"
            mutable.body = message.notificationBody
            mutable.subtitle = ""
            mutable.threadIdentifier = message.agentId
            let attribution = Attribution(name: mutable.title, agentID: message.agentId)
            openedStage(mutable, PushExtensionStage.openedAgentMessage, identifier: identifier, attribution: attribution)
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            return
        }
        if var notice = PushPayloadReader.notice(inPlaintext: plaintext) {
            if let text = NoticeText(plaintext, senderKind: notice.sender.kind, senderID: notice.sender.id,
                                     computer: verifiedComputerID.flatMap(computerName), languages: Bundle.main.preferredLocalizations) {
                notice.title = text.title ?? notice.title
                notice.body = text.body ?? notice.body
            }
            var info = mutable.userInfo
            info[PushPayloadKeys.noticeID] = notice.noticeId
            info[PushPayloadKeys.machineID] = notice.machineId
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            mutable.title = PushPayloadReader.displayText(notice.sender.name, limit: 64) ?? "Alfonso"
            mutable.body = notice.notificationBody ?? mutable.body
            mutable.subtitle = ""
            var attribution = Attribution()
            if let agentID = notice.sender.attributedAgentID, agentID.utf8.count <= 64 {
                mutable.threadIdentifier = agentID
                attribution = Attribution(name: mutable.title, agentID: agentID)
            }
            openedStage(mutable, PushExtensionStage.openedNotice, identifier: identifier, attribution: attribution)
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            return
        }
        if let summary = PushPayloadReader.noticeSummary(inPlaintext: plaintext) {
            var info = mutable.userInfo
            info[PushPayloadKeys.noticeIDs] = summary.noticeIds
            info[PushPayloadKeys.machineID] = summary.machineId
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            mutable.title = "Alfonso"
            mutable.subtitle = ""
            mutable.body = summary.notificationBody
            openedStage(mutable, PushExtensionStage.openedNotice, identifier: identifier)
            contentHandler(mutable)
            return
        }
        if let reply = PushPayloadReader.reviewReply(inPlaintext: plaintext) {
            var info = mutable.userInfo
            info[PushPayloadKeys.reviewID] = reply.reviewId
            // Which computer sent it, so a tap reads the review from there.
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            let attribution = applyAttribution(from: plaintext, to: mutable)
            applyDeliveryBody(from: plaintext, to: mutable)
            openedStage(mutable, PushExtensionStage.openedReview, identifier: identifier, attribution: attribution)
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            return
        }
        // A room post that names the reader: carry the room and the post so
        // a tap opens that room at that post, on the computer whose key
        // verified the push. The title names the agent and the room; the body
        // is only the sealed excerpt, never text from outside the seal.
        if let mention = PushPayloadReader.roomMention(inPlaintext: plaintext) {
            var info = mutable.userInfo
            info[PushPayloadKeys.roomID] = mention.roomId
            info[PushPayloadKeys.postSeq] = mention.postSeq
            // Which computer sent it, so a tap reads the room from there.
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            let attribution = applyRoomAttribution(mention, to: mutable)
            applyDeliveryBody(from: plaintext, to: mutable)
            openedStage(mutable, PushExtensionStage.openedRoom, identifier: identifier, attribution: attribution)
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            return
        }
        // Keep a consent request's elicitation id under its own userInfo key
        // so a tap can open that card and never an ask.
        if let elicitationID = PushPayloadReader.elicitationID(inPlaintext: plaintext) {
            var info = mutable.userInfo
            info[PushPayloadKeys.elicitationID] = elicitationID
            info[PushPayloadKeys.round] = PushPayloadReader.cardRound(inPlaintext: plaintext)
            // Which computer sent it, which the app uses to choose where a tap
            // reads the card (`PushOrigin`).
            info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
            mutable.userInfo = info
            let attribution = applyAttribution(from: plaintext, to: mutable)
            if let body = PushPayloadReader.cardDeliveryBody(inPlaintext: plaintext) {
                if attribution.name == nil { mutable.title = "Alfonso" }
                mutable.body = body
                mutable.subtitle = ""
            }
            if PushPayloadReader.isQuiet(inPlaintext: plaintext) {
                // The banner stands in for the earlier card's, without a sound
                // and without lighting up the screen.
                mutable.sound = nil
                mutable.interruptionLevel = .passive
            }
            openedStage(mutable, PushExtensionStage.openedElicitation, identifier: identifier, attribution: attribution)
            contentHandler(withSenderPicture(mutable, attribution: attribution))
            return
        }
        guard let askID = PushPayloadReader.askID(inPlaintext: plaintext) else {
            stage(mutable, PushExtensionStage.noAskID)
            contentHandler(mutable)
            return
        }
        // The ask id is carried through to the app, which resolves it
        // against live fleet state when the notification is tapped. The
        // sender's title and body are replaced only with text the sealed
        // payload carries (`applyAttribution`, `applyDeliveryBody`), and are
        // kept otherwise: this process cannot reach the computer to look the
        // ask up.
        var info = mutable.userInfo
        info[PushPayloadKeys.askID] = askID
        // Which computer sent it, which the app uses to choose where a tap
        // reads the ask (`PushOrigin`).
        info[PushPayloadKeys.verifiedComputer] = verifiedComputerID
        mutable.userInfo = info
        let attribution = applyAttribution(from: plaintext, to: mutable)
        applyDeliveryBody(from: plaintext, to: mutable)
        openedStage(mutable, PushExtensionStage.opened, identifier: identifier, attribution: attribution)
        contentHandler(withSenderPicture(mutable, attribution: attribution))
    }

    private func openedStage(_ content: UNMutableNotificationContent, _ value: String, identifier: String,
                             attribution: Attribution = Attribution()) {
        stage(content, value)
        var info = content.userInfo
        info[PushPayloadKeys.senderPictureName] = attribution.name
        info[PushPayloadKeys.senderPictureAgentID] = attribution.agentID
        if let key = try? tapKey() {
            info[PushPayloadKeys.routeMAC] = PushTapAuthentication.signature(identifier: identifier, info: info, key: key)
        }
        content.userInfo = info
    }

    /// The agent a notification was attributed to: the cleaned name it was
    /// titled with and the id it was grouped under, each nil when the payload
    /// didn't give a usable one.
    private struct Attribution {
        var name: String?
        var agentID: String?
    }

    /// Called only after decryption when the payload names exactly one record,
    /// so attribution cannot be attached to an ambiguous pointer.
    private func applyAttribution(
        from plaintext: Data, to mutable: UNMutableNotificationContent
    ) -> Attribution {
        var attribution = Attribution()
        // Retractions normally reach the app as silent pushes, not this extension.
        // Even if one is wrapped in an alert, it is not a delivery to attribute.
        guard PushPayloadReader.retraction(inPlaintext: plaintext) == nil else { return attribution }

        if let name = PushPayloadReader.agentName(inPlaintext: plaintext),
           let title = PushPayloadReader.displayText(name, limit: 64) {
            mutable.title = title
            attribution.name = title
        }
        // Registry ids are bounded in UTF-8 bytes, unlike display names. Refuse
        // an oversized id rather than truncating it into another agent's group.
        if let id = PushPayloadReader.agentID(inPlaintext: plaintext), id.utf8.count <= 64 {
            mutable.threadIdentifier = id
            attribution.agentID = id
        }
        return attribution
    }

    /// Titles a room mention with the agent and the room, such as "Host in
    /// Release planning". Both halves come from inside the seal and are
    /// cleaned for one line before display; a missing or unusable half keeps
    /// the sender's title, so a room the sealer didn't name still shows the
    /// generic notice rather than a half-built one. Grouping and the picture
    /// need the agent's registry id, so a mention without one keeps the
    /// sender's thread and shows no creature, but still opens its room.
    private func applyRoomAttribution(
        _ mention: PushRoomMention, to mutable: UNMutableNotificationContent
    ) -> Attribution {
        var attribution = Attribution()
        if let title = mention.notificationTitle {
            mutable.title = title
            // The picture needs the cleaned name the title used, not the raw
            // sealed value, so the intent and the title agree.
            attribution.name = PushPayloadReader.displayText(mention.agentName ?? "", limit: 64)
        }
        if let id = mention.agentId, !id.isEmpty, id.utf8.count <= 64 {
            mutable.threadIdentifier = id
            attribution.agentID = id
        }
        return attribution
    }

    /// Replaces the sender's placeholder body with what the sealed payload
    /// says is asked: a form's title and question count, an ask delivery's
    /// question, or a clarification update's question and reply excerpt.
    /// A payload without usable sealed text keeps the sender's body
    /// (`PushPayloadReader.deliveryBody`).
    private func applyDeliveryBody(from plaintext: Data, to mutable: UNMutableNotificationContent) {
        guard let body = PushPayloadReader.deliveryBody(inPlaintext: plaintext) else { return }
        mutable.body = body
    }

    /// The notification shown as a message from its agent, with the agent's
    /// picture where the app icon would be. That needs the agent's name and id
    /// from the payload and a picture the app has left for that agent. Without
    /// them, or if iOS refuses the change, the notification is shown as it is.
    private func withSenderPicture(
        _ mutable: UNMutableNotificationContent, attribution: Attribution
    ) -> UNNotificationContent {
        guard let name = attribution.name, let agentID = attribution.agentID,
              let picture = pictureDataForAgent(agentID)
        else { return mutable }
        let intent = NotificationPicture.messageIntent(
            agentID: agentID, agentName: name, body: mutable.body, picture: picture)
        // Donated without waiting for the donation to finish: the update below
        // reads the sender and the picture from the intent itself, and waiting
        // would spend the little time iOS gives this extension.
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate(completion: nil)
        return (try? mutable.updating(from: intent)) ?? mutable
    }

    private static func readPicture(agentID: String) -> Data? {
        guard let folder = NotificationPicture.folder() else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(
            NotificationPicture.fileName(agentID: agentID)))
    }

    /// Records how far this notification got.
    private func stage(_ content: UNMutableNotificationContent, _ value: String) {
        failureRecord.reached(value)
        var info = content.userInfo
        info[PushPayloadKeys.extensionStage] = value
        content.userInfo = info
    }

    override func serviceExtensionTimeWillExpire() {
        failureRecord.timeOut()
        // Called when iOS is about to display the notification regardless. The
        // best available content is delivered rather than nothing, since the
        // alternative is losing the notification.
        deliveryLock.lock()
        let handler = self.handler
        self.handler = nil
        let content = self.content
        deliveryLock.unlock()
        if let handler, let content {
            handler(content)
        }
    }

    /// Every exit, including expiry, uses the same one-shot recorder. A failed
    /// diagnostic write is ignored so the notification still reaches iOS.
    private func recording(
        _ contentHandler: @escaping (UNNotificationContent) -> Void
    ) -> (UNNotificationContent) -> Void {
        let record = PushFailureRecord()
        failureRecord = record
        let history = failureHistory()
        return { content in
            switch record.complete() {
            case .alreadyDelivered: return
            case let .deliver(entry):
                if let entry { history?.append(entry) }
                contentHandler(content)
            }
        }
    }
}
