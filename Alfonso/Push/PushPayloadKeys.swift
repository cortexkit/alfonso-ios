import Foundation

/// The payload keys that cross a process boundary.
///
/// The notification extension writes these and the app reads them, in separate
/// processes that share no state. A mismatch is not an error but an ABSENT
/// value: the notification still displays, having silently lost whatever the
/// key carried. So the strings are declared once here and compiled into both
/// targets, which makes divergence a compile error rather than a quiet
/// behavioural one.
///
/// This file is deliberately import-free beyond Foundation: it is compiled into
/// the extension, which runs under a tighter memory limit than the app and
/// should not pull in the transport SDK to learn payload keys.
enum PushPayloadKeys {
    /// Where the sealed blob rides in the APNs payload, base64-encoded.
    ///
    /// The service that sends notifications lives in another repository and
    /// writes this key from its own copy of the string, so no compiler can check
    /// that the two agree. A mismatch is silent — the notification arrives and
    /// the value is simply absent — which is why the agreement is checked by
    /// shared test data both sides decode rather than by inspection.
    static let sealedBlob = "cks"

    /// The computer-scoped collapse id, present only inside a sealed card or
    /// notice push.
    static let notificationID = "notificationId"

    /// Where the extension leaves the decrypted ask id for the app.
    ///
    /// Set only after a payload opens, so its presence means the ask id came out
    /// of an encrypted payload rather than off the wire in the clear.
    static let askID = "askId"

    /// The consent request a sealed payload names, read from inside the seal
    /// exactly as `askID` is, and the key the extension leaves the decrypted id
    /// under for the app. The same string in both places, as for asks.
    ///
    /// The id key, not `kind`, says which record a payload is about:
    /// `askId` names an ask and `elicitationId` a consent request.
    static let elicitationID = "elicitationId"

    /// Person-addressed cards add a kind for the phone's own approval wording
    /// and a line naming who asks, written by the computer rather than by the
    /// requesting agent. Both are inside the seal.
    static let cardKind = "cardKind"
    static let cardSubject = "subject"
    /// True on a card that takes the place of one that has just rung this phone.
    static let quiet = "quiet"

    /// Present in the seal only when the computer attests that a worker asked.
    static let viaWorker = "viaWorker"

    /// A sealed review pointer, left for the app without deciding tap routing.
    static let reviewID = "reviewId"
    static let fileName = "fileName"
    static let repliedNotes = "repliedNotes"

    /// A room post that names the reader, left for the app as the room and
    /// the post's sequence. The sealer cleans both the excerpt and the room
    /// title to one line of at most 150 characters before sealing; the phone
    /// cleans them again before display, so a sender that doesn't still shows
    /// one line. The `reason` distinguishes a floor handover (`floor`) from
    /// an ordinary mention (absent); any other reason reads as an ordinary
    /// mention, since a word this build doesn't know must not refuse the post.
    static let roomID = "roomId"
    static let roomTitle = "roomTitle"
    static let postSeq = "postSeq"
    static let excerpt = "excerpt"
    static let reason = "reason"

    /// Notice pointers open the bell, never an ask or a consent card.
    static let noticeID = "noticeId"
    static let noticeIDs = "noticeIds"

    /// The retraction names a banner by collapse id. The extension also leaves
    /// it on opened banners, with the agent, call key and stamp for tap/removal.
    static let agentMessageID = "agentMessageId"
    static let agentMessageAgentID = "agentMessageAgentId"
    static let agentMessageCallKey = "agentMessageCallKey"
    static let agentMessageSessionID = "agentMessageSessionId"
    static let agentMessageEventAtMs = "agentMessageEventAtMs"

    /// A waiting-confirmation alert and its silent withdrawal name one request
    /// by an opaque reference, never by the daemon's request id. Inside the
    /// seal, `computer` is the sending computer's pairing static key; the
    /// alert alone also carries the request's original expiry.
    static let requestRef = "request_ref"
    static let confirmationComputer = "computer"
    static let confirmationExpiresAtMs = "expires_at_ms"

    /// Where the extension leaves an opened waiting-confirmation alert's
    /// reference, computer and original expiry for the app. The tap proof
    /// covers all three, so a tap can't be pointed at another request.
    static let openedConfirmationRef = "nseConfirmationRef"
    static let openedConfirmationComputer = "nseConfirmationComputer"
    static let openedConfirmationExpiresAtMs = "nseConfirmationExpiresAtMs"

    /// The only text a waiting-confirmation alert ever shows, even after it
    /// opens: no computer name, action, summary or request detail. The
    /// computer and the action are named inside the app, on the confirmation
    /// sheet the live watch opens.
    static let confirmationWaitingText = "A confirmation is waiting"

    /// Optional attribution inside the seal, never sent in the clear to APNs.
    /// Older senders and unresolved agents omit these fields; the visible title
    /// and notification grouping must keep working without them.
    static let agentName = "agentName"
    static let agentID = "agentId"

    /// Which computer sent the notification, inside the seal: the machine ID
    /// its Callosum gives in its hello, which the phone records for each
    /// paired computer (`ComputerMachineIDs`). The extension leaves it under
    /// the same key for the app, so a tap reads its record there: an ask no
    /// computer has listed yet from that computer first, then from the others,
    /// and a card only from that computer. A computer that predates machine
    /// IDs omits it, and a tap then opens the record as before: from a
    /// computer that listed it, or else by asking every paired computer in
    /// turn.
    static let machineID = "machineId"

