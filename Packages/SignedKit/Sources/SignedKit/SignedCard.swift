import Foundation
import SignedCore

/// An approval card that is answered with a signature, read by the Rust library that both phones share.
///
/// What the person reads (`contents`), the bytes that are signed and the answer come from this one reading. It never
/// changes: a card that is served again is a new `SignedCard`. The library has no state, clock, connection or key, so
/// this type can be used from any thread.
public final class SignedCard: Sendable {
    /// Everything that the card says.
    public let contents: Contents

    // The library never changes what's behind a handle, and only `deinit` frees it.
    private nonisolated(unsafe) let handle: OpaquePointer

    /// Reads a card as the computer served it.
    ///
    /// Throws for a card that isn't answered with a signature at all, see `Refusal.notHere`. A card that can only be
    /// declined is still read, and `contents.onlyNo` says why.
    public init(_ card: Data, place: Place) throws(Refusal) {
        let place = try Bridge.encode(place)
        let (handle, says): (OpaquePointer?, Result<Contents, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(card) { card, cardLength in
                Bridge.withBytes(place) { place, placeLength in
                    signed_kit_read(card, cardLength, place, placeLength, reply)
                }
            }
        }
        guard let handle else {
            _ = try says.get()
            throw .unreadableReply
        }
        do throws(Refusal) {
            contents = try says.get()
        } catch {
            signed_kit_free_card(handle)
            throw error
        }
        self.handle = handle
    }

    deinit { signed_kit_free_card(handle) }

    /// Makes the bytes to sign for one choice. Do it before Face ID or the passcode is asked for, and throw the result away
    /// when that is cancelled or the card changes.
    public func prepare(_ yes: Yes) throws(Refusal) -> ToSign {
        let request = try Bridge.encode(yes)
        let (prepared, says): (OpaquePointer?, Result<ToSign.Contents, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_prepare(handle, $0, $1, reply) }
        }
        guard let prepared else {
            _ = try says.get()
            throw .unreadableReply
        }
        do throws(Refusal) {
            return ToSign(handle: prepared, contents: try says.get())
        } catch {
            signed_kit_free_prepared(prepared)
            throw error
        }
    }

    /// Whether a choice can be signed at a moment. `on` is as in `Yes`.
    public func timing(choice: String, on: [String]? = nil, nowMs: Int64, clock: Yes.Clock) throws(Refusal) -> Timing {
        let request = try Bridge.encode(At(choice: choice, on: on, nowMs: nowMs, clock: clock))
        let (_, says): (Void, Result<Timing, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_timing(handle, $0, $1, reply) }
        }
        return try says.get()
    }

    /// What can be chosen with only these requests switched on, by their ids. The card itself stays as it was read.
    public func switched(on: [String]) throws(Refusal) -> Switched {
        let request = try Bridge.encode(["on": on])
        let (_, says): (Void, Result<Switched, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_switched(handle, $0, $1, reply) }
        }
        return try says.get()
    }

    /// Whether another reading says the same and would have the same signed. Names count, too. A new end of the card
    /// doesn't, nor does what its computer can do.
    public func isSame(as other: SignedCard) throws(Refusal) -> Bool {
        let (_, says): (Void, Result<Bool, Refusal>) = Bridge.call { signed_kit_is_same(handle, other.handle, $0) }
        return try says.get()
    }

    private struct At: Encodable {
        let choice: String
        let on: [String]?
        let nowMs: Int64
        let clock: Yes.Clock
    }

    /// The members of `consent.answer` that decline the card, as JSON, without `clientFeatures`. A no carries no signature.
    public func decline() throws(Refusal) -> String {
        let (_, says): (Void, Result<String, Refusal>) = Bridge.call { signed_kit_decline(handle, $0) }
        return try says.get()
    }
}

/// One choice made ready to sign.
public final class ToSign: Sendable {
    struct Contents: Decodable {
        let bytes: Data
        let isForTheVault: Bool
    }

    /// Exactly the bytes to sign, with ECDSA on P-256 and SHA-256. With a signature they are a permission, so they never
    /// go into a log.
    public let bytes: Data
    /// Whether the yes goes to a vault first, and to the card only when that has granted it.
    public let isForTheVault: Bool

    // As in `SignedCard`.
    private nonisolated(unsafe) let handle: OpaquePointer

    init(handle: OpaquePointer, contents: Contents) {
        self.handle = handle
        bytes = contents.bytes
        isForTheVault = contents.isForTheVault
    }

    deinit { signed_kit_free_prepared(handle) }

