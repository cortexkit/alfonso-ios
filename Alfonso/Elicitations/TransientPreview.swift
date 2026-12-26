import Foundation
import Observation
import UIKit

// A temporary preview is text a card shows only while it is pending, such as
// a Mail draft's addresses, subject and body. The computer never stores it,
// and operator reads carry only its marker. This device fetches the text with
// `consent.preview_open`, which also returns a one-off challenge bound to
// this device and this card; an approve must carry that challenge. The text
// and the challenge live in memory only, in `TransientPreviewSession`: never
// on disk, in caches, the pasteboard, notifications, logs, or the record of
// an answer whose reply was lost. The rules are in Cingulate's
// `docs/contracts/consent-phone-v2.md`.

/// The size limits Cingulate enforces when a card is filed. A marker outside
/// them did not come from a well-formed card.
enum TransientPreviewLimits {
    /// The label's length in Unicode scalars, as Cingulate counts characters.
    static let labelCharacters = 1...120
    /// The text's length in UTF-8 bytes, counted on the decoded text (JSON
    /// escaping doesn't count).
    static let textBytes = 1...81_920
}

/// A pending card's temporary preview. A byte count alone does not mean the
/// text is complete: the sender may have shortened it before filing.
struct TransientPreviewMarker: Equatable, Sendable {
    let label: String
    let bytes: Int
    let complete: Bool

    var features: [String] {
        complete ? CingulateClientFeatures.preview : [ElicitationWireKeys.featureTransientPreview]
    }

    init(label: String, bytes: Int) {
        self.label = label
        self.bytes = bytes
        complete = false
    }

    /// Only JSON true is an assertion. NSNumber also bridges 1 to Swift Bool.
    static func assertion(_ field: Any?) throws -> Bool {
        guard let field else { return false }
        guard let flag = field as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid flag")
        }
        return true
    }

    /// Members this build doesn't know are ignored, as on the card itself: one
    /// that matters to the choice comes only to an app that declared its
    /// feature.
    init(wire: Any) throws {
        typealias K = ElicitationWireKeys
        guard let object = wire as? [String: Any] else {
            throw ElicitationDecodeError(reason: "the temporary preview is not an object")
        }
        guard let label = object[K.previewLabel] as? String,
              TransientPreviewLimits.labelCharacters.contains(label.unicodeScalars.count) else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid label")
        }
        guard let number = object[K.transientPreviewBytes] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
              number == NSNumber(value: number.intValue),
              TransientPreviewLimits.textBytes.contains(number.intValue) else {
            throw ElicitationDecodeError(reason: "the temporary preview has an invalid size")
        }
        self.label = label
        bytes = number.intValue
        complete = try Self.assertion(object[K.transientPreviewComplete])
    }

    // A card refresh must compare the label just as strictly as an open does.
    // Swift String equality alone can keep the earlier opening alive.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bytes == rhs.bytes && lhs.complete == rhs.complete && lhs.label.utf8.elementsEqual(rhs.label.utf8)
    }

    /// Whether an opened text is the one this marker announces: the same
    /// label, byte for byte, and the same size in UTF-8 bytes.
    func matches(label other: String, text: String) -> Bool {
        label.utf8.elementsEqual(other.utf8) && text.utf8.count == bytes
    }
}