    /// Where the extension leaves, for the app, the pinned key (as
    /// `PairedComputer.id`) of the computer whose sender key verified a
    /// version 2 push. Never read from a payload: the extension removes it
    /// from every arriving notification first, so its presence means a
    /// version 2 push verified against that computer's stored key. A tap reads
    /// its record from that computer. Notices also retain the sealed `machineId`
    /// for future routing; other kinds do not pass it on.
    static let verifiedComputer = "verifiedComputer"
    static let routeMAC = "nseRouteMAC"

    /// Cleaned attribution kept by the extension for redrawing a delivered
    /// notification's creature picture. Never trusted on an arriving push.
    static let senderPictureName = "nseSenderName"
    static let senderPictureAgentID = "nseSenderAgentId"

    /// The keys the extension writes for the app. Removed from every arriving
    /// notification before anything is opened, so a sender can't place them in
    /// the clear and have a tap trust them as if they came out of a seal.
    static let extensionOutputs = [askID, elicitationID, reviewID, roomID, postSeq, noticeID, noticeIDs,
        machineID, verifiedComputer, routeMAC, round, senderPictureName, senderPictureAgentID,
        agentMessageID, agentMessageAgentID, agentMessageCallKey, agentMessageSessionID, agentMessageEventAtMs,
        openedConfirmationRef, openedConfirmationComputer, openedConfirmationExpiresAtMs]

    /// A form ask's delivery inside the seal: `answerKind` "form", the
    /// form's title, how many questions the delivery brings, and, for a round
    /// added after the first, which round it opens.
    static let answerKind = "answerKind"
    static let formTitle = "title"
    static let questionCount = "questionCount"
    static let round = "round"

    /// The ask's question inside a delivery or clarification update seal.
    /// Prefrontal cleans and cuts it before sealing, and may omit it to stay
    /// within the payload's size cap.
    static let question = "question"

    /// How far the notification extension got.
    ///
    /// Its PRESENCE says the extension ran at all; its VALUE says where it
    /// stopped. Both halves are needed, and for different reasons.
    ///
    /// Presence, because an extension that runs and fails delivers exactly what
    /// the sender composed — indistinguishable from an extension the system never
    /// invoked, which is a different problem entirely (the payload's shape, the
    /// entitlement, or the registration).
    ///
    /// Value, because the failures are not one failure. A notification with no
    /// sealed payload, a payload carrying no ask id, an envelope version this
    /// extension cannot open, and a payload that will not decrypt are faults in
    /// different places — how the notification was composed, what was sealed into
    /// it, which format was sent, and whether the keys agree. They are produced by
    /// different systems. A marker that only says "it ran" leaves them looking the
    /// same, which is the ambiguity it exists to remove, one layer further in.
    ///
    /// Deliberately in `userInfo` rather than a display field. The visible text
    /// is what a person reads on a lock screen, and spending it on a diagnostic
    /// would trade their experience for ours — while `userInfo` is invisible and
    /// readable from the delivered notification.
    static let extensionStage = "nse"

    /// What a sealed payload is asking for, read from INSIDE the seal.
    ///
    /// Sealed rather than carried at top level because the ask id must not travel
    /// in the clear. The service that relays notifications is deliberately unable
    /// to read what it carries, and a withdrawal names the same ask a delivery
    /// named — so a plaintext retraction would hand that service a fifth of all ask
    /// ids (the share that gets withdrawn) plus the timing that ties each one to
    /// the delivery it cancels.
    ///
    /// ABSENT MEANS DELIVERY. Payloads already proven on hardware carry no kind at
    /// all, and a reader that required one would reject every notification the
    /// current sender produces.
    static let kind = "kind"

    /// Withdraws a notification whose record no longer needs an answer: an ask
    /// when it rides beside `askId`, a consent request beside `elicitationId`.
    /// The word is the host sender's (`PushKind::Retraction` in prefrontal's
    /// push sender); the id key, not this kind, says which record it clears.
    static let kindRetraction = "retraction"

    /// A new ask appeared. Arrives as a visible banner.
    static let kindDelivery = "delivery"

    /// The agent appended to a pending ask's clarification thread. Arrives as
    /// a visible banner.
    static let kindThreadUpdate = "thread_update"

    /// The ask settled — answered, dismissed, or auto-proceeded. Arrives
    /// SILENT: it exists to let the app react immediately, and carries no
    /// alert body because announcing that a question no longer needs an
    /// answer would spend the channel's credibility at scale.
    static let kindAskResolved = "ask_resolved"

    /// A consent request appeared: `{elicitationId, kind, eventAtMs}`. Arrives
    /// as a visible banner; sealed attribution may name the agent, and a tap
    /// opens the card.
    static let kindElicitation = "elicitation"

    static let kindReviewReply = "review_reply"

    /// A room post that names the reader. Arrives as a visible banner; a tap
    /// opens the room at the post. The collapse id is per post
    /// (`roomId:postSeq`), so one mention never replaces another.
    static let kindRoomMention = "room_mention"