    /// Makes the answer from the signature over `bytes`, after checking the signature.
    ///
    /// `signature` is in DER form and `publicKey` in the 65 bytes of X9.63, as the Secure Enclave gives both.
    /// `clientFeatures` go only into the card's answer behind a vault, because that text is sent as it is. The caller adds
    /// them to an answer that goes to the card alone.
    public func answer(signature: Data, publicKey: Data, clientFeatures: [String]) throws(Refusal) -> Answer {
        let request = try Bridge.encode(Signed(signature: signature, publicKey: publicKey, clientFeatures: clientFeatures))
        let (_, says): (Void, Result<Answer, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_answer(handle, $0, $1, reply) }
        }
        return try says.get()
    }

    private struct Signed: Encodable {
        let signature: Data
        let publicKey: Data
        let clientFeatures: [String]
    }
}

extension SignedCard {
    /// Where a card was read.
    public struct Place: Encodable, Sendable {
        /// This phone's own name for a computer. It wins over the one on the card.
        public struct OwnName: Encodable, Equatable, Sendable {
            public let machineID: String
            public let name: String

            public init(machineID: String, name: String) {
                self.machineID = machineID
                self.name = name
            }
        }

        /// This phone's own name for a Fonso.
        public struct OwnFonso: Encodable, Sendable, Equatable {
            public let agentID: String
            public let name: String

            public init(agentID: String, name: String) {
                self.agentID = agentID
                self.name = name
            }
        }

        /// Who decides which Fonsos the person knows. Only ids are signed, and a computer that somebody has taken over could give one
        /// Fonso the name of another.
        public enum Fonsos: Encodable, Sendable, Equatable {
            /// These are all that this phone knows, by its own names. Any other name gets its id, also inside of a sentence. With an
            /// empty list that's every one.
            case known([OwnFonso])
            /// Only for cards. The names on the card stand in the sentences as they are, and the app shows the id of each Fonso
            /// that it doesn't know beside them. The library doesn't look for a wrong name then.
            case judgedByApp

            private enum CodingKeys: String, CodingKey { case known }

            public func encode(to encoder: any Encoder) throws {
                switch self {
                case let .known(all):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(all, forKey: .known)
                case .judgedByApp:
                    var container = encoder.singleValueContainer()
                    try container.encode("judged_by_app")
                }
            }
        }

        /// The machine id of the computer that has sent the card, or nil if the app doesn't know it.
        public let thisComputer: String?
        /// The vault of that computer, `fed-computer:` and 32 hex digits, worked out from the pairing and never taken from the
        /// card. A computer that somebody has taken over could name another one's vault. So with nil, or with another vault,
        /// a card that names one can only be declined (`OnlyNo.otherVault`).
        public let thisVault: String?
        public let ownNames: [OwnName]
        public let fonsos: Fonsos

        public init(thisComputer: String?, thisVault: String? = nil, ownNames: [OwnName] = [], fonsos: Fonsos) {
            self.thisComputer = thisComputer
            self.thisVault = thisVault
            self.ownNames = ownNames
            self.fonsos = fonsos
        }
    }

    /// Whether something can still be signed, and by whose clock.
    public struct Timing: Decodable, Sendable, Equatable {
        public let state: TimeState
        public let by: Yes.Clock
    }

    /// What a set of switches changes. Each member is as in `Contents`.
    public struct Switched: Decodable, Sendable, Equatable {
        public let choices: [Choice]
        public let on: [String]
        public let nothingOn: NothingOn?
        public let endsAtMs: Int64?
    }

    /// A yes that isn't signed yet.
    public struct Yes: Encodable, Sendable {
        /// Whose time it is.
        public enum Clock: String, Codable, Sendable {
            /// The computer's own.
            case computer
            /// This phone's, because the computer didn't say its time.
            case phone
        }

        /// The session with the card's computer. Only settings need it.
        public struct Session: Encodable, Equatable, Sendable {
            /// The computer's public key, 64 hex digits.
            public let computer: String
            /// The fingerprint of the pairing, 32 hex digits.
            public let pairing: String
            public let pairingID: String

            public init(computer: String, pairing: String, pairingID: String) {
                self.computer = computer
                self.pairing = pairing
                self.pairingID = pairingID
            }
        }

        /// The id of one of `Contents.choices`.
        public let choice: String
        /// The ids of the requests that are switched on. Nil leaves the card as it was read, with every request on that
        /// can be allowed.
        public let on: [String]?
        public let nowMs: Int64
        public let clock: Clock
        /// The fingerprint of the approval key, 64 hex digits.
        public let key: String
        /// The fingerprint of the pairing with the computer whose vault it is, 32 hex digits. Only a vault's older
        /// requests need it, see `Contents.needs`.
        public let pairing: String?
        public let session: Session?

        public init(choice: String, on: [String]? = nil, nowMs: Int64, clock: Clock, key: String, pairing: String? = nil,
                    session: Session? = nil) {
            self.choice = choice
            self.on = on
            self.nowMs = nowMs
            self.clock = clock
            self.key = key
            self.pairing = pairing
            self.session = session
        }
    }
}

