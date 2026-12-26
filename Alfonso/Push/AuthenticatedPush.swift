import CryptoKit
import Foundation

/// Which paired computer sealed a version 2 push, as decided by the key that
/// verified it.
enum PushSender: Equatable, Sendable {
    /// Exactly one stored computer holds the key that verified the push.
    case computer(PushSenderComputer)
    /// More than one stored computer holds it, as when one computer was
    /// restored from another's backup. The push is genuine, but which of them
    /// sent it can't be told, so a tap routes as from an unknown computer.
    case shared([PushSenderComputer])

    /// The computers the push is checked and marked against.
    var computers: [PushSenderComputer] {
        switch self {
        case let .computer(computer): [computer]
        case let .shared(computers): computers
        }
    }

    /// The computer a tap reads its record from, or nil for an unknown origin.
    var routeComputerID: String? {
        guard case let .computer(computer) = self else { return nil }
        return computer.computerID
    }
}

/// Why a version 2 push was refused after the phone could read its envelope.
///
/// Each is recorded as its own extension stage, because each points at a
/// different party: a key the phone never stored, a payload naming another
/// computer, a push delivered again, and outer metadata relabelled in transit.
enum AuthenticatedPushRefusal: Error, Equatable, Sendable {
    /// No stored computer holds the envelope's key id, or it stopped listing
    /// that key more than a week ago.
    case unknownSenderKey
    /// A version 3 push names a key whose secret the phone doesn't hold.
    case missingSecret
    /// The sealed `machineId` disagrees with the one stored for the computer
    /// whose key verified the push.
    case machineIDMismatch
    /// The payload names no single ask or card.
    case noSubject
    /// The payload carries no usable `eventAtMs`, so it can't be checked for
    /// replay.
    case noEventStamp
    /// The stamp is not newer than the newest one accepted for this record.
    case replay
    /// The replay marks couldn't be read or written, so the push can't be
    /// checked and is refused rather than accepted unchecked.
    case replayUnavailable
    /// The notification's identifier, which iOS sets from the APNs collapse id,
    /// isn't the sealed ask or card id.
    case collapseIDMismatch
    /// A scoped card id doesn't agree with the sealed card and computer or the request.
    case notificationIDMismatch
    /// A waiting-confirmation push names a computer other than the single
    /// paired computer whose key verified it, or its key is shared by several
    /// computers, so the phone can't tell which computer is waiting.
    case confirmationComputerMismatch

    /// The extension stage the refusal is recorded as.
    var stage: String {
        switch self {
        case .unknownSenderKey: PushExtensionStage.unknownSenderKey
        case .missingSecret: PushExtensionStage.missingSecret
        case .machineIDMismatch: PushExtensionStage.machineIDMismatch
        case .noSubject: PushExtensionStage.noAskID
        case .noEventStamp: PushExtensionStage.noEventStamp
        case .replay: PushExtensionStage.replay
        case .replayUnavailable: PushExtensionStage.replayUnavailable
        case .collapseIDMismatch: PushExtensionStage.collapseIDMismatch
        case .notificationIDMismatch: PushExtensionStage.notificationIDMismatch
        case .confirmationComputerMismatch: PushExtensionStage.confirmationComputerMismatch
        }
    }
}

/// Opens signed pushes against the sender keys stored per paired computer.
enum AuthenticatedPushOpener {
    struct Opened: Equatable, Sendable {
        let plaintext: Data
        let sender: PushSender
    }

    /// Opens `blob` with the one stored computer key its key id names: one the
    /// computer lists, or one it stopped listing at most a week before `now`.
    ///
    /// Every stored computer holding the key id is tried, and every recipient
    /// key is tried for each, each attempt with a fresh HPKE recipient because a
    /// recipient context can't be reused after a failed open. Throws
    /// `AuthenticatedPushRefusal.unknownSenderKey` when no stored computer
    /// holds the key id, `missingSecret` when the push needs a secret that isn't
    /// stored with it, and the opener's own failure when none verifies. A push
    /// that needs a secret is never tried without one.
    ///
    /// Computers that list the key now go before those that stopped listing it.
    /// A computer and its restored copy hold the same key until one of them gets
    /// its own, and from then on an alert comes from the other.
    static func open(
        _ blob: Data,
        trying recipients: [Curve25519.KeyAgreement.PrivateKey],
        senders computers: [PushSenderComputer],
        now: Date = Date()
    ) throws -> Opened {
        let envelope = try SealedPushPayload.parseSigned(blob)
        let needsSecret = envelope.version == SealedPushPayload.secretModeVersion
        let listing = computers.filter { $0.keys.contains { $0.keyID == envelope.keyID } }
        let named = (listing.isEmpty ? computers : listing).compactMap { computer -> (PushSenderComputer, PushSenderKey)? in
            guard let key = computer.openingKey(envelope.keyID, at: now) else { return nil }
            return (computer, key)
        }
        guard !named.isEmpty else { throw AuthenticatedPushRefusal.unknownSenderKey }
        let holders = named.filter { !needsSecret || $0.1.secret != nil }
        guard !holders.isEmpty else { throw AuthenticatedPushRefusal.missingSecret }
        guard !recipients.isEmpty else { throw SealedPushPayload.OpenFailure.keyUnavailable }

        var verified: [PushSenderComputer] = []
        var plaintext: Data?
        var lastFailure: Error = SealedPushPayload.OpenFailure.authenticationFailed
        for (computer, key) in holders {
            guard let senderKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.publicKey)
            else { continue }
            for recipient in recipients {
                do {
                    plaintext = if needsSecret, let secret = key.secret {
                        try SealedPushPayload.openAuthenticated(
                            blob, using: recipient, authenticatedBy: senderKey, secret: secret)
                    } else {
                        try SealedPushPayload.openAuthenticated(
                            blob, using: recipient, authenticatedBy: senderKey)
                    }
                    verified.append(computer)
                    break
                } catch {
                    lastFailure = error
                }
            }
        }
        guard let plaintext, let first = verified.first else { throw lastFailure }
        return Opened(
            plaintext: plaintext,
            sender: verified.count == 1 ? .computer(first) : .shared(verified))
    }
}

