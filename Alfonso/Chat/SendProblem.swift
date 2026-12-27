import Foundation
import SubcFed

/// A message refused because its request has more bytes than the computer takes.
struct MessageTooLong: Equatable {
    /// The limit of a Chat Views that doesn't name it: it refuses such a request as invalid and gives the reason only in words.
    private static let olderLimit = 64 * 1_024

    let bytes: Int
    let limit: Int

    init?(_ error: Error, text: String?) {
        guard error.managementCode == "invalid_request" else { return nil }
        if case let .object(detail)? = error.managementDetail {
            guard detail["reason"] == .string("request_too_large"), case let .integer(bytes)? = detail["bytes"],
                  case let .integer(limit)? = detail["maxBytes"], let bytes = Int(exactly: bytes), let limit = Int(exactly: limit),
                  limit > 0, bytes > limit else { return nil }
            self.bytes = bytes
            self.limit = limit
        } else {
            // Quotes, line breaks and the like take more room in the request than in the text.
            guard let text, let sent = try? JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes),
                  sent.count > Self.olderLimit else { return nil }
            bytes = sent.count
            limit = Self.olderLimit
        }
    }

    func sentence(computerName: String?) -> String {
        "This message has \(Self.size(bytes, rounding: .up)), and \(computerName ?? "the computer") takes up to "
            + "\(Self.size(limit, rounding: .down)). Put the text into a file and attach it."
    }

    private static func size(_ bytes: Int, rounding: FloatingPointRoundingRule) -> String {
        let kilobytes = Int((Double(bytes) / 1_024).rounded(rounding))
        guard kilobytes >= 1_024 else { return "\(kilobytes) KB" }
        let megabytes = (Double(bytes) / 1_048_576 * 10).rounded(rounding) / 10
        return "\(megabytes.formatted(.number.locale(Locale(identifier: "en_US")))) MB"
    }
}

/// Why a message this phone sent hasn't reached the agent, worded for the
/// person reading the conversation.
///
/// Decided by error type and daemon code, never by message text, which the
/// transport or the computer may reword. For a refusal, Details can show
/// the daemon refusal code but not the computer's explanation.
struct SendProblem: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// The outbox tries again by itself: nothing reached the computer (the
        /// phone is offline, can't reach the computer, or the computer isn't
        /// ready), or the connection dropped mid-send and the computer
        /// recognises a repeat (`droppedWhileSending`).
        case waiting
        /// The computer answered and refused the message. Sending it unchanged
        /// would be refused again, so it is not retried.
        case refused
        /// Nothing reached the agent's host. Held until the reader sends the
        /// words as a new message, since the old message id is finished.
        case notDelivered
        /// The runner refused the message for now until the outbox stopped
        /// trying (`RunnerRefusalWait`), or something is missing that only a
        /// person can put right (`harnessMissing`, `folderMissing`, `UnusableModel`). It was never
        /// taken, so the reader can send it again under the same message id.
        case triesEnded
        case agentMoving
        case agentMoved
        case waitingForAgentMove
        /// The connection dropped while the message was on its way, so the
        /// computer may already have it, and the computer hasn't shown that it
        /// recognises a repeat. Not sent again by itself, because the agent
        /// could get it twice.
        case uncertain

        var sendsAgainAsNewMessage: Bool {
            self == .notDelivered || isMoveRefusal
        }

        var isMoveRefusal: Bool { self == .agentMoving || self == .agentMoved }
    }

    let kind: Kind
    let title: String
    let explanation: String
    /// The technical wording behind the problem, shown only under Details.
    let detail: String?
    /// When the problem began. A waiting message is marked only once its
    /// problem has lasted `alertDelay`.
    let since: Date

    /// The computer's reason, kept separate from the displayed sentences so
    /// the conversation can identify a host refusal without inspecting its title.
    var reason: String? = nil
    var placementRetry: ChatUpload.PlacementRetry? = nil
    /// Whether a refusal named the time of the next try. Nothing sends the
    /// message sooner, so the card doesn't offer Try now.
    var waitsForNamedTime: Bool? = nil
    /// Set when the message was refused because the chat's program is missing on
    /// its computer or doesn't start: the program's name as chats use it, and
    /// whether the computer has a copy that doesn't start.
    var harness: String? = nil
    var isHarnessBroken: Bool? = nil

    var isHostRefused: Bool { kind == .refused && reason == "host_refused" }
    var isSessionReleased: Bool { kind == .refused && reason == "session_released" }
    var isArchivedMove: Bool { kind == .agentMoved && reason == "archive" }
    var isEndedMoveWait: Bool { kind == .agentMoved && reason == "move_wait_ended" }
    var isHarnessMissing: Bool { kind == .triesEnded && reason == "harness_missing" }
    var isFolderMissing: Bool { kind == .triesEnded && reason == "folder_missing" }
    /// The missing program, if a computer can install it.
    var missingProgram: HarnessProgram? { isHarnessMissing ? harness.flatMap(HarnessProgram.init(chatHarness:)) : nil }
    var isAccountDeleted: Bool { kind == .refused && reason == "account_deleted" }
    var isTakenBack: Bool { kind == .refused && reason == "taken_back" }
    /// Whether the message is certain not to go out until the person does
    /// something about it. A message that may have arrived isn't, and neither
    /// is one that the person took back or whose account they deleted.
    var isStopped: Bool {
        switch kind {
        case .refused: !isTakenBack && !isAccountDeleted
        case .notDelivered, .triesEnded, .agentMoving, .agentMoved: true
        case .waiting, .waitingForAgentMove, .uncertain: false
        }
    }
    var prohibitsResending: Bool { isHostRefused || isSessionReleased || isArchivedMove || isAccountDeleted || isTakenBack }

    /// How long a waiting message goes without getting through before the
    /// conversation marks it. A short drop that the next try fixes is never
    /// shown.
    static let alertDelay: TimeInterval = 6

    /// Daemon codes for a call that was proven not to run and whose cause
    /// passes by itself, such as a module on the computer that is still
    /// starting. Every other code is the computer's answer about the message,
    /// and sending the message unchanged gets the same answer.
    static let passingRefusalCodes: Set<String> = ["fed_target_unavailable"]

    /// Upload refusals that a fresh upload fixes: the staged copy expired,
    /// was lost, or arrived damaged or incomplete.
    static let retryableUploadCodes: Set<String> = [
        "attachment_expired", "attachment_unknown", "attachment_digest_mismatch",
        "attachment_incomplete",
    ]
}