/// The text of an opened temporary preview, as shown on the card. Its
/// descriptions and mirror leave the text out, so printing, dumping or
/// logging it can't leak the text.
struct TransientPreviewText: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    let label: String
    let text: String

    var description: String { "TransientPreviewText(\(text.utf8.count) bytes)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// A `consent.preview_open` reply: `{label, text, challenge}`. The challenge
/// must be 64 lowercase hex digits; anything else makes the open fail.
struct TransientPreviewOpenReply: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let content: TransientPreviewText
    let challenge: String

    init(data: Data) throws {
        try self.init(wire: JSONSerialization.jsonObject(with: data))
    }

    init(wire: Any) throws {
        guard let object = wire as? [String: Any],
              let label = object[ElicitationWireKeys.previewLabel] as? String,
              let text = object[ElicitationWireKeys.previewText] as? String,
              let challenge = object["challenge"] as? String
        else { throw ElicitationDecodeError(reason: "the temporary preview reply is incomplete") }
        guard Self.isChallenge(challenge) else {
            throw ElicitationDecodeError(reason: "the temporary preview challenge is malformed")
        }
        content = TransientPreviewText(label: label, text: text)
        self.challenge = challenge
    }

    static func isChallenge(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    var description: String { "TransientPreviewOpenReply(\(content.text.utf8.count) bytes)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Why Cingulate refused a temporary preview open or an answer to a card
/// with one, read from the error code, never from its message.
enum TransientPreviewRefusal: Equatable, Sendable {
    /// An approve carried no challenge (`elicitation_preview_required`).
    case previewRequired
    /// The challenge was given for another card, to another device, or for
    /// a card that has since been replaced (`elicitation_card_changed`). The
    /// text has to be opened again before an approve.
    case cardChanged
    /// The card has settled, expired, or was withdrawn, for example after
    /// the computer restarted and lost the text: `elicitation_not_pending`
    /// from an open, `conflict` from an answer.
    case noLongerPending
    /// The call didn't declare `transient-preview`
    /// (`elicitation_transient_preview_required`).
    case featureRequired
    /// A decline carried a challenge, or the answer was otherwise malformed
    /// (`elicitation_invalid_answer`).
    case invalidAnswer

    init?(code: String) {
        switch code {
        case "elicitation_preview_required": self = .previewRequired
        case "elicitation_card_changed": self = .cardChanged
        case "elicitation_not_pending", ElicitationWireKeys.codeConflict: self = .noLongerPending
        case "elicitation_transient_preview_required": self = .featureRequired
        case "elicitation_invalid_answer": self = .invalidAnswer
        default: return nil
        }
    }
}

/// Why a card's temporary preview isn't open.
enum TransientPreviewFailure: Equatable, Sendable {
    /// Cingulate refused the open, or refused an approve that used it.
    case refused(TransientPreviewRefusal)
    /// The reply couldn't be read, its challenge was malformed, or its label
    /// or size didn't match the card's marker.
    case mismatched
    /// No reply: the call failed before Cingulate answered.
    case unavailable
}

extension ManagementClient {
    /// Use the same feature list to open and answer the displayed preview.
    func openTransientPreview(id: String, features: [String]) async throws -> TransientPreviewOpenReply {
        let data = try await call(method: FedOperation.consentPreviewOpen.rawValue, params: [
            ElicitationWireKeys.paramElicitationID: id,
            ElicitationWireKeys.paramClientFeatures: features,
        ])
        return try TransientPreviewOpenReply(data: data)
    }
}

/// The one temporary preview this device holds, in memory only.
///
/// At most one card's preview is held at a time: opening another card's
/// drops the first. Each open gets a generation, and its reply is used only
/// while that generation is current, so a reply that arrives after the card
/// was closed, the app went to the background, the connection was lost, the
/// card changed, or another card was opened is ignored. Everything is
/// dropped at those same moments and when the card settles, so the next open
/// asks the computer again. An approve is possible only with the challenge
/// of a successful open of the card as it is now (`challenge(for:)`).
@MainActor @Observable final class TransientPreviewSession {
    enum Phase: Equatable, Sendable {
        case opening
        case open(TransientPreviewText)
        case failed(TransientPreviewFailure)
    }

    /// Names one open: its card and its generation.
    struct Token: Equatable, Sendable {
        let cardKey: String
        let generation: UInt64
    }

    /// The card (`ElicitationRecord.id`) whose preview is held, if any.
    private(set) var cardKey: String?
    private(set) var phase: Phase?
    @ObservationIgnored private var marker: TransientPreviewMarker?
    @ObservationIgnored private var challenge: String?
    @ObservationIgnored private weak var pendingApproval: ElicitationDispatchCheck?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var backgroundObserver: TransientPreviewBackgroundObserver?

    /// `notifications` is where the app's move to the background is
    /// announced; tests pass their own center.
    init(notifications: NotificationCenter = .default) {
        backgroundObserver = TransientPreviewBackgroundObserver(center: notifications) { [weak self] in
            self?.dropAll()
        }
    }

    /// Where the preview of the card keyed `cardKey` stands; nil when it has
    /// not been opened, or was dropped and must be opened again.
    func phase(for cardKey: String) -> Phase? {
        self.cardKey == cardKey ? phase : nil
    }

    /// Starts an open of the card keyed `cardKey`, dropping whatever was held.
    func begin(cardKey: String, marker: TransientPreviewMarker) -> Token {
        dropAll()
        self.cardKey = cardKey
        self.marker = marker
        phase = .opening
        return Token(cardKey: cardKey, generation: generation)
    }

    /// Whether an open's reply may still be used.
    func isCurrent(_ token: Token) -> Bool {
        token.generation == generation && token.cardKey == cardKey && phase == .opening
    }

    /// Takes an open's reply, if it is still current. The text is kept only
    /// when its label and size match the marker the open started from.
    func complete(_ token: Token, with reply: TransientPreviewOpenReply) {
        guard isCurrent(token), let marker else { return }
        guard marker.matches(label: reply.content.label, text: reply.content.text) else {
            phase = .failed(.mismatched)
            return
        }
        challenge = reply.challenge
        phase = .open(reply.content)
    }

    func fail(_ token: Token, _ failure: TransientPreviewFailure) {
        guard isCurrent(token) else { return }
        phase = .failed(failure)
    }

    /// The challenge an approve of `record` must carry: only from a
    /// successful open of this card, with the marker it carries now.
    func challenge(for record: ElicitationRecord) -> String? {
        guard cardKey == record.id, case .open = phase, let marker, marker == record.transientPreview else { return nil }
        return challenge
    }

    /// Two opens of the same card can have identical labels and byte counts.
    /// A tap or a successful Face ID check applies only to the text on screen
    /// at the time, not a later opening of that card.
    func openedToken(for record: ElicitationRecord) -> Token? {
        guard challenge(for: record) != nil else { return nil }
        return Token(cardKey: record.id, generation: generation)
    }

    func bindApproval(_ check: ElicitationDispatchCheck) {
        pendingApproval = check
    }

    /// Cingulate refused an open or an approve of the card keyed `key`. The
    /// text and challenge are dropped, and the refusal is kept so the card can
    /// say why; an approve then needs a fresh open. Ignored while another
    /// card's preview is held.
    func refuse(cardKey key: String, _ refusal: TransientPreviewRefusal) {
        guard cardKey == key || cardKey == nil else { return }
        dropAll()
        cardKey = key
        phase = .failed(.refused(refusal))
    }

    /// Drops the preview of the card keyed `key`: it was closed, changed or
    /// settled, or an approve has used its challenge.
    func drop(cardKey key: String) {
        guard cardKey == key else { return }
        dropAll()
    }

    /// Drops the preview held for a card on `computer`, whose connection was
    /// lost.
    func drop(computer: Int) {
        guard let cardKey, ElicitationRecord.split(key: cardKey)?.computer == computer else { return }
        dropAll()
    }

    /// Drops everything, and ends any open still on its way.
    func dropAll() {
        // A tracked answer may still be waiting for a connection. After a
        // write, invalidating the check cannot undo it or cause a resend.
        pendingApproval?.invalidate()
        pendingApproval = nil
        generation &+= 1
        challenge = nil
        marker = nil
        cardKey = nil
        phase = nil
    }
}

/// Calls `onBackground` when the app moves to the background. Removes its
/// observer when released; NotificationCenter allows that from any thread.
private final class TransientPreviewBackgroundObserver: @unchecked Sendable {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter, onBackground: @escaping @MainActor @Sendable () -> Void) {
        self.center = center
        token = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onBackground() }
        }
    }

    deinit { center.removeObserver(token) }
}
