import CryptoKit
import Foundation
import SubcFed

/// What a tapped notification asks the app to open, read from the ids the
/// extension left in its `userInfo`.
///
/// An ask id wins when both are present, since the extension carries a consent
/// id only for a payload that names no ask. A consent id never becomes an ask
/// claim: reading it as an ask would open the ask screen for a live consent
/// request, which it would report as unreadable. A room mention carries its
/// room and its post; without a usable post it names nothing to scroll to,
/// so a tap with only a room id opens the app and stays put.
enum NotificationTapClaim: Equatable, Sendable {
    case ask(String)
    case elicitation(String)
    /// An agent's answer on a review: the tap opens the file it is on, with
    /// its notes.
    case review(String)
    /// A room post that named the reader: the tap opens the room scrolled to
    /// that post.
    case room(RoomRoute)
    case agentMessage(AgentMessageRoute)
    /// A security notice (`server_notice_v1`) about a device approval, removal
    /// or merge. It names a notice but proves nothing; the app fetches and
    /// verifies that notice before offering anything.
    case securityNotice(DeviceApprovalPush)
    case notice(Int64?)
    /// A waiting-confirmation alert. It names a request by its computer,
    /// opaque reference and original expiry, and only marks it for the
    /// presence presenter; it never navigates, answers or unlocks anything.
    case confirmation(ConfirmationTap)
    case nothing

    init(userInfo: [AnyHashable: Any]) {
        let identifier = PushPayloadReader.wireIdentifier
        if userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedConfirmation {
            // Nothing but the extension's own confirmation fields may name it.
            self = ConfirmationTap(userInfo: userInfo).map(Self.confirmation) ?? .nothing
        } else if let askID = identifier(userInfo[PushPayloadKeys.askID]) {
            self = .ask(askID)
        } else if let id = identifier(userInfo[PushPayloadKeys.elicitationID]) {
            self = .elicitation(id)
        } else if let id = identifier(userInfo[PushPayloadKeys.reviewID]) {
            self = .review(id)
        } else if let roomID = identifier(userInfo[PushPayloadKeys.roomID]),
                  let postSeq = Self.postSeq(in: userInfo) {
            self = .room(RoomRoute(roomID: roomID, postSeq: postSeq))
        } else if userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedAgentMessage,
                  let agentID = identifier(userInfo[PushPayloadKeys.agentMessageAgentID]),
                  let callKey = identifier(userInfo[PushPayloadKeys.agentMessageCallKey]),
                  let sessionID = identifier(userInfo[PushPayloadKeys.agentMessageSessionID]) {
            self = .agentMessage(AgentMessageRoute(agentID: agentID, callKey: callKey, sessionID: sessionID))
        } else if userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.messageStopped,
                  let agentID = identifier(userInfo[PushPayloadKeys.agentMessageAgentID]),
                  let sessionID = identifier(userInfo[PushPayloadKeys.agentMessageSessionID]) {
            self = .agentMessage(AgentMessageRoute(agentID: agentID, callKey: nil, sessionID: sessionID))
        } else if let push = DeviceApprovalPushHint.push(in: userInfo), identifier(push.noticeID) != nil {
            self = .securityNotice(push)
        } else if let number = userInfo[PushPayloadKeys.noticeID] as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID(), number.int64Value > 0,
                  number == NSNumber(value: number.int64Value) {
            self = .notice(number.int64Value)
        } else if userInfo[PushPayloadKeys.noticeIDs] is [NSNumber] {
            self = .notice(nil)
        } else {
            self = .nothing
        }
    }

    /// The tapped post's sequence, from the number the extension left. The
    /// extension writes the sealed integer; a sender could plant text in the
    /// clear, so only a positive integer opens a room.
    private static func postSeq(in userInfo: [AnyHashable: Any]) -> UInt64? {
        let raw = userInfo[PushPayloadKeys.postSeq]
        if let seq = raw as? UInt64, seq > 0 { return seq }
        if let seq = raw as? UInt32, seq > 0 { return UInt64(seq) }
        if let seq = raw as? Int, seq > 0 { return UInt64(seq) }
        if let seq = raw as? Int64, seq > 0 { return UInt64(seq) }
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID() {
            let seq = number.uint64Value
            guard seq > 0, number == NSNumber(value: seq) else { return nil }
            return seq
        }
        return nil
    }
}

/// A tap is tied to a computer only when the notification extension's tag on
/// it verifies. Taps without that tag, such as notifications delivered before
/// the tag existed, can still open screens, but a bare card id is not unique
/// across computers, so it can't choose the computer on its own.
struct NotificationTapRouting: Equatable, Sendable {
    let claim: NotificationTapClaim
    let verifiedComputerID: String?
    let machineID: String?
    let round: UInt64?