    static let kindNotice = "notice"
    static let kindNoticeSummary = "notice_summary"
    static let kindAgentMessage = "agent_message"
    /// A confirmation on a computer is waiting for this phone. A visible
    /// alert that only opens the app; it is not an approval card and its
    /// withdrawal is an ordinary `retraction` naming the same reference.
    static let kindConfirmationWaiting = "confirmation_waiting"

    /// The floor handover inside a `room_mention` push. Any other `reason`
    /// reads as an ordinary mention.
    static let reasonFloor = "floor"

    /// When the change the payload announces actually happened, in epoch
    /// milliseconds. Per-ask monotonic: the ask's asked_at for a delivery, the
    /// appended thread entry's own stamp for a thread update, the resolution
    /// timestamp for a settle. The app merges events on this stamp rather than
    /// on arrival order, because push and poll race routinely and the older
    /// truth must not win the race.
    static let eventAtMs = "eventAtMs"
}

/// Where the notification extension stopped.
///
/// Spelled out as strings because they are read from a delivered notification's
/// stored payload by a person diagnosing a failure, not by code.
enum PushExtensionStage {
    /// Ran, and nothing has been decided yet. Overwritten by every later stage,
    /// so seeing it means the extension stopped somewhere unaccounted for.
    static let entered = "entered"
    /// The notification carried no sealed payload. The fault is in how it was
    /// composed, before any encryption is involved.
    static let noSealedBlob = "no-blob"
    /// The payload decrypted, and carried no ask id. The encryption agreed; what
    /// was sealed into it did not.
    static let noAskID = "no-ask-id"
    /// The envelope names a version this extension cannot open. It may be valid
    /// for a newer client, so it is not a decryption failure.
    static let unsupportedVersion = "unsupported-version"
    /// Version 1 proves nothing about its sender. Every paired computer seals
    /// version 2 for a phone that acknowledged its sender key.
    static let unsignedRefused = "unsigned-refused"
    /// The payload would not decrypt. The keys disagree, the blob is damaged, or
    /// the phone has not been unlocked since it started.
    static let decryptFailed = "decrypt-failed"
    /// Opened, and the ask id was carried through.
    static let opened = "opened"
    /// Opened, and a consent request's id was carried through.
    static let openedElicitation = "opened-elicitation"
    static let openedReview = "opened-review"
    /// Opened, and a room mention's room and post were carried through.
    static let openedRoom = "opened-room"
    /// Opened, and a single notice or summary's ids were carried through.
    static let openedNotice = "opened-notice"
    static let openedAgentMessage = "opened-agent-message"
    /// Not the extension's: the app's own alert about a message that it
    /// couldn't send (`StoppedMessageAlerts`).
    static let messageStopped = "message-stopped"
    static let openedConfirmation = "opened-confirmation"
    /// A decrypted waiting confirmation or withdrawal that the checks
    /// refused, shown with only the fixed line.
    static let refusedConfirmation = "refused-confirmation"
    /// The sealed computer of a waiting-confirmation push isn't the one
    /// paired computer whose key verified it.
    static let confirmationComputerMismatch = "confirmation-computer-mismatch"
    /// A version 2 push names a sender key no stored paired computer holds.
    static let unknownSenderKey = "unknown-sender-key"
    /// A version 3 push names a sender key whose secret the phone doesn't hold.
    static let missingSecret = "missing-secret"
    /// A version 2 push verified, and its sealed machine ID isn't the one
    /// stored for the computer whose key verified it.
    static let machineIDMismatch = "machine-id-mismatch"
    /// A version 2 push carried no usable event stamp, so it could not be
    /// checked for replay.
    static let noEventStamp = "no-event-stamp"
    /// A version 2 push's stamp is not newer than the newest accepted for its
    /// record: the same push delivered again.
    static let replay = "replay"
    /// The replay marks could not be read or written, so a version 2 push
    /// could not be checked.
    static let replayUnavailable = "replay-unavailable"
    static let replayBackgroundUnavailable = "replay-background-unavailable"
    /// A version 2 alert's identifier, which iOS takes from the APNs collapse
    /// id, isn't the sealed record id.
    static let collapseIDMismatch = "collapse-id-mismatch"
    /// The scoped card id doesn't match the sealed card and computer or the request.
    static let notificationIDMismatch = "notification-id-mismatch"
}

/// What a form ask's notification says under its agent's name, from the form's
/// sealed delivery: "Plan the release · 6 questions" when the form arrives, and
/// "Schedule the launch · 2 new questions" for a round added after the person
/// answered the earlier ones. The payload never carries question text.
struct PushFormSummary: Equatable {
    let title: String
    let questionCount: Int
    /// 1 for the form's first delivery, 2 or more for a round added later.
    let round: Int

    /// The most characters of a title shown. Prefrontal cuts titles to this length
    /// before sealing them, so it only bites on a sender that doesn't.
    static let titleLimit = 150

    /// The notification's body, or nil when the title is empty once cleaned,
    /// which leaves the sender's own body in place.
    var body: String? {
        guard let shown = PushPayloadReader.displayText(title, limit: Self.titleLimit) else { return nil }
        let questions = questionCount == 1 ? "question" : "questions"
        let count = round > 1 ? "\(questionCount) new \(questions)" : "\(questionCount) \(questions)"
        return "\(shown) · \(count)"
    }
}

