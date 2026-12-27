import Foundation

// The words that the phone itself puts on a notification. The notification extension compiles this file too, so its
// target lists the catalog of these sentences.

extension PushPayloadKeys {
    /// The only text a waiting-confirmation alert ever shows, even after it
    /// opens: no computer name, action, summary or request detail. The
    /// computer and the action are named inside the app, on the confirmation
    /// sheet the live watch opens.
    static let confirmationWaitingText = String(localized: .Push.pushConfirmationWaiting)
}

extension PushNoticeSummary {
    var notificationBody: String {
        let names = senderNames.compactMap { PushPayloadReader.displayText($0, limit: 64) }
        let count = Int(clamping: self.count)
        switch names.count {
        case 0: return String(localized: .Push.pushNotices(count: count))
        case 1: return String(localized: .Push.pushNoticesFrom(count: count, name: names[0]))
        case 2: return String(localized: .Push.pushNoticesFromTwo(count: count, first: names[0], second: names[1]))
        // Sender names may have been cut to fit the encrypted push; never imply a longer
        // list names every sender, even when only three names were retained.
        default: return String(localized: .Push.pushNoticesFromMore(count: count, first: names[0], second: names[1]))
        }
    }
}

extension PushFormSummary {
    /// The notification's body, or nil when the title is empty once cleaned,
    /// which leaves the sender's own body in place.
    var body: String? {
        guard let shown = PushPayloadReader.displayText(title, limit: Self.titleLimit) else { return nil }
        let count = round > 1
            ? String(localized: .Push.pushFormNewQuestions(count: questionCount))
            : String(localized: .Push.pushFormQuestions(count: questionCount))
        return "\(shown) · \(count)"
    }
}

extension PushReviewReply {
    var notificationBody: String? {
        guard repliedNotes > 0, let name = PushPayloadReader.displayText(fileName, limit: 150) else { return nil }
        return repliedNotes == 1
            ? String(localized: .Push.pushNoteAnswered(file: name))
            : String(localized: .Push.pushNotesAnswered(count: repliedNotes, file: name))
    }
}

extension PushRoomMention {
    /// The agent and the room, such as "Host in Release planning". Both
    /// halves are cleaned for one line before display; a missing or unusable
    /// half keeps the sender's title.
    var notificationTitle: String? {
        guard let agent = agentName.flatMap({ PushPayloadReader.displayText($0, limit: 64) }),
              let room = roomTitle.flatMap({ PushPayloadReader.displayText($0, limit: 64) })
        else { return nil }
        return String(localized: .Push.pushAgentInRoom(agent: agent, room: room))
    }
}

extension PushPayloadReader {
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
        return String(localized: .Push.pushAnswerOn(question: shownQuestion, excerpt: excerpt))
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
        // A settings change never shows its subject or any plan detail on the
        // lock screen; the card itself shows the change once opened.
        if kind == "config_plan" { return String(localized: .Push.pushSettingsChange) }
        if kind == "sandbox_escape" {
            // Use only sealed attribution, never the card subject or command details.
            let name = agentName(inPlaintext: plaintext).flatMap {
                displayText($0.split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: 64)
            }
            if let marker = fields[PushPayloadKeys.viaWorker] as? NSNumber,
               CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue {
                return name.map { String(localized: .Push.pushSandboxWorkerOf(name: $0)) }
                    ?? String(localized: .Push.pushSandboxAWorker)
            }
            return name.map { String(localized: .Push.pushSandbox(name: $0)) }
                ?? String(localized: .Push.pushSandboxAFonso)
        }
        switch kind {
        case "secret_use": heading = String(localized: .Push.pushSecretUse)
        case "flow_install": heading = String(localized: .Push.pushFlowInstall)
        case "consent": heading = String(localized: .Push.pushConsent)
        case "rich_ui": heading = String(localized: .Push.pushView)
        default: heading = String(localized: .Push.approvalNeeded)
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
}