/// The checks a version 2 push passes after it opens and before anything is
/// done with it.
enum AuthenticatedPushGate {
    /// Checks an opened push and, when it passes, raises its replay mark.
    ///
    /// `requestIdentifier` is the notification request's identifier for an
    /// alert push and nil for a silent one, which has none. The replay mark is
    /// checked last, so a push refused for any other reason doesn't consume
    /// the stamp a genuine push would need.
    static func check(
        _ opened: AuthenticatedPushOpener.Opened,
        requestIdentifier: String?,
        marks: PushReplayMarks?,
        rule: PushReplayMarks.Rule = .strictlyNewer
    ) throws(AuthenticatedPushRefusal) -> PushSubject {
        let plaintext = opened.plaintext
        guard let subject = PushPayloadReader.subject(inPlaintext: plaintext) else {
            throw AuthenticatedPushRefusal.noSubject
        }
        let machineID = PushPayloadReader.machineID(inPlaintext: plaintext)
        if let sent = machineID {
            let stored = opened.sender.computers.compactMap(\.machineID)
            // A computer with no stored machine ID is decided by its key alone.
            // When several computers hold the key, one agreeing ID is enough:
            // a computer restored from another's backup has the same ID.
            if !stored.isEmpty,
               !stored.contains(where: { $0.lowercased() == sent.lowercased() }) {
                throw AuthenticatedPushRefusal.machineIDMismatch
            }
        }
        guard let stamp = PushPayloadReader.eventAtMs(inPlaintext: plaintext) else {
            throw AuthenticatedPushRefusal.noEventStamp
        }
        // Cards and notices count from one on every computer, so two computers
        // can use the same number. A sealed id with the computer in it keeps
        // their alerts apart; without one, the bare id below applies.
        let countedID: String? = switch subject {
        case let .elicitation(id): id
        case let .notice(id): "notice-\(id)"
        case .noticeSummary: "notice-summary"
        case .ask, .review, .room, .agentMessage, .agentMessageRetraction, .confirmation: nil
        }
        if let countedID, let field = PushPayloadReader.notificationIDField(inPlaintext: plaintext) {
            // Silent retractions have no request identifier, but the sealed
            // id still needs to agree with the record and the exact machine ID bytes.
            guard let notificationID = field as? String, let machineID else {
                throw .notificationIDMismatch
            }
            let suffix = SHA256.hash(data: Data(machineID.utf8)).prefix(8)
                .map { String(format: "%02x", $0) }.joined()
            guard notificationID.utf8.elementsEqual("\(countedID).\(suffix)".utf8),
                  requestIdentifier.map({ $0.utf8.elementsEqual(notificationID.utf8) }) ?? true else {
                throw .notificationIDMismatch
            }
        } else if case .confirmation = subject {
            // The sealed computer is the routing label: it must be exactly the
            // one computer whose stored key verified the push. The sealed
            // collapse id must be the alert's identifier, which iOS sets from
            // the outer collapse id; a silent withdrawal has none to compare.
            guard let confirmation = PushPayloadReader.confirmation(inPlaintext: plaintext) else {
                throw AuthenticatedPushRefusal.noSubject
            }
            guard case let .computer(sender) = opened.sender,
                  sender.computerID.utf8.elementsEqual(confirmation.computer.utf8) else {
                throw AuthenticatedPushRefusal.confirmationComputerMismatch
            }
            if let requestIdentifier, !requestIdentifier.utf8.elementsEqual(confirmation.notificationID.utf8) {
                throw AuthenticatedPushRefusal.collapseIDMismatch
            }
        } else if let requestIdentifier {
            let sealedID: String
            switch subject {
            case let .ask(id), let .elicitation(id), let .review(id): sealedID = id
            case let .room(roomID, postSeq): sealedID = "\(roomID):\(postSeq)"
            case let .notice(id): sealedID = "notice-\(id)"
            case .noticeSummary: sealedID = "notice-summary"
            case let .agentMessage(id, _): sealedID = id
            case .agentMessageRetraction, .confirmation: throw AuthenticatedPushRefusal.noSubject
            }
            guard requestIdentifier == sealedID else {
                throw AuthenticatedPushRefusal.collapseIDMismatch
            }
        }
        guard let marks else { throw AuthenticatedPushRefusal.replayUnavailable }
        let admitted: Bool
        do {
            admitted = try marks.admit(
                stamp, computerIDs: opened.sender.computers.map(\.computerID),
                subject: subject, rule: rule)
        } catch {
            throw AuthenticatedPushRefusal.replayUnavailable
        }
        guard admitted else { throw AuthenticatedPushRefusal.replay }
        return subject
    }
}