extension SendProblem {
    /// The problem for a send the computer answered, or nil when it took the
    /// message.
    static func forOutcome(_ outcome: EnqueueMessageOutcome, at now: Date, computerName: String? = nil) -> SendProblem? {
        switch outcome {
        case .delivered:
            return nil
        case .notSent:
            return waiting(
                "Waiting for the Fonso",
                "\(computerName ?? "The computer") couldn't pass the message to the Fonso yet. Your phone keeps trying.",
                detail: "The computer replied that the message was not sent (not_sent).",
                since: now)
        case .notAuthorized:
            return runnerRefused(detail: "enqueue_not_authorized", since: now)
        case .notDelivered:
            return notDelivered(since: now)
        case let .hostRefused(cause):
            return hostRefused(cause: cause, since: now)
        case .agentMoving:
            return moving(since: now, agentName: "The Fonso")
        case .agentMoved, .agentHeldElsewhere:
            return moved(since: now, agentName: "The Fonso", to: nil)
        case .agentArchived:
            return moved(since: now, agentName: "The Fonso", to: nil, archived: true)
        case let .terminalFailure(code, _):
            // A reply this phone couldn't read may still have been the computer
            // taking the message, so it is not called a refusal.
            if code == "unreadable_reply" {
                return droppedMidSend(detail: "The computer's reply could not be read.", since: now, computerName: computerName)
            }
            return forRefusalCode(
                code, retryDetail: code, since: now, computerName: computerName)
        }
    }