/// A signed yes, ready to send.
public enum Answer: Decodable, Sendable, Equatable {
    /// The members of `consent.answer` as JSON, without `clientFeatures`.
    case toTheCard(answer: String)
    /// It goes to a vault first.
    case toTheVault(calls: VaultCalls)
}

/// Both calls of a yes that a vault hears first. Each text goes out as it is, each time that it is sent.
public struct VaultCalls: Decodable, Sendable, Equatable {
    public enum Call: String, Codable, ApprovalPayload {
        case secretApprove = "secret_approve"
        case accessApprove = "access_approve"
    }

    public let call: Call
    /// `fed-computer:` and 32 digits, or nil for the vault of the card's own computer.
    public let vault: String?
    /// The parameters of the vault's call, as JSON.
    public let params: String
    /// The ids of the signed requests, in the order in which the vault answers.
    public let requests: [String]
    /// The card may only hear of the yes when the vault has granted all of them.
    public let allOrNothing: Bool
    /// The parameters of the card's `consent.answer`, as JSON, with `clientFeatures`.
    public let answer: String
    public let endsAtMs: Int64
}

/// Why the library gave nothing.
public enum Refusal: Error, Decodable, Sendable, Equatable {
    /// The card isn't JSON.
    case notJSON
    /// The card isn't one that this library reads.
    case notHere(why: NotHere)
    /// The card doesn't offer this choice. `nothingOn` says why, if the switches are the reason.
    case notOffered(nothingOn: SignedCard.NothingOn?)
    /// Not at this time.
    case time(state: SignedCard.TimeState)
    /// Settings need the session with the card's computer.
    case noSession
    /// A vault's older requests need the pairing with its computer.
    case noPairing
    /// What would be signed doesn't fit into its form.
    case form
    /// The public key isn't the one that the bytes were made for.
    case otherKey
    /// This yes takes the other way, to a vault or to the card.
    case otherWay
    /// It isn't a signature of these bytes by this key.
    case wrongSignature
    /// The card has no no that can be read.
    case noDecline
    /// What stands behind this option or behind these ticks can't be signed.
    case onlyNo(why: SignedCard.OnlyNo)
    /// This part of the app's own request can't be right.
    case badRequest(part: String)
    /// A mistake inside the library, which has caught it.
    case panicked
    /// The library and this package don't fit together. Never the fault of a card.
    case unreadableReply

    public enum NotHere: String, Decodable, Sendable {
        /// Another kind of approval.
        case otherKind = "other_kind"
        /// An installation that asks for nothing to sign.
        case plainInstall = "plain_install"
        /// It isn't even a card with an id and a kind.
        case unreadable
    }

    // The words of the library, except that its "json" is spelled as Swift spells it.
    private enum CodingKeys: String, CodingKey {
        case notJSON = "notJson"
        case notHere, notOffered, time, noSession, noPairing, form, otherKey, otherWay, wrongSignature, noDecline
        case onlyNo, badRequest, panicked, unreadableReply
    }
}

/// The way over the C interface. Every reply is taken and freed here.
enum Bridge {
    private struct Reply<Says: Decodable>: Decodable {
        let ok: Says?
        let refused: Refusal?
    }

    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int? = nil

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static func call<Made, Says: Decodable>(
        _ run: (UnsafeMutablePointer<SignedKitReply>) -> Made
    ) -> (Made, Result<Says, Refusal>) {
        var reply = SignedKitReply(bytes: nil, len: 0)
        let made = run(&reply)
        defer { signed_kit_free_reply(&reply) }
        guard let bytes = reply.bytes else { return (made, .failure(.unreadableReply)) }
        let text = Data(bytes: bytes, count: reply.len)
        guard let says = try? decoder().decode(Reply<Says>.self, from: text) else {
            return (made, .failure(.unreadableReply))
        }
        if let ok = says.ok { return (made, .success(ok)) }
        return (made, .failure(says.refused ?? .unreadableReply))
    }

    static func withBytes<Result>(_ data: Data, _ body: (UnsafePointer<UInt8>?, Int) -> Result) -> Result {
        data.withUnsafeBytes { body($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }

    static func encode(_ value: some Encodable) throws(Refusal) -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        do { return try encoder.encode(value) } catch { throw .badRequest(part: "encoding") }
    }

    /// The library's names are those of its Rust fields. `machine_id` becomes `machineID`, as this app writes it. Names
    /// from a card are never keys, so none of them can be changed by it.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .custom { path in
            let name = path.last?.stringValue ?? ""
            let words = name.split(separator: "_")
            guard let first = words.first, words.count > 1 else { return Key(stringValue: name) }
            let rest = words.dropFirst().map { $0 == "id" ? "ID" : $0.capitalized }
            return Key(stringValue: first + rest.joined())
        }
        return decoder
    }
}
