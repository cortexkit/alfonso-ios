import Foundation
import SignedKit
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
        String(localized: .Chat.stopTooLongText(
            size: Self.size(bytes, rounding: .up), computer: computerName, limit: Self.size(limit, rounding: .down)))
    }

    private static func size(_ bytes: Int, rounding: FloatingPointRoundingRule) -> String {
        let kilobytes = Int((Double(bytes) / 1_024).rounded(rounding))
        guard kilobytes >= 1_024 else { return String(localized: .Chat.sizeKb(count: String(kilobytes))) }
        let megabytes = (Double(bytes) / 1_048_576 * 10).rounded(rounding) / 10
        return String(localized: .Chat.sizeMb(count: megabytes.formatted(.number.locale(SentenceValues().numbers))))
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
    /// The app's own words. They stand on the card unless ``told`` has a reason that can be read (``worded(on:now:languages:)``).
    private(set) var explanation: String
    /// The technical wording behind the problem, shown only under Details.
    private(set) var detail: String?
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
    /// The computer's own reason, where it can say more than ``explanation``. It's kept with the message, not yet in words. A message
    /// from an older version of the app has none.
    var told: Told? = nil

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
                String(localized: .Chat.postWaitingFonso),
                String(localized: .Chat.postNotPassed(computer: computerName)),
                detail: String(localized: .Chat.detailNotSent),
                since: now)
        case .notAuthorized:
            return runnerRefused(detail: "enqueue_not_authorized", since: now)
        case .notDelivered:
            return notDelivered(since: now)
        case let .hostRefused(cause, told):
            return hostRefused(cause: cause, since: now).refused(because: told)
        case .agentMoving:
            return moving(since: now)
        case .agentMoved, .agentHeldElsewhere:
            return moved(since: now)
        case .agentArchived:
            return moved(since: now, archived: true)
        case let .terminalFailure(code, _, told):
            // A reply this phone couldn't read may still have been the computer
            // taking the message, so it is not called a refusal.
            if code == "unreadable_reply" {
                return droppedMidSend(detail: String(localized: .Chat.detailUnreadable), since: now, computerName: computerName)
            }
            return forRefusalCode(
                code, retryDetail: code, since: now, computerName: computerName, told: told)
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
        let told = RefusalReason(error, from: ChatRouting.readerModule)
        if error.managementCode == "files_too_large" {
            return forRefusalCode(
                "files_too_large", retryDetail: nil, since: now, computerName: computerName,
                fileBudgetDetail: error.managementDetail, modelName: modelName, told: told)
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
                return refused(String(localized: .Chat.stopTitle), ChatRestoring(reason: reason).sentence(computerName: computerName),
                               detail: detail, since: now).refused(because: told)
            }
            func text(_ key: String) -> String? { if case let .string(value)? = fields[key] { value } else { nil } }
            if SpendingChanged.isTheReason(runnerCode: code, cause: text("cause")) {
                return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title, explanation: SpendingChanged.unsent, detail: detail,
                                   since: now)
            }
            if code == MessageNotChecked.runnerCode {
                return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title, explanation: MessageNotChecked.unsent, detail: detail,
                                   since: now)
            }
            if let model = UnusableModel(runnerCode: code, provider: text("provider"), model: text("model")) {
                return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title,
                                   explanation: model.sentence(computerName: computerName), detail: detail, since: now)
            }
            if code == ChatLoadProblem.notBackedUpCode {
                return refused(String(localized: .Chat.stopTitle), ChatLoadProblem.notBackedUp.sentence(computerName: computerName),
                               detail: detail, since: now).refused(because: told)
            }
        }
        if let refusal = error.transientRunnerRefusal(on: route) {
            return refusedForNow(refusal, triesEnd: triesEnd, since: now, computerName: computerName, detail: detail)
        }
        let inner = error.unwrappingUndispatched
        if error.managementCode == "too_many_files" {
            return refused(
                String(localized: .Chat.stopTooManyFiles),
                error.attachmentCountRefusal?.message
                    ?? String(localized: .Chat.stopTooManyFilesText),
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
                String(localized: .Chat.postReconnecting),
                String(localized: .Chat.postReconnectingText(computer: computerName)),
                detail: detail, since: now)
        }
        if let size = MessageTooLong(error, text: text) {
            return refused(String(localized: .Chat.stopTooLongTitle), size.sentence(computerName: computerName), detail: error.managementCode, since: now)
        }
        if let code = error.managementCode {
            if passingRefusalCodes.contains(code) || (inner as? ChatUploadRefusal)?.waitingForPlacementProvider == true {
                if (inner as? ManagementCallError)?.computerIsComingBack == true {
                    return waiting(String(localized: .Chat.postComingBack(computer: computerName)), String(localized: .Chat.postComingBackText),
                                   detail: detail, since: now)
                }
                return computerNotReady(detail: detail, since: now, computerName: computerName).waits(because: told, .whenReady)
            }
            let transientRunner = if code == "runner_refused", case let .object(fields)? = error.managementDetail {
                fields["class"] == .string("transient")
            } else {
                false
            }
            if (code != "runner_refused" || transientRunner), ManagementCallError.isPermanentRefusal(error) {
                return refused(
                    String(localized: .Chat.stopTitle),
                    String(localized: .Chat.stopNotAllowed(computer: computerName)),
                    detail: code, since: now).refused(because: told)
            }
            return forRefusalCode(code, retryDetail: detail, since: now, computerName: computerName,
                                  transientRunner: transientRunner, uploadRefusal: inner as? ChatUploadRefusal, told: told)
        }
        switch SendFailureDisposition(error) {
        case .notEnqueued:
            if let failure = inner as? FedFailure {
                switch failure {
                case .fedBodyTooLarge:
                    return refused(
                        String(localized: .Chat.stopTooLarge),
                        String(localized: .Chat.stopTooLargeText),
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
                    String(localized: .Chat.postOffline),
                    String(localized: .Chat.postOfflineText),
                    detail: detail, since: now)
            }
            return waiting(
                String(localized: .Chat.cantReach(computer: computerName)),
                String(localized: .Chat.postCantReachText(computer: computerName)),
                detail: detail, since: now)
        case .unknown:
            return droppedMidSend(detail: detail, since: now, computerName: computerName)
        }
    }

    static func accountDeleted(since: Date) -> SendProblem {
        SendProblem(kind: .refused, title: String(localized: .Chat.stopTitle),
                    explanation: String(localized: .Chat.refusalDeleted), detail: "account_deleted",
                    since: since, reason: "account_deleted")
    }

    /// For a message the person wanted to edit while it waited, when the app
    /// closed before its words were back in the message field.
    static func takenBack(since: Date) -> SendProblem {
        SendProblem(kind: .refused, title: String(localized: .Chat.stopTakenBackTitle),
                    explanation: String(localized: .Chat.stopTakenBackEdit), detail: nil,
                    since: since, reason: "taken_back")
    }

    /// For a dropped send the outbox can repeat on the same route within the
    /// resend window. Chat Views returns the first receipt for the same id.
    static func droppedWhileSending(detail: String?, since now: Date) -> SendProblem {
        waiting(
            String(localized: .Chat.postDropped),
            String(localized: .Chat.postDroppedText),
            detail: detail, since: now)
    }

    /// For a message queued for a computer this phone is no longer paired
    /// with. No try can reach that computer, so the message is held: Edit puts
    /// it back in the composer, from where it goes to the computer running the
    /// agent now.
    static func computerNotPaired(since now: Date) -> SendProblem {
        refused(
            String(localized: .Chat.stopNotPaired),
            String(localized: .Chat.stopNotPairedText),
            detail: String(localized: .Chat.detailNotPaired), since: now)
    }

    /// For a message whose try was cut off when the app closed: the try may
    /// have reached the computer before it stopped.
    static func interruptedByClosing(since now: Date, computerName: String? = nil) -> SendProblem {
        let words: LocalizedStringResource = computerName.map { .Chat.stopClosedText(computer: $0, again: $0) }
            ?? .Chat.stopClosedTextTheComputer
        return SendProblem(
            kind: .uncertain,
            title: String(localized: .Chat.stopMaybe),
            explanation: String(localized: words),
            detail: String(localized: .Chat.detailAppStopped),
            since: now)
    }

    /// For a share the share sheet sent through its own session without
    /// getting an answer that settles it: the computer may already have it.
    /// It can't be sent again, because this phone's other session couldn't
    /// tell a repeat from a new message, so the reader edits it into a new
    /// message or deletes it.
    static func shareMayHaveArrived(since now: Date, computerName: String? = nil) -> SendProblem {
        let words: LocalizedStringResource = computerName.map { .Chat.stopShareText(computer: $0, again: $0, still: $0) }
            ?? .Chat.stopShareTextTheComputer
        return SendProblem(
            kind: .uncertain,
            title: String(localized: .Chat.stopShareMaybe),
            explanation: String(localized: words),
            detail: String(localized: .Chat.detailShareEnded),
            since: now)
    }

    // MARK: Cases

    private static func sessionReleased(deleteAfterMs: UInt64? = nil, since: Date) -> SendProblem {
        let explanation: String
        if let deleteAfterMs, deleteAfterMs > 0 {
            let end = Date(timeIntervalSince1970: Double(deleteAfterMs) / 1000)
            explanation = String(localized: .Chat.stopReleasedAt(time: accountTime(end, now: since)))
        } else {
            explanation = String(localized: .Chat.stopReleased)
        }
        return SendProblem(kind: .refused, title: String(localized: .Chat.stopTitle), explanation: explanation,
                           detail: nil, since: since, reason: "session_released")
    }

    static func hostRefused(cause: String?, since: Date) -> SendProblem {
        let explanation: String
        switch cause {
        case "attachment_unreadable": explanation = String(localized: .Chat.stopHostFile)
        case "host_configuration_invalid": explanation = String(localized: .Chat.stopHostSetup)
        case "host_version_unsupported": explanation = String(localized: .Chat.stopHostVersion)
        case "host_policy_refused": explanation = String(localized: .Chat.stopHostPolicy)
        default: explanation = ""
        }
        return SendProblem(kind: .refused, title: String(localized: .Chat.stopTitle), explanation: explanation,
                           detail: nil, since: since, reason: "host_refused")
    }

    /// The program that runs this chat isn't on its computer, or its only copy
    /// doesn't work. Nothing was recorded, so the same message goes through
    /// once somebody has installed the program there. An older Chat Views
    /// doesn't name the program.
    private static func harnessMissing(_ harness: String?, broken: Bool, since: Date, computerName: String?) -> SendProblem {
        let program = harness.flatMap(HarnessMoveWords.Harness.init(rawValue:))?.title
        let title: LocalizedStringResource
        let explanation: LocalizedStringResource
        if broken {
            title = .Chat.stopProgramStartsNot(program: program)
            explanation = program.map { .Chat.stopProgramReinstall(program: $0, computer: computerName) }
                ?? .Chat.stopProgramReinstallUnnamed(computer: computerName)
        } else {
            title = .Chat.stopProgramNotInstalled(program: program)
            explanation = program.map { .Chat.stopProgramInstall(program: $0, computer: computerName) }
                ?? .Chat.stopProgramInstallUnnamed(computer: computerName)
        }
        return SendProblem(
            kind: .triesEnded, title: String(localized: title),
            explanation: "\(String(localized: explanation)) \(String(localized: .Chat.stopStaysHere))",
            detail: nil, since: since, reason: "harness_missing",
            harness: harness, isHarnessBroken: broken)
    }

    static let switchedOffCause = "switched_off"

    /// How a message gets to a chat whose program, if it's named, somebody switched off.
    static func programOff(_ program: String?, computerName: String?) -> String {
        let words: LocalizedStringResource = program.map { .Chat.stopProgramOff(program: $0, computer: computerName) }
            ?? .Chat.stopProgramOffUnnamed(computer: computerName)
        return String(localized: words)
    }

    /// The person switched the program off, so installing it again wouldn't help and isn't offered.
    private static func harnessOff(_ harness: String?, since: Date, computerName: String?) -> SendProblem {
        let program = harness.flatMap(HarnessMoveWords.Harness.init(rawValue:))?.title
        return SendProblem(
            kind: .triesEnded, title: String(localized: .Chat.stopProgramOffTitle(program: program)),
            explanation: "\(programOff(program, computerName: computerName)) \(String(localized: .Chat.stopStaysHere))",
            detail: nil, since: since, reason: "harness_off")
    }

    /// The runner's name for a chat whose folder isn't there.
    static let folderMissingCause = "workdir_missing"

    static func folderMissing(_ path: String?, since: Date, computerName: String?) -> SendProblem {
        let folder = path.flatMap { PushPayloadReader.displayText($0, limit: 300) }
        let words: LocalizedStringResource = folder.map { .Chat.stopFolderText(folder: $0, computer: computerName) }
            ?? .Chat.stopFolderTextUnnamed(computer: computerName)
        return SendProblem(
            kind: .triesEnded, title: String(localized: .Chat.stopFolderTitle), explanation: String(localized: words),
            detail: nil, since: since, reason: "folder_missing")
    }

    static func notDelivered(since: Date, agentName: String? = nil) -> SendProblem {
        SendProblem(kind: .notDelivered, title: String(localized: .Chat.stopNotReached(name: agentName)),
            explanation: String(localized: .Chat.stopNotReachedText(name: agentName)),
            detail: nil, since: since)
    }

    func namingAgent(_ agentName: String, movedTo computerName: String? = nil, move: AgentComputerMove? = nil) -> SendProblem {
        switch kind {
        case .notDelivered: return .notDelivered(since: since, agentName: agentName)
        case .triesEnded where !isHarnessMissing && !isFolderMissing:
            return SendProblem(kind: kind, title: Self.notDelivered(since: since, agentName: agentName).title,
                               explanation: explanation, detail: detail, since: since, told: told)
        case .agentMoving: return .moving(since: since, agentName: agentName)
        case .agentMoved:
            if isEndedMoveWait { return .endedMoveWait(since: since, agentName: agentName) }
            return .moved(since: since, agentName: agentName, to: computerName, archived: isArchivedMove)
        case .waitingForAgentMove: return .waitingForMove(since: since, agentName: agentName, move: move)
        default: return self
        }
    }

    private static func moving(since: Date, agentName: String? = nil) -> SendProblem {
        SendProblem(kind: .agentMoving, title: String(localized: .Chat.stopTitle),
            explanation: String(localized: .Chat.stopMovingText(name: agentName)),
            detail: nil, since: since)
    }

    static func waitingForMove(since: Date, agentName: String? = nil, move: AgentComputerMove? = nil) -> SendProblem {
        let title = move.flatMap { $0.waits ? FonsoMoveWords.state($0) : nil } ?? String(localized: .Chat.postWaitingFonso)
        let explanation = if let move, let agentName {
            "\(FonsoMoveWords.sentence(move, of: agentName)) \(String(localized: .Chat.postAfterMove))"
        } else {
            String(localized: .Chat.postMoveText(name: agentName))
        }
        return SendProblem(kind: .waitingForAgentMove, title: title,
             explanation: explanation,
             detail: nil, since: since)
    }

    static func endedMoveWait(since: Date, agentName: String? = nil) -> SendProblem {
        SendProblem(kind: .agentMoved, title: String(localized: .Chat.stopTitle),
              explanation: moved(agentName: agentName),
              detail: nil, since: since, reason: "move_wait_ended")
    }

    /// Where a Fonso went, if the phone knows the computer's name.
    static func moved(agentName: String?, to computerName: String? = nil) -> String {
        let words: LocalizedStringResource = computerName.map { .Chat.stopMovedTo(name: agentName, computer: $0) }
            ?? .Chat.stopMoved(name: agentName)
        return String(localized: words)
    }

    private static func moved(
        since: Date, agentName: String? = nil, to computerName: String? = nil, archived: Bool = false
    ) -> SendProblem {
        SendProblem(kind: .agentMoved, title: String(localized: .Chat.stopTitle),
             explanation: archived ? String(localized: .Chat.stopArchived(name: agentName)) : moved(agentName: agentName, to: computerName),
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
                String(localized: .Chat.stopFileTooLarge), upload.errorDescription ?? String(localized: .Chat.stopFileTooLargeText),
                detail: detail, since: now)
        case let .rejected(code):
            return refused(
                String(localized: .Chat.stopFiles),
                upload.errorDescription(computerName: computerName) ?? String(localized: .Chat.stopFilesText(computer: computerName)),
                detail: code, since: now)
        }
    }

    private static func forRefusalCode(
        _ code: String, retryDetail: String?, since now: Date, computerName: String?, transientRunner: Bool = false,
        fileBudgetDetail: FedJSONValue? = nil, modelName: String? = nil, uploadRefusal: ChatUploadRefusal? = nil,
        told: RefusalReason? = nil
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
                String(localized: .Chat.stopFilesTooLarge),
                budget?.message(modelName: modelName) ?? String(localized: .Chat.stopUnknown(computer: computerName)),
                detail: code, since: now).refused(because: budget == nil ? told : nil)
        case "upload_too_large", "disk_floor", "destination_unsafe", "upload_not_yours":
            let refusal = uploadRefusal ?? ChatUploadRefusal(code: code)
            return SendProblem(
                kind: .refused, title: code == "upload_too_large" ? String(localized: .Chat.stopFileTooLarge) : String(localized: .Chat.stopUploadTitle),
                explanation: refusal.errorDescription(computerName: computerName)
                    ?? String(localized: .Chat.stopUploadText(computer: computerName)),
                detail: code, since: now, placementRetry: refusal.placementRetry)
        case "not_authorized", "enqueue_not_authorized":
            return runnerRefused(detail: code, since: now).refused(because: told)
        case "carrier_op_not_permitted":
            return notAuthorized(detail: code, since: now, computerName: computerName).refused(because: told)
        case "invalid_request":
            return refused(
                String(localized: .Chat.stopTitle),
                String(localized: .Chat.stopInvalid(computer: computerName)),
                detail: code, since: now).refused(because: told)
        case let attachment where attachment.hasPrefix("attachment_"):
            return forUpload(.rejected(attachment), detail: retryDetail, since: now, computerName: computerName)
        case "client_message_id_conflict":
            // The computer already holds a different message under this one's
            // id. Editing sends it as a new message, under a new id.
            return refused(
                String(localized: .Chat.stopTitle),
                String(localized: .Chat.stopConflict(computer: computerName)),
                detail: code, since: now)
        case "runner_refused" where !transientRunner:
            return runnerRefused(detail: code, since: now).refused(because: told)
        default:
            return refused(
                String(localized: .Chat.stopTitle), String(localized: .Chat.stopUnknown(computer: computerName)),
                detail: code, since: now).refused(because: told)
        }
    }

    /// Occipital decides whether this app may send before it reads the
    /// session, so an authorization refusal that reaches the session is the
    /// session's plan or its runner turning the message away, not this phone.
    private static func runnerRefused(detail: String?, since now: Date) -> SendProblem {
        refused(String(localized: .Chat.stopTitle), String(localized: .Chat.stopRunner), detail: detail, since: now)
    }

    /// The computer doesn't admit this phone's sends: its catalog for this
    /// phone lacks the send, or it refused the carrier operation.
    private static func notAuthorized(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        refused(
            String(localized: .Chat.stopTitle),
            String(localized: .Chat.stopNotSetUp(computer: computerName)),
            detail: detail, since: now)
    }

    /// The same problem dated from another time, for one that lasts over
    /// several tries or holds back a later message.
    func dated(_ since: Date) -> SendProblem {
        SendProblem(kind: kind, title: title, explanation: explanation, detail: detail, since: since,
                    reason: reason, placementRetry: placementRetry, waitsForNamedTime: waitsForNamedTime, told: told)
    }

    private static func refusedForNow(
        _ refusal: RunnerRefusal, triesEnd: Date?, since now: Date, computerName: String?, detail: String?
    ) -> SendProblem {
        // Show the outbox's next attempt, not the account's reset or the time the card opens.
        let retryAt = refusal.retryAt(after: now)
        var problem = computerNotReady(detail: detail, since: now, computerName: computerName)
        var promise = Told.Promise.whenReady
        if refusal.waitsWithoutEnd, let known = refusal.waitsFor(computerName: computerName) {
            problem = waiting(known.title, known.reason, detail: detail, since: now)
            promise = .afterWait(runnerCode: refusal.runnerCode)
        } else if let triesEnd {
            let until = accountTime(triesEnd, now: now)
            func keepsTrying(_ why: String) -> String { String(localized: .Chat.postKeepsTrying(why: why, time: until)) }
            if let known = refusal.waitsFor(computerName: computerName) {
                problem = waiting(known.title, keepsTrying(known.reason), detail: detail, since: now)
                promise = .keepsTrying(until: triesEnd)
            } else if refusal.namedWait != nil, retryAt < triesEnd {
                if let code = refusal.accountCode {
                    problem = accountWait(code: code, retryAt: retryAt, since: now, detail: detail)
                    promise = .goesOut(at: retryAt)
                }
            } else if let code = refusal.accountCode {
                let explanation = switch code {
                case "account_limit_exhausted": keepsTrying(String(localized: .Chat.postLimit))
                case "concurrency_full": keepsTrying(String(localized: .Chat.postBusyAccount))
                default: String(localized: .Chat.postNoAccountUntil(time: until))
                }
                problem = waiting(String(localized: .Chat.postWaitingAccount), explanation, detail: detail, since: now)
                promise = .keepsTrying(until: triesEnd)
            } else {
                problem = waiting(problem.title,
                    keepsTrying(String(localized: .Chat.postBusy(computer: computerName))),
                    detail: detail, since: now)
                promise = .keepsTrying(until: triesEnd)
            }
        } else if let code = refusal.accountCode {
            problem = accountWait(code: code, retryAt: retryAt, since: now, detail: detail)
            promise = .goesOut(at: retryAt)
        }
        problem = problem.waits(because: refusal.told, promise)
        problem.waitsForNamedTime = refusal.namedWait == nil ? nil : true
        return problem
    }

    /// For a message the outbox stopped trying, with the reason the last
    /// refusal gave.
    static func triesEnded(_ wait: RunnerRefusalWait, since now: Date, computerName: String?) -> SendProblem {
        let reason: String
        switch wait.runnerCode {
        case "account_limit_exhausted": reason = String(localized: .Chat.stopLimit)
        case "concurrency_full": reason = String(localized: .Chat.stopBusyAccount)
        case "account_selection_refused": reason = String(localized: .Chat.stopNoAccountNow)
        default:
            let modelList = wait.runnerCode == ModelListProblem.code ? ModelListProblem(cause: wait.cause) : nil
            reason = modelList?.unsent(computerName: computerName)
                ?? String(localized: .Chat.stopBusy(computer: computerName))
        }
        return SendProblem(kind: .triesEnded, title: notDelivered(since: now).title, explanation: reason,
                           detail: wait.runnerCode, since: now).refused(because: wait.told)
    }

    static func accountTime(_ date: Date, now: Date = Date(),
                            calendar: Calendar = .current, locale: Locale = .current) -> String {
        let values = SentenceValues(now: now, locale: locale, calendar: calendar)
        return calendar.isDate(date, inSameDayAs: now) ? values.time(date) : values.dayAndTime(date, year: .always)
    }

    /// iOS lets no app send while it's closed, so the time alone would promise
    /// too much. "This chat" and not "Alfonso", because what a computer
    /// accepted and gave back later is watched only by its open chat.
    static func accountWait(code: String, retryAt: Date, since: Date, detail: String? = nil) -> SendProblem {
        let reason = switch code {
        case "account_limit_exhausted": String(localized: .Chat.postLimit)
        case "concurrency_full": String(localized: .Chat.postBusyAccount)
        default: String(localized: .Chat.postNoAccountFree)
        }
        let explanation = String(localized: .Chat.postGoesOutAt(why: reason, time: accountTime(retryAt, now: since)))
        return waiting(String(localized: .Chat.postWaitingAccount), explanation, detail: detail, since: since)
    }

    static func computerNotReady(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        waiting(
            String(localized: .Chat.postNotReady(computer: computerName)),
            String(localized: .Chat.postNotReadyText(computer: computerName)),
            detail: detail, since: now)
    }

    private static func uploadInterrupted(detail: String?, since now: Date) -> SendProblem {
        waiting(
            String(localized: .Chat.postUploadTitle),
            String(localized: .Chat.postUploadText),
            detail: detail, since: now)
    }

    private static func droppedMidSend(detail: String?, since now: Date, computerName: String?) -> SendProblem {
        let words: LocalizedStringResource = computerName.map { .Chat.stopMaybeText(computer: $0, again: $0) }
            ?? .Chat.stopMaybeTextTheComputer
        return SendProblem(
            kind: .uncertain,
            title: String(localized: .Chat.stopMaybe),
            explanation: String(localized: words),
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

// MARK: The computer's own reason

extension SendProblem {
    /// Why the computer refused the message, and which of the app's words it leaves standing. The title, the kind and the buttons never
    /// depend on it. Where the app's own sentence names a step that can be done here, such as putting a long text into a file, that
    /// sentence stays and there's no `Told`.
    struct Told: Codable, Equatable, Sendable {
        let reason: RefusalReason
        /// What happens to a message that waits. Nil for one that doesn't go out by itself.
        let promise: Promise?

        enum Promise: Codable, Equatable, Sendable {
            case keepsTrying(until: Date)
            case goesOut(at: Date)
            case whenReady
            /// Once the wait that the runner's code names is over.
            case afterWait(runnerCode: String?)
        }
    }

    fileprivate func refused(because reason: RefusalReason?) -> SendProblem { telling(reason, promise: nil) }

    fileprivate func waits(because reason: RefusalReason?, _ promise: Told.Promise) -> SendProblem { telling(reason, promise: promise) }

    private func telling(_ reason: RefusalReason?, promise: Told.Promise?) -> SendProblem {
        var problem = self
        problem.told = reason.map { Told(reason: $0, promise: promise) }
        return problem
    }

    /// The problem as its card says it now. With a readable reason of the computer, its sentence stands where the app's own reason
    /// stood, and what the app promises about the message stays after it, word for word.
    func worded(on computer: String?, now: Date = Date(), languages: [String] = Bundle.main.preferredLocalizations) -> SendProblem {
        guard let told, let trouble = told.reason.trouble(on: computer, changes: true, languages: languages) else { return self }
        let text = CauseText(now: now), line = trouble.first
        var sentences = [line.says]
        // While the message waits, "Try again later" beside "goes out at 14:20" would send the person two ways. What only the person
        // can do has to stand there.
        if told.promise == nil || line.step?.isUpToThePerson == true, let help = line.help { sentences.append(help) }
        if told.promise == nil { sentences += [trouble.reason?.says, line.doubt].compactMap(\.self) }
        let why = sentences.map(text.string).joined(separator: " ")
        var problem = self
        problem.explanation = switch told.promise {
        case nil: why
        case let .keepsTrying(end)?: String(localized: .Chat.postKeepsTrying(why: why, time: Self.accountTime(end, now: now)))
        case let .goesOut(time)?: String(localized: .Chat.postGoesOutAt(why: why, time: Self.accountTime(time, now: now)))
        case .whenReady?: "\(why) \(String(localized: .Chat.postSendsWhenReady))"
        case let .afterWait(runnerCode)?: "\(why) \(RunnerRefusal.goesOut(after: runnerCode))"
        }
        // The card has no button to copy, but its folded Details can be selected.
        if trouble.unknownCode != nil || !(line.quotes + (trouble.reason?.quotes ?? [])).isEmpty {
            problem.detail = [detail, trouble.details].compactMap(\.self).joined(separator: "\n")
        }
        return problem
    }
}

private extension CauseWords.Step {
    /// Whether a message can only go on once the person has done this: a sign-in, a key, or a yes. The others are ways out that the
    /// person can take instead of waiting.
    var isUpToThePerson: Bool {
        switch self {
        case .signInAgain, .openSignIns, .unlockVault, .replaceKey, .removeOneKey, .openPermissions, .openApprovals, .signInToCortexKit: true
        case .openSettings, .openUpdates, .restartModule, .installProgram, .chooseModel, .raiseLimit, .openProvider, .updateApp,
             .downloadModel, .openFonsos, .repairRoom, .openAutomations: false
        }
    }
}