    init(claim: NotificationTapClaim, verifiedComputerID: String? = nil, machineID: String? = nil, round: UInt64? = nil) {
        self.claim = claim
        self.verifiedComputerID = verifiedComputerID
        self.machineID = machineID
        self.round = round
    }

    init(identifier: String, userInfo: [AnyHashable: Any], pairedComputerIDs: [String],
         tapKey: () throws -> SymmetricKey = { try PushTapKeyStore.shared.key() }) {
        let verified = PushTapAuthentication.verifies(identifier: identifier, info: userInfo, key: tapKey)
        let sender = verified ? userInfo[PushPayloadKeys.verifiedComputer] as? String : nil
        let pairedSender = PushOrigin.computer(verifiedComputerID: sender, computerIDs: pairedComputerIDs) != nil
        verifiedComputerID = pairedSender ? sender : nil
        machineID = verified ? userInfo[PushPayloadKeys.machineID] as? String : nil
        round = verified ? Self.round(in: userInfo) : nil
        let hint = NotificationTapClaim(userInfo: userInfo)
        if case let .confirmation(tap) = hint {
            // The routing label must verify: the extension's proof over the
            // alert's identifier, reference, computer and expiry, from the one
            // still-paired computer the alert itself names. Otherwise the tap
            // only opens the app.
            claim = verified && pairedSender && sender.map({ $0.utf8.elementsEqual(tap.computerID.utf8) }) == true
                ? hint : .nothing
        } else if sender != nil && !pairedSender {
            claim = .nothing
        } else if case let .elicitation(cardID) = hint,
                  (!pairedSender && pairedComputerIDs.count != 1)
                  || (!verified && !identifier.utf8.elementsEqual(cardID.utf8)) {
            // A scoped identifier needs the extension's signature over the request and card IDs.
            claim = .nothing
        } else {
            claim = hint
        }
    }

    func canRoute(to computerIDs: [String]) -> Bool {
        guard claim != .nothing else { return false }
        if case .confirmation = claim, verifiedComputerID == nil { return false }
        if let verifiedComputerID {
            return PushOrigin.computer(verifiedComputerID: verifiedComputerID, computerIDs: computerIDs) != nil
        }
        if case .elicitation = claim { return computerIDs.count <= 1 }
        return true
    }

    var agentMessageRoute: AgentMessageRoute? {
        guard case var .agentMessage(route) = claim else { return nil }
        route.verifiedComputerID = verifiedComputerID
        return route
    }

    private static func round(in userInfo: [AnyHashable: Any]) -> UInt64? {
        guard let number = userInfo[PushPayloadKeys.round] as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              number == NSNumber(value: number.uint64Value) else { return nil }
        return number.uint64Value
    }
}

/// A verified tap on a waiting-confirmation alert: which computer, which
/// request reference and which original expiry. Only a request the live watch
/// of that computer delivers with the same reference bytes and expiry can
/// match it. Held in memory only; it never outlives the process.
struct ConfirmationTap: Equatable, Sendable {
    let computerID: String
    let reference: ConfirmationReference
    let expiresAtMs: UInt64

    init(computerID: String, reference: ConfirmationReference, expiresAtMs: UInt64) {
        self.computerID = computerID
        self.reference = reference
        self.expiresAtMs = expiresAtMs
    }

    /// Reads the fields the notification extension left on an opened alert.
    /// Their proof is checked by `NotificationTapRouting`, not here.
    init?(userInfo: [AnyHashable: Any]) {
        guard let computerID = PushPayloadReader.wireIdentifier(userInfo[PushPayloadKeys.openedConfirmationComputer]),
              let reference = (userInfo[PushPayloadKeys.openedConfirmationRef] as? String).flatMap(ConfirmationReference.init),
              let number = userInfo[PushPayloadKeys.openedConfirmationExpiresAtMs] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(), number.uint64Value > 0,
              number == NSNumber(value: number.uint64Value) else { return nil }
        self.init(computerID: computerID, reference: reference, expiresAtMs: number.uint64Value)
    }

    var deadline: Date { Date(timeIntervalSince1970: Double(expiresAtMs) / 1000) }

    /// The exact computer, reference bytes and expiry, so two requests with
    /// equal deadlines can't be confused.
    func matches(_ request: OperatorPresenceRequest, from computerID: String) -> Bool {
        request.isShared && computerID.utf8.elementsEqual(self.computerID.utf8)
            && request.facts.computer.utf8.elementsEqual(self.computerID.utf8)
            && request.confirmationReference == reference && request.expiresAtMs == expiresAtMs
    }
}