/// Review pushes describe which file got replies, not what the replies said.
/// Display text is derived locally; no reply-text or body field is decoded.
struct PushReviewReply: Decodable, Equatable {
    let reviewId: String
    let agentId: String?
    let agentName: String?
    let machineId: String?
    let eventAtMs: Int64
    let fileName: String
    let repliedNotes: Int

    var notificationTitle: String? {
        agentName.flatMap { PushPayloadReader.displayText($0, limit: 64) }
    }

    var notificationBody: String? {
        guard repliedNotes > 0, let name = PushPayloadReader.displayText(fileName, limit: 150) else { return nil }
        return repliedNotes == 1 ? "Replied to your note on \(name)" : "Replied to \(repliedNotes) notes on \(name)"
    }
}

/// A room post that names the reader: which room, which post, and a one-line
/// excerpt of its text. The phone never shows text from outside this sealed
/// payload in the alert; when the excerpt or the room title is missing or
/// unusable the sender's placeholder stays. Unknown fields decode as if they
/// were not there, because a newer sender may add fields this build doesn't
/// know without changing what the phone must do.
struct PushRoomMention: Decodable, Equatable {
    let roomId: String
    let roomTitle: String?
    let postSeq: UInt64
    let excerpt: String?
    let eventAtMs: Int64
    let agentId: String?
    let agentName: String?
    let machineId: String?
    let reason: String?

    /// Whether the post hands the reader the floor. Any other reason,
    /// including an unknown one, reads as an ordinary mention.
    var isFloor: Bool { reason == PushPayloadKeys.reasonFloor }

    /// The agent and the room, such as "Host in Release planning". Both
    /// halves are cleaned for one line before display; a missing or unusable
    /// half keeps the sender's title.
    var notificationTitle: String? {
        guard let agent = agentName.flatMap({ PushPayloadReader.displayText($0, limit: 64) }),
              let room = roomTitle.flatMap({ PushPayloadReader.displayText($0, limit: 64) })
        else { return nil }
        return "\(agent) in \(room)"
    }

    /// The post's excerpt on one line. The floor handover's excerpt already
    /// reads "You have the floor", so it shows through the same path as any
    /// other excerpt.
    var notificationBody: String? {
        excerpt.flatMap { PushPayloadReader.displayText($0, limit: PushPayloadReader.questionLimit) }
    }
}

/// Reading an APNs payload, kept out of the extension class so it is reachable.
///
/// A `UNNotificationServiceExtension` subclass is instantiated by iOS inside a
/// process no unit test runs in, so any rule written as a method on it can only
/// be exercised by delivering a real notification. These are free functions on
/// shared source compiled into both targets, which is what lets the rules below
/// be tested at all.
enum PushPayloadReader {
    /// Extracts the sealed blob from an APNs payload.
    ///
    /// Returns nil rather than throwing for every shape that is not base64 under
    /// the agreed key: a notification carrying no sealed payload is a normal
    /// thing to receive, not a failure to report.
    static func sealedBlob(in userInfo: [AnyHashable: Any]) -> Data? {
        guard let encoded = userInfo[PushPayloadKeys.sealedBlob] as? String else { return nil }
        return Data(base64Encoded: encoded)
    }

    /// Reads the ask id out of decrypted plaintext.
    ///
    /// The id needs a lookup the device performs itself. An empty string is
    /// refused rather than passed on: it would route the app to a
    /// lookup that cannot match, which renders as "already answered" and blames
    /// the ask for the payload's defect.
    static func askID(inPlaintext plaintext: Data) -> String? {
        guard case let .ask(id) = subject(inPlaintext: plaintext) else { return nil }
        return id
    }

    /// Reads a consent request's id out of decrypted plaintext, under the same
    /// rules as the ask id.
    static func elicitationID(inPlaintext plaintext: Data) -> String? {
        guard case let .elicitation(id) = subject(inPlaintext: plaintext) else { return nil }
        return id
    }

    /// Keeps a malformed field distinct from a missing one during admission.
    static func notificationIDField(inPlaintext plaintext: Data) -> Any? {
        fields(plaintext)?[PushPayloadKeys.notificationID]
    }

    static func isQuiet(inPlaintext plaintext: Data) -> Bool {
        fields(plaintext)?[PushPayloadKeys.quiet] as? Bool == true
    }

    /// A card's reopen count. Missing means the initial round; a present value
    /// must be a positive JSON integer, never a string or boolean.
    static func cardRound(inPlaintext plaintext: Data) -> UInt64? {
        guard let fields = fields(plaintext) else { return nil }
        guard let value = fields[PushPayloadKeys.round] else { return 0 }
        return roomPostSeq(value)
    }

    static func reviewID(inPlaintext plaintext: Data) -> String? {
        guard case let .review(id) = subject(inPlaintext: plaintext) else { return nil }
        return id
    }

    /// Reads a room mention's room out of decrypted plaintext, under the same
    /// exclusivity as the ask id: a payload that names several records names
    /// none.
    static func roomID(inPlaintext plaintext: Data) -> String? {
        guard case let .room(roomID, _) = subject(inPlaintext: plaintext) else { return nil }
        return roomID
    }

    /// Reads a room mention's post sequence out of decrypted plaintext.
    static func postSeq(inPlaintext plaintext: Data) -> UInt64? {
        guard case let .room(_, postSeq) = subject(inPlaintext: plaintext) else { return nil }
        return postSeq
    }