    /// The problem for a send that failed with `error`.
    ///
    /// `phoneIsOnline` is whether the phone currently has a network at all,
    /// when known: it distinguishes an offline phone from a connection that
    /// can't reach the named computer, which no error type says.
    ///
    /// `triesEnd` is when the outbox stops trying a message that is refused
    /// for now, or nil when it goes on without an end.
    ///
    /// `text` is what the message says, whose length can be why it was refused.
    static func forError(
        _ error: Error, phoneIsOnline: Bool?, at now: Date, computerName: String? = nil,
        route: SessionRoute? = .occipital, modelName: String? = nil, triesEnd: Date? = nil, text: String? = nil
    ) -> SendProblem {
        if FedRelayCloseOutcome.classify(error.unwrappingUndispatched) == .accountDeleted
            || error.managementCode == "account_deleted" {
            return accountDeleted(since: now)
        }
        if error.managementCode == "session_released" {
            if case let .object(fields)? = error.managementDetail,
               case let .integer(deleteAfterMs)? = fields["deleteAfterMs"] {
                return sessionReleased(deleteAfterMs: deleteAfterMs, since: now)
            }
            return sessionReleased(since: now)
        }
        if error.managementCode == "files_too_large" {
            return forRefusalCode(
                "files_too_large", retryDetail: nil, since: now, computerName: computerName,
                fileBudgetDetail: error.managementDetail, modelName: modelName)
        }
        if error.managementCode == "runner_refused", case let .object(fields)? = error.managementDetail,
           case let .string(code)? = fields["runnerCode"], ["harness_not_installed", "harness_broken"].contains(code) {
            var harness: String?
            if case let .string(name)? = fields["harness"] { harness = name }
            if fields["cause"] == .string(switchedOffCause) { return harnessOff(harness, since: now, computerName: computerName) }
            return harnessMissing(harness, broken: code == "harness_broken", since: now, computerName: computerName)
        }
        if error.managementCode == "runner_refused", case let .object(fields)? = error.managementDetail,
           fields["cause"] == .string(folderMissingCause) {
            var path: String?
            if case let .string(folder)? = fields["path"], !folder.isEmpty { path = folder }
            return folderMissing(path, since: now, computerName: computerName)
        }
        if let upload = error.unwrappingUndispatched as? ChatUploadRefusal, upload.isFolderMissing {
            return folderMissing(upload.path, since: now, computerName: computerName)
        }
        let detail = technicalDetail(error)
        if error.managementCode == "runner_refused", case let .object(fields)? = error.managementDetail,
           case let .string(code)? = fields["runnerCode"], fields["class"] != .string("transient") {
            if code == ChatRestoring.code, case let .string(reason)? = fields["cause"] {
                return refused("Couldn't be sent", ChatRestoring(reason: reason).sentence(computerName: computerName),
                               detail: detail, since: now)
            }
            func text(_ key: String) -> String? { if case let .string(value)? = fields[key] { value } else { nil } }
            if SpendingChanged.isTheReason(runnerCode: code, cause: text("cause")) {
                return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title, explanation: SpendingChanged.unsent, detail: detail,
                                   since: now)
            }
            if let model = UnusableModel(runnerCode: code, provider: text("provider"), model: text("model")) {
                return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title,
                                   explanation: model.sentence(computerName: computerName), detail: detail, since: now)
            }
            if code == ChatLoadProblem.notBackedUpCode {
                return refused("Couldn't be sent", ChatLoadProblem.notBackedUp.sentence(computerName: computerName),
                               detail: detail, since: now)
            }
        }
        if let refusal = error.transientRunnerRefusal(on: route) {
            return refusedForNow(refusal, triesEnd: triesEnd, since: now, computerName: computerName, detail: detail)
        }
        let inner = error.unwrappingUndispatched
        if error.managementCode == "too_many_files" {
            return refused(
                "Too many files",
                error.attachmentCountRefusal?.message
                    ?? "This message has too many photos or files for this model. Remove some and send it again.",
                detail: "too_many_files", since: now)
        }
        if let upload = inner as? AttachmentUploadError {
            return forUpload(upload, detail: detail, since: now, computerName: computerName)
        }
        if inner is UploadWriteInterruption {
            return uploadInterrupted(detail: detail, since: now)
        }
        // A dial held back for the computer's handshake limit ends by itself
        // within seconds.
        if inner is HandshakePacingError {
            return waiting(
                "Reconnecting",
                "Your phone is reconnecting to \(computerName ?? "the computer"). The message sends in a few seconds.",
                detail: detail, since: now)
        }
        if let size = MessageTooLong(error, text: text) {
            return refused("Too long", size.sentence(computerName: computerName), detail: error.managementCode, since: now)
        }
        if let code = error.managementCode {
            if passingRefusalCodes.contains(code) || (inner as? ChatUploadRefusal)?.waitingForPlacementProvider == true {
                return computerNotReady(detail: detail, since: now, computerName: computerName)
            }
            let transientRunner = if code == "runner_refused", case let .object(fields)? = error.managementDetail {
                fields["class"] == .string("transient")
            } else {
                false
            }
            if (code != "runner_refused" || transientRunner), ManagementCallError.isPermanentRefusal(error) {
                return refused(
                    "Couldn't be sent",
                    "\(computerName ?? "The computer") doesn't allow this phone to send messages to this Fonso.",
                    detail: code, since: now)
            }
            return forRefusalCode(code, retryDetail: detail, since: now, computerName: computerName,
                                  transientRunner: transientRunner, uploadRefusal: inner as? ChatUploadRefusal)
        }
        switch SendFailureDisposition(error) {
        case .notEnqueued:
            if let failure = inner as? FedFailure {
                switch failure {
                case .fedBodyTooLarge:
                    return refused(
                        "Message too large",
                        "This message is too large to send. Shorten it or remove an attachment.",
                        detail: detail, since: now)
                case .catalogTargetUnavailable:
                    // The computer's list of what this phone may call doesn't
                    // include sending messages.
                    return notAuthorized(detail: detail, since: now, computerName: computerName)
                case .admissionQueueFull, .admissionQueueTimedOut, .mutationNotSent:
                    return computerNotReady(detail: detail, since: now, computerName: computerName)
                default:
                    break
                }
            }
            if phoneIsOnline == false {
                return waiting(
                    "No internet connection",
                    "Your phone is offline. The message sends when you're back online.",
                    detail: detail, since: now)
            }
            return waiting(
                "Can't reach \(computerName ?? "the computer")",
                "Your phone can't connect to \(computerName ?? "the computer") right now. It keeps trying, and "
                    + "the message sends when it gets through.",
                detail: detail, since: now)
        case .unknown:
            return droppedMidSend(detail: detail, since: now, computerName: computerName)
        }
    }

    static func accountDeleted(since: Date) -> SendProblem {
        SendProblem(kind: .refused, title: "Couldn't be sent",
                    explanation: "This account was deleted.", detail: "account_deleted",
                    since: since, reason: "account_deleted")
    }

    /// For a message the person wanted to edit while it waited, when the app
    /// closed before its words were back in the message field.
    static func takenBack(since: Date) -> SendProblem {
        SendProblem(kind: .refused, title: "Taken back",
                    explanation: "The Fonso didn't get this message. Edit puts it back in the message field.", detail: nil,
                    since: since, reason: "taken_back")
    }

    /// For a dropped send the outbox can repeat on the same route within the
    /// resend window. Chat Views returns the first receipt for the same id.
    static func droppedWhileSending(detail: String?, since now: Date) -> SendProblem {
        waiting(
            "Connection dropped",
            "The connection dropped while this message was sending. Your phone keeps trying, "
                + "and the Fonso won't get it twice.",
            detail: detail, since: now)
    }

    /// For a message queued for a computer this phone is no longer paired
    /// with. No try can reach that computer, so the message is held: Edit puts
    /// it back in the composer, from where it goes to the computer running the
    /// agent now.
    static func computerNotPaired(since now: Date) -> SendProblem {
        refused(
            "Computer no longer paired",
            "This message was for a computer that isn't paired with this phone anymore. "
                + "Edit it to send it again, or delete it.",
            detail: "Its computer isn't in this phone's paired computers.", since: now)
    }

    /// For a message whose try was cut off when the app closed: the try may
    /// have reached the computer before it stopped.
    static func interruptedByClosing(since now: Date, computerName: String? = nil) -> SendProblem {
        SendProblem(
            kind: .uncertain,
            title: "May not have arrived",
            explanation: "The app closed while this message was sending, so \(computerName ?? "the computer") may "
                + "already have it. It disappears from here when \(computerName ?? "the computer") shows it arrived.",
            detail: "The app stopped during a send.",
            since: now)
    }

    /// For a share the share sheet sent through its own session without
    /// getting an answer that settles it: the computer may already have it.
    /// It can't be sent again, because this phone's other session couldn't
    /// tell a repeat from a new message, so the reader edits it into a new
    /// message or deletes it.
    static func shareMayHaveArrived(since now: Date, computerName: String? = nil) -> SendProblem {
        SendProblem(
            kind: .uncertain,
            title: "May have arrived",
            explanation: "The share sheet couldn't confirm this message reached \(computerName ?? "the computer"), so "
                + "\(computerName ?? "the computer") may already have it. It disappears from here when \(computerName ?? "the computer") "
                + "shows it arrived. To send it anyway, edit it to send it as a new message.",
            detail: "The share sheet's share session ended without an answer that settles this share.",
            since: now)
    }

    // MARK: Cases

    private static func sessionReleased(deleteAfterMs: UInt64? = nil, since: Date) -> SendProblem {
        let explanation: String
        if let deleteAfterMs, deleteAfterMs > 0 {
            let end = Date(timeIntervalSince1970: Double(deleteAfterMs) / 1000)
            explanation = "This chat is ending. It takes no new messages and is deleted at \(accountTime(end, now: since))."
        } else {
            explanation = "This chat is ending. It takes no new messages."
        }
        return SendProblem(kind: .refused, title: "Couldn't be sent", explanation: explanation,
                           detail: nil, since: since, reason: "session_released")
    }

    static func hostRefused(cause: String?, since: Date) -> SendProblem {
        let explanation: String
        switch cause {
        case "attachment_unreadable": explanation = "The Fonso's host can't read a file in this message."
        case "host_configuration_invalid": explanation = "The Fonso's host isn't set up correctly."
        case "host_version_unsupported": explanation = "The Fonso's host runs a version that isn't supported."
        case "host_policy_refused": explanation = "A policy on the Fonso's host doesn't allow this message."
        default: explanation = ""
        }
        return SendProblem(kind: .refused, title: "Couldn't be sent", explanation: explanation,
                           detail: nil, since: since, reason: "host_refused")
    }

    /// The program that runs this chat isn't on its computer, or its only copy
    /// doesn't work. Nothing was recorded, so the same message goes through
    /// once somebody has installed the program there. An older Chat Views
    /// doesn't name the program.
    private static func harnessMissing(_ harness: String?, broken: Bool, since: Date, computerName: String?) -> SendProblem {
        let program = harness.flatMap(HarnessMoveWords.Harness.init(rawValue:))?.title ?? "its program"
        let computer = computerName ?? "the computer"
        let explanation = broken
            ? "The copy of \(program) on \(computer) doesn't work. Install it again there, then send again."
            : "This chat needs \(program), and \(computer) doesn't have it. Install it there, then send again."
        return SendProblem(
            kind: .triesEnded,
            title: "\(program.prefix(1).uppercased())\(program.dropFirst()) \(broken ? "doesn't start" : "isn't installed")",
            explanation: "\(explanation) Your message stays here.", detail: nil, since: since, reason: "harness_missing",
            harness: harness, isHarnessBroken: broken)
    }

    static let switchedOffCause = "switched_off"

    /// How a message gets to a chat whose program, if it's named, somebody switched off.
    static func programOff(_ program: String?, computerName: String?) -> String {
        "This chat needs \(program ?? "its program"), and it's switched off on \(computerName ?? "the computer"). "
            + "Switch it on in Alfonso there, in the settings under Third-Party Harnesses, then send again."
    }

    /// The person switched the program off, so installing it again wouldn't help and isn't offered.
    private static func harnessOff(_ harness: String?, since: Date, computerName: String?) -> SendProblem {
        let program = harness.flatMap(HarnessMoveWords.Harness.init(rawValue:))?.title
        return SendProblem(
            kind: .triesEnded, title: "\(program ?? "Its program") is switched off",
            explanation: programOff(program, computerName: computerName) + " Your message stays here.",
            detail: nil, since: since, reason: "harness_off")
    }

    /// The runner's name for a chat whose folder isn't there.
    static let folderMissingCause = "workdir_missing"

    static func folderMissing(_ path: String?, since: Date, computerName: String?) -> SendProblem {
        let computer = computerName ?? "the computer"
        return SendProblem(
            kind: .triesEnded, title: "The chat's folder is gone",
            explanation: "This chat works in \(path.flatMap { PushPayloadReader.displayText($0, limit: 300) } ?? "a folder") on \(computer), and that folder isn't there any more. "
                + "Put it back, then send again. Your message stays here.",
            detail: nil, since: since, reason: "folder_missing")
    }

    static func notDelivered(since: Date, agentName: String = "the Fonso") -> SendProblem {
        SendProblem(kind: .notDelivered, title: "Didn't reach \(agentName)",
            explanation: "The message didn't reach \(agentName). Nothing ran. Send again sends the same words as a new message.",
            detail: nil, since: since)
    }

    func namingAgent(_ agentName: String, movedTo computerName: String? = nil, move: AgentComputerMove? = nil) -> SendProblem {
        switch kind {
        case .notDelivered: return .notDelivered(since: since, agentName: agentName)
        case .triesEnded where !isHarnessMissing && !isFolderMissing:
            return SendProblem(kind: kind, title: Self.notDelivered(since: since, agentName: agentName).title,
                               explanation: explanation, detail: detail, since: since)
        case .agentMoving: return .moving(since: since, agentName: agentName)
        case .agentMoved:
            if isEndedMoveWait { return .endedMoveWait(since: since, agentName: agentName) }
            return .moved(since: since, agentName: agentName, to: computerName, archived: isArchivedMove)
        case .waitingForAgentMove: return .waitingForMove(since: since, agentName: agentName, move: move)
        default: return self
        }
    }

    private static func moving(since: Date, agentName: String) -> SendProblem {
        SendProblem(kind: .agentMoving, title: "Couldn't be sent",
            explanation: "\(agentName) is moving to another computer. Send it again once the move finishes.",
            detail: nil, since: since)
    }

    static func waitingForMove(since: Date, agentName: String = "The Fonso", move: AgentComputerMove? = nil) -> SendProblem {
        let title = move.flatMap { $0.waits ? FonsoMoveWords.state($0) : nil } ?? "Waiting for the Fonso"
        let what = move.map { FonsoMoveWords.sentence($0, of: agentName) } ?? "\(agentName) is moving."
        return SendProblem(kind: .waitingForAgentMove, title: title,
             explanation: "\(what) Your message goes out once the move is done.",
             detail: nil, since: since)
    }

    static func endedMoveWait(since: Date, agentName: String = "The Fonso") -> SendProblem {
        SendProblem(kind: .agentMoved, title: "Couldn't be sent",
              explanation: "\(agentName) moved to another computer.",
              detail: nil, since: since, reason: "move_wait_ended")
    }

    private static func moved(since: Date, agentName: String, to computerName: String?, archived: Bool = false) -> SendProblem {
        SendProblem(kind: .agentMoved, title: "Couldn't be sent",
             explanation: archived ? "\(agentName) is archived." : "\(agentName) moved to \(computerName ?? "another computer").",
             detail: nil, since: since, reason: archived ? "archive" : nil)
    }

    private static func forUpload(
        _ upload: AttachmentUploadError, detail: String?, since now: Date, computerName: String?
    ) -> SendProblem {
        switch upload {
        case .expired, .incomplete:
            return uploadInterrupted(detail: detail, since: now)
        case let .rejected(code) where retryableUploadCodes.contains(code):
            return uploadInterrupted(detail: detail, since: now)
        case .tooLarge:
            return refused(
                "File too large", upload.errorDescription ?? "An attachment is too large.",
                detail: detail, since: now)
        case let .rejected(code):
            return refused(
                "Attachment not accepted",
                upload.errorDescription(computerName: computerName) ?? "\(computerName ?? "The computer") refused an attachment.",
                detail: code, since: now)
        }
    }

    private static func forRefusalCode(
        _ code: String, retryDetail: String?, since now: Date, computerName: String?, transientRunner: Bool = false,
        fileBudgetDetail: FedJSONValue? = nil, modelName: String? = nil, uploadRefusal: ChatUploadRefusal? = nil
    ) -> SendProblem {
        if ChatUploadRefusal.retryableCodes.contains(code) {
            return uploadInterrupted(detail: retryDetail, since: now)
        }
        switch code {
        case "files_too_large":
            let budget: AttachmentFileBudgetRefusal? = if case let .object(fields)? = fileBudgetDetail,
                case let .integer(limit)? = fields["filesBytes"], case let .integer(total)? = fields["bytes"],
                let filesBytes = Int64(exactly: limit), let bytes = Int64(exactly: total) {
                AttachmentFileBudgetRefusal(filesBytes: filesBytes, bytes: bytes)
            } else {
                nil
            }
            return refused(
                "Files too large",
                budget?.message(modelName: modelName) ?? "\(computerName ?? "The computer") refused this message.",
                detail: code, since: now)
        case "upload_too_large", "disk_floor", "destination_unsafe", "upload_not_yours":
            let refusal = uploadRefusal ?? ChatUploadRefusal(code: code)
            return SendProblem(
                kind: .refused, title: code == "upload_too_large" ? "File too large" : "Upload not accepted",
                explanation: refusal.errorDescription(computerName: computerName)
                    ?? "\(computerName ?? "The computer") refused this upload.",
                detail: code, since: now, placementRetry: refusal.placementRetry)
        case "not_authorized", "enqueue_not_authorized":
            return runnerRefused(detail: code, since: now)
        case "carrier_op_not_permitted":
            return notAuthorized(detail: code, since: now, computerName: computerName)
        case "invalid_request":
            return refused(
                "Couldn't be sent",
                "\(computerName ?? "The computer") couldn't accept this message's words or attachments.",
                detail: code, since: now)
        case let attachment where attachment.hasPrefix("attachment_"):
            return forUpload(.rejected(attachment), detail: retryDetail, since: now, computerName: computerName)
        case "client_message_id_conflict":
            // The computer already holds a different message under this one's
            // id. Editing sends it as a new message, under a new id.
            return refused(
                "Couldn't be sent",
                "\(computerName ?? "The computer") refused this message because it matches an earlier one with "
                    + "different words or attachments. Edit it to send it as a new message.",
                detail: code, since: now)
        case "runner_refused" where !transientRunner:
            return runnerRefused(detail: code, since: now)
        default:
            return refused(
                "Couldn't be sent", "\(computerName ?? "The computer") refused this message.",
                detail: code, since: now)
        }
    }

    /// Occipital decides whether this app may send before it reads the
    /// session, so an authorization refusal that reaches the session is the
    /// session's plan or its runner turning the message away, not this phone.
    private static func runnerRefused(detail: String?, since now: Date) -> SendProblem {
        refused("Couldn't be sent", "This Fonso's runner refused the message.", detail: detail, since: now)
    }

    /// The computer doesn't admit this phone's sends: its catalog for this
    /// phone lacks the send, or it refused the carrier operation.
    private static func notAuthorized(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        refused(
            "Couldn't be sent",
            "\(computerName ?? "The computer") isn't set up to take messages from this phone.",
            detail: detail, since: now)
    }

    /// The same problem dated from another time, for one that lasts over
    /// several tries or holds back a later message.
    func dated(_ since: Date) -> SendProblem {
        SendProblem(kind: kind, title: title, explanation: explanation, detail: detail, since: since,
                    reason: reason, placementRetry: placementRetry, waitsForNamedTime: waitsForNamedTime)
    }

    private static func refusedForNow(
        _ refusal: RunnerRefusal, triesEnd: Date?, since now: Date, computerName: String?, detail: String?
    ) -> SendProblem {
        // Show the outbox's next attempt, not the account's reset or the time the card opens.
        let retryAt = refusal.retryAt(after: now)
        var problem = computerNotReady(detail: detail, since: now, computerName: computerName)
        if refusal.waitsWithoutEnd, let known = refusal.waitsFor(computerName: computerName) {
            problem = waiting(known.title, known.reason, detail: detail, since: now)
        } else if let triesEnd {
            let until = accountTime(triesEnd, now: now)
            let keepsTrying = "The app keeps trying to send this message until \(until)."
            if let known = refusal.waitsFor(computerName: computerName) {
                problem = waiting(known.title, "\(known.reason) \(keepsTrying)", detail: detail, since: now)
            } else if refusal.namedWait != nil, retryAt < triesEnd {
                if let code = refusal.accountCode {
                    problem = accountWait(code: code, retryAt: retryAt, since: now, detail: detail)
                }
            } else if let code = refusal.accountCode {
                let explanation = switch code {
                case "account_limit_exhausted": "The Fonso's account is at its usage limit. \(keepsTrying)"
                case "concurrency_full": "The Fonso's account is busy with other replies. \(keepsTrying)"
                default: "No account can take this message yet. The app keeps trying to send it until \(until)."
                }
                problem = waiting("Waiting for an account", explanation, detail: detail, since: now)
            } else {
                problem = waiting(problem.title,
                    "A service on \(computerName ?? "the computer") is starting or busy. \(keepsTrying)",
                    detail: detail, since: now)
            }
        } else if let code = refusal.accountCode {
            problem = accountWait(code: code, retryAt: retryAt, since: now, detail: detail)
        }
        problem.waitsForNamedTime = refusal.namedWait == nil ? nil : true
        return problem
    }

    /// For a message the outbox stopped trying, with the reason the last
    /// refusal gave.
    static func triesEnded(_ wait: RunnerRefusalWait, since now: Date, computerName: String?) -> SendProblem {
        let reason: String
        switch wait.runnerCode {
        case "account_limit_exhausted": reason = "The Fonso's account is at its usage limit."
        case "concurrency_full": reason = "The Fonso's account was busy with other replies."
        case "account_selection_refused": reason = "No account could take this message."
        default:
            let modelList = wait.runnerCode == ModelListProblem.code ? ModelListProblem(cause: wait.cause) : nil
            reason = modelList?.unsent(computerName: computerName)
                ?? "A service on \(computerName ?? "the computer") was starting or busy."
        }
        return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title, explanation: reason,
                           detail: wait.runnerCode, since: now)
    }

    static func accountTime(_ date: Date, now: Date = Date(),
                            calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.timeStyle = .short
        if !calendar.isDate(date, inSameDayAs: now) { formatter.dateStyle = .medium }
        return formatter.string(from: date)
    }

    /// iOS lets no app send while it's closed, so the time alone would promise
    /// too much. "This chat" and not "Alfonso", because what a computer
    /// accepted and gave back later is watched only by its open chat.
    static func accountWait(code: String, retryAt: Date, since: Date, detail: String? = nil) -> SendProblem {
        let reason = switch code {
        case "account_limit_exhausted": "The Fonso's account is at its usage limit."
        case "concurrency_full": "The Fonso's account is busy with other replies."
        default: "No account is free yet."
        }
        let explanation = "\(reason) This message goes out at \(accountTime(retryAt, now: since)) if this chat is open then, or when you open it later."
        return waiting("Waiting for an account", explanation, detail: detail, since: since)
    }

    static func computerNotReady(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        waiting(
            "\(computerName ?? "The computer") isn't ready",
            "A service on \(computerName ?? "the computer") is starting or busy. The message sends when it's ready.",
            detail: detail, since: now)
    }

    private static func uploadInterrupted(detail: String?, since now: Date) -> SendProblem {
        waiting(
            "Upload interrupted",
            "Part of an attachment didn't arrive. Your phone sends it again.",
            detail: detail, since: now)
    }

    private static func droppedMidSend(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        SendProblem(
            kind: .uncertain,
            title: "May not have arrived",
            explanation: "The connection dropped while this message was sending, so \(computerName ?? "the computer") "
                + "may already have it. It disappears from here when \(computerName ?? "the computer") "
                + "shows it arrived.",
            detail: detail, since: now)
    }

    private static func waiting(
        _ title: String, _ explanation: String, detail: String?, since now: Date
    ) -> SendProblem {
        SendProblem(kind: .waiting, title: title, explanation: explanation, detail: detail, since: now)
    }

    private static func refused(
        _ title: String, _ explanation: String, detail: String?, since now: Date
    ) -> SendProblem {
        SendProblem(kind: .refused, title: title, explanation: explanation, detail: detail, since: now)
    }

    // MARK: Detail

    /// A refusal's code, or the transport's original wording for other failures.
    private static func technicalDetail(_ error: Error) -> String {
        if error.managementCode != nil { return shortError(error) }
        return FedManagementClient.reasonSentence(error.unwrappingUndispatched)
    }
}