    /// Reads a room mention out of decrypted plaintext. The kind must be the
    /// room kind and the subject must be a room; unknown fields are ignored by
    /// the decoder, so a newer sender may add fields without refusing old
    /// builds. A missing or unusable stamp refuses, like any other version 2
    /// push, since the mark can't be checked without it.
    static func roomMention(inPlaintext plaintext: Data) -> PushRoomMention? {
        guard fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindRoomMention,
              case .room = subject(inPlaintext: plaintext),
              let mention = try? JSONDecoder().decode(PushRoomMention.self, from: plaintext),
              !mention.roomId.isEmpty, mention.postSeq > 0, mention.eventAtMs > 0 else { return nil }
        return mention
    }

    static func reviewReply(inPlaintext plaintext: Data) -> PushReviewReply? {
        guard fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindReviewReply,
              reviewID(inPlaintext: plaintext) != nil,
              let reply = try? JSONDecoder().decode(PushReviewReply.self, from: plaintext),
              reply.repliedNotes > 0, reply.eventAtMs > 0 else { return nil }
        return reply
    }

    static func notice(inPlaintext plaintext: Data) -> PushNotice? {
        guard case .notice = subject(inPlaintext: plaintext),
              let notice = try? JSONDecoder().decode(PushNotice.self, from: plaintext),
              notice.eventAtMs > 0, notice.notificationTitle != nil,
              !notice.sender.id.isEmpty,
              displayText(notice.sender.name, limit: 64) != nil else { return nil }
        return notice
    }

    static func noticeSummary(inPlaintext plaintext: Data) -> PushNoticeSummary? {
        guard case .noticeSummary = subject(inPlaintext: plaintext),
              let summary = try? JSONDecoder().decode(PushNoticeSummary.self, from: plaintext),
              summary.count > 0, summary.eventAtMs > 0,
              summary.noticeIds.allSatisfy({ $0 > 0 }) else { return nil }
        return summary
    }

    static func agentMessage(inPlaintext plaintext: Data) -> PushAgentMessage? {
        guard let fields = fields(plaintext),
              fields[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindAgentMessage,
              hasNoOtherPointers(fields), fields[PushPayloadKeys.agentMessageID] == nil,
              let message = try? JSONDecoder().decode(PushAgentMessage.self, from: plaintext),
               wireIdentifier(message.agentId) != nil, message.agentId.utf8.count <= 64,
               message.sender.attributedAgentID == message.agentId,
               wireIdentifier(message.machineId) != nil, wireIdentifier(message.callKey) != nil,
               wireIdentifier(message.sessionId) != nil,
              !message.runner.isEmpty, !message.harness.isEmpty,
               message.key.map({ wireIdentifier($0) != nil && $0.utf8.count <= 64 }) ?? true,
              eventAtMs(inPlaintext: plaintext) == message.eventAtMs,
              message.notificationTitle != nil else { return nil }
        return message
    }

    private static func hasNoOtherPointers(_ fields: [String: Any]) -> Bool {
        [PushPayloadKeys.askID, PushPayloadKeys.elicitationID, PushPayloadKeys.reviewID,
         PushPayloadKeys.roomID, PushPayloadKeys.postSeq, PushPayloadKeys.noticeID,
         PushPayloadKeys.noticeIDs].allSatisfy { fields[$0] == nil }
    }

    /// Reads optional sealed attribution without deciding which record it names.
    /// The extension validates the subject before using the name for display.
    static func agentName(inPlaintext plaintext: Data) -> String? {
        guard let fields = fields(plaintext), let name = fields[PushPayloadKeys.agentName] as? String,
              !name.isEmpty else { return nil }
        if fields[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindElicitation,
           fields[PushPayloadKeys.cardKind] as? String == "sandbox_escape" {
            let cleaned = String(name.unicodeScalars.filter { $0.properties.generalCategory != .format })
            return cleaned.isEmpty ? nil : cleaned
        }
        return name
    }

    /// Reads the optional registry identifier; its byte limit is enforced by
    /// the extension before using it as a notification thread identifier.
    static func agentID(inPlaintext plaintext: Data) -> String? {
        guard let id = fields(plaintext)?[PushPayloadKeys.agentID] as? String,
              !id.isEmpty else { return nil }
        return id
    }

    /// Reads the optional machine ID of the computer that sent the payload.
    /// Nil when it is absent, empty or not a string.
    static func machineID(inPlaintext plaintext: Data) -> String? {
        guard let id = fields(plaintext)?[PushPayloadKeys.machineID] as? String,
              !id.isEmpty else { return nil }
        return id
    }

    /// The sealed `eventAtMs`, when it is a positive whole number of
    /// milliseconds. Nil for an absent stamp, a fraction, a boolean, a string
    /// or a value outside 64 bits: a version 2 push without a usable stamp
    /// can't be checked for replay and is refused.
    static func eventAtMs(inPlaintext plaintext: Data) -> Int64? {
        guard let number = fields(plaintext)?[PushPayloadKeys.eventAtMs] as? NSNumber,
              // A boolean, or a decimal the JSON parser kept for a number too
              // large for a machine integer, is not a CFNumber.
              CFGetTypeID(number) == CFNumberGetTypeID()
        else { return nil }
        let value = number.int64Value
        // A fraction, or a whole number too large for 64 bits, doesn't
        // round-trip through a 64-bit integer.
        guard value > 0, number == NSNumber(value: value) else { return nil }
        return value
    }

    /// The notification text from a sealed form, ask delivery or update, review reply
    /// or room mention. Review replies use only a file name and count, never
    /// thread text; room mentions use only the post's excerpt, never the
    /// post's full text. An absent body keeps the sender's placeholder;
    /// retractions have none.
    static func deliveryBody(inPlaintext plaintext: Data) -> String? {
        guard retraction(inPlaintext: plaintext) == nil else { return nil }
        if let body = cardDeliveryBody(inPlaintext: plaintext) { return body }
        if fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindReviewReply {
            return reviewReply(inPlaintext: plaintext)?.notificationBody
        }
        if fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindRoomMention {
            return roomMention(inPlaintext: plaintext)?.notificationBody
        }
        if fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindThreadUpdate {
            return threadUpdateBody(inPlaintext: plaintext)
        }
        if let summary = formSummary(inPlaintext: plaintext) { return summary.body }
        return question(inPlaintext: plaintext)
    }

    /// A clarification reply names its question and quotes only the sealed
    /// excerpt. Both are required: older pushes carry neither and keep the
    /// sender's generic notice. No ask lookup or unsealed text fills a gap.
    static func threadUpdateBody(inPlaintext plaintext: Data) -> String? {
        guard askID(inPlaintext: plaintext) != nil,
              let fields = fields(plaintext),
              fields[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindThreadUpdate,
              let rawQuestion = fields[PushPayloadKeys.question] as? String,
              let question = displayText(rawQuestion, limit: Int.max),
              let rawExcerpt = fields[PushPayloadKeys.excerpt] as? String,
              let excerpt = displayText(rawExcerpt, limit: questionLimit)
        else { return nil }
        let shownQuestion = question.count > questionLimit
            ? String(question.prefix(questionLimit - 1)) + "…" : question
        return "On “\(shownQuestion)”: \(excerpt)"
    }

    /// The phone owns the approval wording. Depending on the card kind, the
    /// opened payload supplies the subject line or requester attribution.
    /// Without a card kind the caller keeps the notification's placeholder body.
    static func cardDeliveryBody(inPlaintext plaintext: Data) -> String? {
        guard let fields = fields(plaintext),
              fields[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindElicitation,
              elicitationID(inPlaintext: plaintext) != nil,
              let kind = fields[PushPayloadKeys.cardKind] as? String else { return nil }
        let heading: String
        if kind == "manifest_binding" {
            // Never append a card subject: it could carry repository details.
            guard let name = agentName(inPlaintext: plaintext),
                  let shown = displayText(name.split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: 64)
            else { return "Approve a repository" }
            return "Approve a repository for \(shown)"
        }
        // A settings change never shows its subject or any plan detail on the
        // lock screen; the card itself shows the change once opened.
        if kind == "config_plan" { return "Approve a settings change" }
        if kind == "sandbox_escape" {
            // Use only sealed attribution, never the card subject or command details.
            let name = agentName(inPlaintext: plaintext).flatMap {
                displayText($0.split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: 64)
            }
            let requester: String
            if let marker = fields[PushPayloadKeys.viaWorker] as? NSNumber,
               CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue {
                requester = name.map { "A worker of \($0)" } ?? "A worker"
            } else {
                requester = name ?? "A Fonso"
            }
            return "\(requester) asks to run a command outside its sandbox"
        }
        switch kind {
        case "secret_use": heading = "Approve secret use"
        case "flow_install": heading = "Approve a flow install"
        case "consent": heading = "Approve on this phone"
        case "rich_ui": heading = "Approve a view"
        default: heading = "Approval needed"
        }
        guard let raw = fields[PushPayloadKeys.cardSubject] as? String else { return heading }
        // Replace line breaks before the shared display cleaner so words stay
        // separate. Card subjects use the producer's scalar limit, not the
        // grapheme limit retained for older notification text.
        let singleLine = String(String.UnicodeScalarView(raw.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
                ? " " : scalar
        }))
        guard let cleaned = displayText(singleLine, limit: Int.max) else { return heading }
        let scalars = cleaned.unicodeScalars
        let subject = scalars.count > 200
            ? String(String.UnicodeScalarView(scalars.prefix(199))) + "…"
            : cleaned
        return "\(heading)\n\(subject)"
    }

    /// The most characters of a question shown. Prefrontal cuts a question to this
    /// length before sealing it, so it only bites on a sender that doesn't.
    static let questionLimit = 150

    /// A single-question ask's question, cleaned for one line and cut to
    /// `questionLimit` characters. Nil for a form, for any kind but a
    /// delivery (a payload with no kind is one), and for a question that is
    /// absent, not a string, or empty once cleaned.
    static func question(inPlaintext plaintext: Data) -> String? {
        guard let fields = fields(plaintext),
              fields[PushPayloadKeys.answerKind] as? String != "form",
              fields[PushPayloadKeys.kind] == nil
                || fields[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindDelivery,
              let question = fields[PushPayloadKeys.question] as? String
        else { return nil }
        return displayText(question, limit: questionLimit)
    }

    /// A form ask's delivery: its title, how many questions it brings, and
    /// the round it opens (1 when the payload names none). Nil unless the
    /// payload names a form with a title and at least one question.
    static func formSummary(inPlaintext plaintext: Data) -> PushFormSummary? {
        guard let fields = fields(plaintext),
              fields[PushPayloadKeys.answerKind] as? String == "form",
              let title = fields[PushPayloadKeys.formTitle] as? String,
              let count = fields[PushPayloadKeys.questionCount] as? Int, count > 0
        else { return nil }
        let round = fields[PushPayloadKeys.round] as? Int ?? 1
        return PushFormSummary(title: title, questionCount: count, round: max(1, round))
    }

    /// Sealed text made safe to show on one line: Unicode controls and line
    /// separators removed before trimming, then cut to `limit` whole
    /// characters, so the text can't add a line or end halfway through a
    /// grapheme. Marks that turn the direction of writing go as well: with
    /// one, a name or a file could read as another. Other format scalars, such
    /// as emoji joiners, stay. Nil when nothing is left.
    static func displayText(_ raw: String, limit: Int) -> String? {
        let scalars = raw.unicodeScalars.filter {
            $0.properties.generalCategory != .control && !CharacterSet.newlines.contains($0)
                && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = String(cleaned.prefix(limit))
        return shown.isEmpty ? nil : shown
    }

    /// Which record a payload names, decided by its id key alone.
    ///
    /// Every record-id reader goes through here so asks, consent requests,
    /// reviews and room mentions cannot be mistaken for each other. The id key
    /// names the record type; `kind` is read afterwards as the event for that
    /// type. A room mention needs both its room and its post: the room alone
    /// names no single post to open. Multiple ids, or none, name nothing:
    /// choosing one could open or clear the wrong record. An empty id is
    /// refused too, since it would route to a lookup that cannot match.
    static func subject(inPlaintext plaintext: Data) -> PushSubject? {
        guard let fields = fields(plaintext) else { return nil }
        let kind = fields[PushPayloadKeys.kind] as? String
        // A reference names a waiting confirmation and nothing else, so a
        // payload carrying one can never borrow another record's routing.
        if kind == PushPayloadKeys.kindConfirmationWaiting || fields[PushPayloadKeys.requestRef] != nil {
            return confirmation(inPlaintext: plaintext).map { PushSubject.confirmation($0.requestRef) }
        }
        if kind == PushPayloadKeys.kindAgentMessage {
            guard let message = agentMessage(inPlaintext: plaintext) else { return nil }
            return .agentMessage(message.collapseID, agentID: message.agentId)
        }
        if let rawID = fields[PushPayloadKeys.agentMessageID] {
            guard kind == PushPayloadKeys.kindRetraction, hasNoOtherPointers(fields),
                  let id = wireIdentifier(rawID), id.utf8.count <= 64,
                  let agentID = wireIdentifier(fields[PushPayloadKeys.agentID]),
                  agentID.utf8.count <= 64 else { return nil }
            return .agentMessageRetraction(id, agentID: agentID)
        }
        if kind == PushPayloadKeys.kindNotice || kind == PushPayloadKeys.kindNoticeSummary {
            // A notice can never borrow another record's routing, even when
            // the extra pointer has the wrong type or is empty.
            guard [PushPayloadKeys.askID, PushPayloadKeys.elicitationID, PushPayloadKeys.reviewID,
                   PushPayloadKeys.roomID, PushPayloadKeys.postSeq].allSatisfy({ fields[$0] == nil })
            else { return nil }
            if kind == PushPayloadKeys.kindNotice {
                guard fields[PushPayloadKeys.noticeIDs] == nil,
                      let id = roomPostSeq(fields[PushPayloadKeys.noticeID]) else { return nil }
                return .notice(id)
            }
            guard fields[PushPayloadKeys.noticeID] == nil else { return nil }
            return .noticeSummary
        }
        guard fields[PushPayloadKeys.noticeID] == nil, fields[PushPayloadKeys.noticeIDs] == nil
        else { return nil }
        let askID = wireIdentifier(fields[PushPayloadKeys.askID])
        let elicitationID = wireIdentifier(fields[PushPayloadKeys.elicitationID])
        let reviewID = wireIdentifier(fields[PushPayloadKeys.reviewID])
        let roomID = wireIdentifier(fields[PushPayloadKeys.roomID])
        let postSeq = roomPostSeq(fields[PushPayloadKeys.postSeq])
        switch (askID, elicitationID, reviewID, roomID, postSeq) {
        case let (askID?, nil, nil, nil, nil): return .ask(askID)
        case let (nil, elicitationID?, nil, nil, nil):
            guard cardRound(inPlaintext: plaintext) != nil else { return nil }
            return .elicitation(elicitationID)
        case let (nil, nil, reviewID?, nil, nil): return .review(reviewID)
        case let (nil, nil, nil, roomID?, postSeq?): return .room(roomID: roomID, postSeq: postSeq)
        default: return nil
        }
    }

    /// Remote routing IDs are opaque. The separator belongs only to keys the
    /// app built locally to associate a record with its computer.
    static func wireIdentifier(_ value: Any?) -> String? {
        guard let id = value as? String, !id.isEmpty,
              !id.unicodeScalars.contains("\u{1}") else { return nil }
        return id
    }

    /// A room mention's post sequence, when it is a positive whole number.
    /// Nil for an absent, zero, fractional, boolean, string or oversized
    /// value: a version 2 push without a usable post can't name which post to
    /// open and is refused.
    static func roomPostSeq(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID()
        else { return nil }
        let seq = number.uint64Value
        guard seq > 0, number == NSNumber(value: seq) else { return nil }
        return seq
    }

    /// The withdrawal a payload carries, naming the record type it clears.
    ///
    /// The id key decides the record type, and the kind must be the retraction
    /// kind. A payload with no kind is a delivery, and an unknown kind withdraws
    /// nothing: removing a notification on a word this build does not know
    /// would discard a question on the strength of not understanding it.
    static func retraction(inPlaintext plaintext: Data) -> PushRetraction? {
        guard fields(plaintext)?[PushPayloadKeys.kind] as? String == PushPayloadKeys.kindRetraction
        else { return nil }
        switch subject(inPlaintext: plaintext) {
        case let .ask(id)?: return .ask(id)
        case let .elicitation(id)?: return .elicitation(id)
        case let .agentMessageRetraction(id, agentID)?:
            guard let stamp = eventAtMs(inPlaintext: plaintext) else { return nil }
            return .agentMessage(id, agentID: agentID, eventAtMs: stamp)
        case .confirmation?:
            guard let withdrawal = confirmation(inPlaintext: plaintext), withdrawal.isWithdrawal else { return nil }
            return .confirmation(withdrawal.requestRef, notificationID: withdrawal.notificationID)
        case .review?, .room?, .notice?, .noticeSummary?, .agentMessage?, nil: return nil
        }
    }

    /// A waiting-confirmation alert or its withdrawal, read under the exact
    /// field spellings of the sender's samples in
    /// `AlfonsoTests/Fixtures/push-confirmation-waiting-v1`. Nil unless the kind is the
    /// alert's or a retraction, the payload names no other record, the
    /// reference is 32 and the computer 64 lowercase hex characters, the
    /// sealed collapse id is present, and the stamp is usable. An alert also
    /// needs its original expiry as a positive whole number of milliseconds.
    static func confirmation(inPlaintext plaintext: Data) -> PushConfirmation? {
        guard let fields = fields(plaintext), let kind = fields[PushPayloadKeys.kind] as? String,
              kind == PushPayloadKeys.kindConfirmationWaiting || kind == PushPayloadKeys.kindRetraction,
              hasNoOtherPointers(fields), fields[PushPayloadKeys.agentMessageID] == nil,
              let reference = fields[PushPayloadKeys.requestRef] as? String, isLowercaseHex(reference, count: 32),
              let computer = fields[PushPayloadKeys.confirmationComputer] as? String, isLowercaseHex(computer, count: 64),
              let notificationID = wireIdentifier(fields[PushPayloadKeys.notificationID]),
              notificationID.utf8.count <= 64,
              let stamp = eventAtMs(inPlaintext: plaintext) else { return nil }
        guard kind == PushPayloadKeys.kindConfirmationWaiting else {
            return PushConfirmation(requestRef: reference, computer: computer, notificationID: notificationID,
                                    eventAtMs: stamp, expiresAtMs: nil)
        }
        guard let expiry = roomPostSeq(fields[PushPayloadKeys.confirmationExpiresAtMs]) else { return nil }
        return PushConfirmation(requestRef: reference, computer: computer, notificationID: notificationID,
                                eventAtMs: stamp, expiresAtMs: expiry)
    }

    private static func isLowercaseHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func fields(_ plaintext: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: plaintext) else { return nil }
        return object as? [String: Any]
    }
}

/// The record a sealed payload names.
enum PushSubject: Equatable {
    case ask(String)
    case elicitation(String)
    case review(String)
    /// A room mention: the room and which post in it to open. The post
    /// sequence, not the room alone, names the notification, so one mention
    /// never replaces another and replay is checked per post.
    case room(roomID: String, postSeq: UInt64)
    case notice(UInt64)
    /// All hourly summaries share prefrontal's `notice-summary` collapse id.
    case noticeSummary
    case agentMessage(String, agentID: String)
    case agentMessageRetraction(String, agentID: String)
    /// A waiting confirmation or its withdrawal, by its opaque reference. Its
    /// replay marks are kept apart from asks and cards.
    case confirmation(String)
}

/// An opened waiting-confirmation alert or withdrawal. The reference only
/// lets a tap find the matching request on the live watch; it can't answer,
/// create or unlock anything.
struct PushConfirmation: Equatable, Sendable {
    let requestRef: String
    /// The sending computer's pairing static key, as sealed.
    let computer: String
    /// The sealed collapse id, shared by the alert and its withdrawal.
    let notificationID: String
    let eventAtMs: Int64
    /// The request's original expiry. Nil on a withdrawal, which has none.
    let expiresAtMs: UInt64?

    var isWithdrawal: Bool { expiresAtMs == nil }
}

/// A withdrawal, with the record type it clears. Removal matches only the
/// notification data key of that same type.
enum PushRetraction: Equatable {
    case ask(String)
    case elicitation(String)
    case agentMessage(String, agentID: String, eventAtMs: Int64)
    /// Removes only the delivered alert with this reference and collapse id.
    case confirmation(String, notificationID: String)
}
