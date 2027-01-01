import Foundation
import SignedCore

/// Approval values can contain private text and signing material. Printing or reflecting a value never shows its fields.
public protocol ApprovalPayload: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension ApprovalPayload {
    public var description: String { "Approval payload" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The shared rules of one open approval page. One actor owns the machine for the lifetime of the app.
/// Give it events in order and execute its actions in order. Never send an answer on your own.
public final class ApprovalMachine: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let core: OpaquePointer

    public var description: String { "ApprovalMachine" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// - Parameter transfers: Every entry of the app's log. When one can't be read there must be no machine and no answer.
    public init(now: Now, transfers: [TransferAttempt]) throws(Failure) {
        let bytes = try Self.encode(Start(now: now, transfers: transfers))
        guard let made = Bridge.withBytes(bytes, { rules_approval_new($0, $1) }) else { throw .notStarted }
        core = made
    }

    deinit { rules_approval_free(core) }

    /// Include these features with every call about approvals, including the list and its watch.
    public static var clientFeatures: [String] {
        get throws(Failure) { try call { rules_approval_client_features($0) } }
    }

    public func handle(_ event: Event, now: Now) throws(Failure) -> Reply {
        let request = try Self.encode(Request(now: now, event: event))
        return try Self.call { reply in
            Bridge.withBytes(request) { rules_approval_handle(core, $0, $1, reply) }
        }
    }

    /// Takes over what the app knows now, and gives the words of the open page anew with it. Nil while no page is open.
    public func know(_ app: App) throws(Failure) -> ApprovalWords.Page? {
        let app = try Self.encode(app)
        return try Self.call { reply in
            Bridge.withBytes(app) { rules_approval_know(core, $0, $1, reply) }
        }
    }

    /// Ask right before the bytes of any answer go out, beside its deadline: the request may ask something else by now.
    /// A false answer, or a thrown failure, must not result in a send.
    /// - Parameter steady: This moment. An end that has come since the last event counts already for a recovery key.
    public func mayLeave(answer: UInt64, at steady: Int64) throws(Failure) -> Bool {
        let request = try Self.encode(LeaveQuery(answer: answer, steady: steady))
        return try Self.call { reply in
            Bridge.withBytes(request) { rules_approval_may_leave(core, $0, $1, reply) }
        }
    }

    /// Reads a bridge reply, with the same checks as a live call. Used to replay recorded bridge replies.
    public static func decodeReply(_ data: Data) throws(Failure) -> Reply {
        try decode(data)
    }

    static func call<T: Decodable>(
        _ run: (UnsafeMutablePointer<SignedKitReply>) -> Void
    ) throws(Failure) -> T {
        var reply = SignedKitReply(bytes: nil, len: 0)
        run(&reply)
        defer { signed_kit_free_reply(&reply) }
        guard let bytes = reply.bytes else { throw .unreadableReply }
        return try decode(Data(bytes: bytes, count: reply.len))
    }

    static func decode<T: Decodable>(_ data: Data) throws(Failure) -> T {
        let envelope: Envelope<T>
        do { envelope = try Bridge.decoder().decode(Envelope<T>.self, from: data) }
        catch { throw .unreadableReply }
        switch envelope {
        case .ok(let value): return value
        case .refused(let failure): throw failure
        }
    }

    static func encode(_ request: some Encodable) throws(Failure) -> Data {
        do { return try Bridge.encode(request) }
        catch { throw .badRequest(part: "encoding") }
    }

    private struct Request: Encodable, ApprovalPayload {
        let now: Now
        let event: Event
    }

    private enum Envelope<Value: Decodable>: Decodable {
        case ok(Value)
        case refused(Failure)

        init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: ApprovalKey.self)
            guard object.allKeys.count == 1, let key = object.allKeys.first else { throw Failure.unreadableReply }
            switch key.stringValue {
            case "ok": self = .ok(try object.decode(Value.self, forKey: key))
            case "refused": self = .refused(try object.decode(Refused.self, forKey: key).failure)
            default: throw Failure.unreadableReply
            }
        }
    }

    private enum Refused: Decodable {
        case badRequest(part: String)
        case panicked
        case ended

        var failure: Failure {
            switch self {
            case .badRequest(let part): .badRequest(part: part)
            case .panicked: .panicked
            case .ended: .ended
            }
        }
    }

    public enum Failure: Error, ApprovalPayload, Equatable {
        case notStarted
        case badRequest(part: String)
        case panicked
        case ended
        case unreadableReply
    }

    public struct Now: Encodable, ApprovalPayload {
        /// A steady clock that advances while the phone sleeps, in milliseconds.
        public let steady: Int64
        /// The time of day in Unix milliseconds.
        public let real: Int64

        public init(steady: Int64, real: Int64) {
            self.steady = steady
            self.real = real
        }
    }

    public struct Reply: Decodable, ApprovalPayload {
        public let actions: [Action]
        /// These entries have an end. Delete each from the log if it's still the same.
        public let settledTransfers: [TransferAttempt]
        public let page: Page?
        /// The app's words for this page. Nil exactly when `page` is.
        public let words: ApprovalWords.Page?
        /// If true, keep the page from the previous reply. Otherwise a nil page means there is no open page.
        public let isSamePage: Bool
        public let wakeAt: Int64?
        public let open: OpenCard?
        public let signsFor: SignsFor?
        /// When `signsFor` is non-nil and this is false, send `Signing` even if `signsFor` has not changed.
        public let knowsWhoSigns: Bool
        public let couldTakeATap: Bool
        public let needsStanding: String?
        public let unknown: [String]
    }

    /// A yes to a computer's recovery key whose end isn't known yet. It holds names and digests, and nothing of what was signed.
    public struct TransferAttempt: Codable, Equatable, ApprovalPayload {
        /// The key of the computer that gives its recovery key away.
        public let computer: String
        public let id: String
        public let statementSha256: String
        public let envelopeSha256: String
        public let pairing: String

        public init(computer: String, id: String, statementSha256: String, envelopeSha256: String, pairing: String) {
            (self.computer, self.id, self.pairing) = (computer, id, pairing)
            (self.statementSha256, self.envelopeSha256) = (statementSha256, envelopeSha256)
        }
    }

    private struct Start: Encodable {
        let now: Now, transfers: [TransferAttempt]

        func encode(to encoder: Encoder) throws {
            try ApprovalFields(("now", now), ("transfers", transfers.map(Entry.init))).encode(to: encoder)
        }

        private struct Entry: Encodable {
            let entry: TransferAttempt
            init(_ entry: TransferAttempt) { self.entry = entry }

            func encode(to encoder: Encoder) throws {
                try ApprovalFields(("computer", entry.computer), ("id", entry.id), ("statement_sha256", entry.statementSha256),
                                   ("envelope_sha256", entry.envelopeSha256), ("pairing", entry.pairing)).encode(to: encoder)
            }
        }
    }

    private struct LeaveQuery: Encodable { let answer: UInt64, steady: Int64 }

    public struct OpenCard: Decodable, ApprovalPayload {
        public let computer: String
        public let id: String
        public let round: UInt64
    }
}

private struct ApprovalKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Uses `encode` rather than `encodeIfPresent`: a nullable field is still a required key in a request.
struct ApprovalFields: Encodable {
    let members: [(String, any Encodable)]

    init(_ members: (String, any Encodable)...) { self.members = members }

    func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: ApprovalKey.self)
        for (name, value) in members {
            try object.encode(value, forKey: ApprovalKey(stringValue: name))
        }
    }

    func tagged(_ name: String, to encoder: Encoder) throws {
        try Self.tagged(name, self, to: encoder)
    }

    static func tagged(_ name: String, _ payload: some Encodable, to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: ApprovalKey.self)
        try object.encode(payload, forKey: ApprovalKey(stringValue: name))
    }
}

extension ApprovalMachine {
    public enum Event: Encodable, ApprovalPayload {
        case open(Opening)
        case close
        case tap(Tap)
        /// The options that allow much more were folded away.
        case folded
        case fieldChanged(version: UInt64, bytes: UInt)
        case send(Tap)
        case sealed(version: UInt64, sealed: Sealed?)
        case pick(version: UInt64, section: String, thing: String, on: Bool)
        case allow(version: UInt64, length: String, things: [String])
        case `switch`(version: UInt64, thing: String, on: Bool)
        case length(version: UInt64, length: String)
        case worktrees(version: UInt64, on: Bool)
        /// The person picks a folder of the group. Nothing is answered by it.
        case chooseFolder(version: UInt64, option: String)
        case listed(Listed)
        case came(Came)
        case read(number: UInt64, end: Reading)
        case lookAgain
        case textCame(number: UInt64, end: TextEnd)
        case textWasRead(number: UInt64)
        case rowsWereRead(number: UInt64)
        case inFront(isInFront: Bool)
        case connectionEnded
        case names(Names)
        case appProof(computer: String, proof: AppProof)
        case standing(computer: String, standing: ApprovalStanding.Standing)
        case signing(Signing)
        case signed(id: UInt64, end: SignEnd, at: Int64)
        case introduced(id: UInt64, end: Introduced)
        case handed(number: UInt64, end: Handed)
        case vault(VaultNews)
        case checked(number: UInt64, end: Checked, at: Int64)
        case answered(number: UInt64, end: Answered)
        case tick

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .open(let value): try ApprovalFields.tagged("open", value, to: encoder)
            case .close: try ApprovalFields().tagged("close", to: encoder)
            case .folded: try ApprovalFields().tagged("folded", to: encoder)
            case .tap(let value): try ApprovalFields.tagged("tap", value, to: encoder)
            case .fieldChanged(let version, let bytes):
                try ApprovalFields(("version", version), ("bytes", bytes)).tagged("field_changed", to: encoder)
            case .send(let value): try ApprovalFields.tagged("send", value, to: encoder)
            case .sealed(let version, let sealed):
                try ApprovalFields(("version", version), ("sealed", sealed)).tagged("sealed", to: encoder)
            case .pick(let version, let section, let thing, let on):
                try ApprovalFields(("version", version), ("section", section), ("thing", thing), ("on", on)).tagged("pick", to: encoder)
            case .allow(let version, let length, let things):
                try ApprovalFields(("version", version), ("length", length), ("things", things)).tagged("allow", to: encoder)
            case .`switch`(let version, let thing, let on):
                try ApprovalFields(("version", version), ("thing", thing), ("on", on)).tagged("switch", to: encoder)
            case .length(let version, let length):
                try ApprovalFields(("version", version), ("length", length)).tagged("length", to: encoder)
            case .worktrees(let version, let on):
                try ApprovalFields(("version", version), ("on", on)).tagged("worktrees", to: encoder)
            case .chooseFolder(let version, let option):
                try ApprovalFields(("version", version), ("option", option)).tagged("choose_folder", to: encoder)
            case .listed(let value): try ApprovalFields.tagged("listed", value, to: encoder)
            case .came(let value): try ApprovalFields.tagged("came", value, to: encoder)
            case .read(let number, let end):
                try ApprovalFields(("number", number), ("end", end)).tagged("read", to: encoder)
            case .lookAgain: try ApprovalFields().tagged("look_again", to: encoder)
            case .textCame(let number, let end):
                try ApprovalFields(("number", number), ("end", end)).tagged("text_came", to: encoder)
            case .textWasRead(let number): try ApprovalFields(("number", number)).tagged("text_was_read", to: encoder)
            case .rowsWereRead(let number): try ApprovalFields(("number", number)).tagged("rows_were_read", to: encoder)
            case .inFront(let value): try ApprovalFields(("is_in_front", value)).tagged("in_front", to: encoder)
            case .connectionEnded: try ApprovalFields().tagged("connection_ended", to: encoder)
            case .names(let value): try ApprovalFields.tagged("names", value, to: encoder)
            case .appProof(let computer, let proof):
                try ApprovalFields(("computer", computer), ("proof", proof)).tagged("app_proof", to: encoder)
            case .standing(let computer, let standing):
                try ApprovalFields(("computer", computer), ("standing", standing)).tagged("standing", to: encoder)
            case .signing(let value): try ApprovalFields.tagged("signing", value, to: encoder)
            case .signed(let id, let end, let at): try ApprovalFields(("id", id), ("end", end), ("at", at)).tagged("signed", to: encoder)
            case .introduced(let id, let end): try ApprovalFields(("id", id), ("end", end)).tagged("introduced", to: encoder)
            case .handed(let number, let end): try ApprovalFields(("number", number), ("end", end)).tagged("handed", to: encoder)
            case .vault(let value): try ApprovalFields.tagged("vault", value, to: encoder)
            case .checked(let number, let end, let at):
                try ApprovalFields(("number", number), ("end", end), ("at", at)).tagged("checked", to: encoder)
            case .answered(let number, let end):
                try ApprovalFields(("number", number), ("end", end)).tagged("answered", to: encoder)
            case .tick: try ApprovalFields().tagged("tick", to: encoder)
            }
        }
    }

    public struct Opening: Encodable, ApprovalPayload {
        public let computer: String
        public let id: String
        public let card: Came?
        public let names: Names
        public let ownDevice: String?

        public init(computer: String, id: String, card: Came?, names: Names, ownDevice: String?) {
            self.computer = computer
            self.id = id
            self.card = card
            self.names = names
            self.ownDevice = ownDevice
        }

        public func encode(to encoder: Encoder) throws {
            try ApprovalFields(("computer", computer), ("id", id), ("card", card), ("names", names), ("own_device", ownDevice))
                .encode(to: encoder)
        }
    }

    public struct Names: Encodable, Equatable, ApprovalPayload {
        public let computer: String
        public let vaults: [VaultName]
        public let computers: Computers

        public init(computer: String, vaults: [VaultName], computers: Computers) {
            self.computer = computer
            self.vaults = vaults
            self.computers = computers
        }
    }

    public struct VaultName: Encodable, Equatable, ApprovalPayload {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct Computers: Encodable, Equatable, ApprovalPayload {
        public let thisComputer: ThisComputer
        public let thisVault: String?
        public let ownNames: [SignedCard.Place.OwnName]
        public let ownFonsos: [SignedCard.Place.OwnFonso]

        public init(thisComputer: ThisComputer, thisVault: String?, ownNames: [SignedCard.Place.OwnName], ownFonsos: [SignedCard.Place.OwnFonso]) {
            self.thisComputer = thisComputer
            self.thisVault = thisVault
            self.ownNames = ownNames
            self.ownFonsos = ownFonsos
        }

        public func encode(to encoder: Encoder) throws {
            try ApprovalFields(("this_computer", thisComputer), ("this_vault", thisVault), ("own_names", ownNames), ("own_fonsos", ownFonsos))
                .encode(to: encoder)
        }
    }

    public enum ThisComputer: Encodable, Equatable, ApprovalPayload {
        case known(id: String)
        case notKnown
    }

    public struct Tap: Encodable, ApprovalPayload {
        public let version: UInt64
        public let choices: UInt64
        public let option: String

        public init(version: UInt64, choices: UInt64, option: String) {
            self.version = version
            self.choices = choices
            self.option = option
        }
    }

    public struct Came: Encodable, ApprovalPayload {
        public let computer: String
        /// Exact UTF-8 bytes of the card JSON value, without re-encoding it.
        public let card: Data
        public let age: Age

        public init(computer: String, card: Data, age: Age) {
            self.computer = computer
            self.card = card
            self.age = age
        }
    }

    public struct Age: Encodable, ApprovalPayload {
        public let asked: Int64
        public let clockAhead: Int64?

        public init(asked: Int64, clockAhead: Int64?) {
            self.asked = asked
            self.clockAhead = clockAhead
        }

        public func encode(to encoder: Encoder) throws {
            try ApprovalFields(("asked", asked), ("clock_ahead", clockAhead)).encode(to: encoder)
        }
    }

    public struct Listed: Encodable, ApprovalPayload {
        public let computer: String
        /// Each card as sent, including cards that could not be read as approvals.
        public let cards: [Data]
        public let age: Age

        public init(computer: String, cards: [Data], age: Age) {
            self.computer = computer
            self.cards = cards
            self.age = age
        }
    }

    public struct Sealed: Encodable, ApprovalPayload {
        public let enc: String
        public let ciphertext: String

        public init(enc: String, ciphertext: String) {
            self.enc = enc
            self.ciphertext = ciphertext
        }
    }

    public enum AppProof: String, Encodable, ApprovalPayload {
        case proven
        case notProven = "not_proven"
        case notKnown = "not_known"
    }

    public enum Reading: Encodable, ApprovalPayload {
        case answered(body: Data, age: Age)
        case refused(code: String, age: Age)
        case failed
    }

    public enum TextEnd: Encodable, ApprovalPayload {
        case answered(body: Data)
        case refused(code: String)
        case failed
    }

    public enum Checked: Encodable, ApprovalPayload {
        case verified
        case cancelled
        case notPossible(why: NoCheck)
    }

    public enum Answered: Encodable, ApprovalPayload {
        case answered(body: Data, age: Age)
        case refused(code: String, message: String)
        case notSent
        case notKnown(card: Came?)

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .answered(let body, let age):
                try ApprovalFields(("body", body), ("age", age)).tagged("answered", to: encoder)
            case .refused(let code, let message):
                try ApprovalFields(("code", code), ("message", message)).tagged("refused", to: encoder)
            case .notSent: try ApprovalFields().tagged("not_sent", to: encoder)
            case .notKnown(let card): try ApprovalFields(("card", card)).tagged("not_known", to: encoder)
            }
        }
    }

    public enum NoCheck: String, Codable, ApprovalPayload {
        case noScreenLock = "no_screen_lock"
        case keyGone = "key_gone"
        case other
    }
}

extension ApprovalMachine {
    public struct SignsFor: Codable, ApprovalPayload {
        public let computer: String
        public let vault: SignedCard.VaultFirst?
        public let cardChecksToo: Bool
        /// What is signed names the pairing with the vault's computer. This phone has a key of its own for that; the approval key signs the rest.
        public let namesThePairing: Bool

        public func encode(to encoder: Encoder) throws {
            let vault = vault.map { ApprovalFields(("vault", $0.vault)) }
            try ApprovalFields(("computer", computer), ("vault", vault), ("card_checks_too", cardChecksToo),
                               ("names_the_pairing", namesThePairing)).encode(to: encoder)
        }
    }

    public struct Signing: Encodable, ApprovalPayload {
        public let about: SignsFor
        public let here: SigningHere
        public let clock: Int64?
        public let second: SecondKey

        public init(about: SignsFor, here: SigningHere, clock: Int64?, second: SecondKey) {
            self.about = about
            self.here = here
            self.clock = clock
            self.second = second
        }

        public func encode(to encoder: Encoder) throws {
            try ApprovalFields(("about", about), ("here", here), ("clock", clock), ("second", second)).encode(to: encoder)
        }
    }

    public enum SigningHere: Encodable, Equatable, ApprovalPayload {
        case ready(signer: Signer)
        case not(why: NotHere)
    }

    public struct Signer: Encodable, Equatable, ApprovalPayload {
        /// The uncompressed public key in 65 raw bytes.
        public let key: Data
        public let pairing: String?
        public let session: SignedCard.Yes.Session?

        public init(key: Data, pairing: String?, session: SignedCard.Yes.Session?) {
            self.key = key
            self.pairing = pairing
            self.session = session
        }

        public func encode(to encoder: Encoder) throws {
            try ApprovalFields(("key", key), ("pairing", pairing), ("session", session)).encode(to: encoder)
        }
    }

    public enum NotHere: Codable, Equatable, ApprovalPayload {
        case preparing
        case noScreenLock
        case notAccepted
        case notAcceptedAtTheVault
        case vaultTakesNoPhones
        case vaultRefusesThisPhone
        case vaultWantsAWord(phone: String)
        case vaultIsElsewhere
        case vaultIsAway
    }

    public enum SecondKey: Encodable, ApprovalPayload {
        case not
        case new(key: Data)
        case known(key: Data)
    }

    public enum SignEnd: Encodable, Equatable, ApprovalPayload {
        case signature(bytes: Data)
        case cancelled
        case notPossible(why: NoCheck)
        case keyGone
    }

    public enum Introduced: String, Encodable, ApprovalPayload {
        case taken
        case notTaken = "not_taken"
    }

    public enum Handed: String, Encodable, ApprovalPayload {
        case kept
        case notSent = "not_sent"
        case notKnown = "not_known"
    }

    public struct VaultNews: Encodable, ApprovalPayload {
        public let computer: String
        public let id: String
        public let round: UInt64
        public let stage: VaultStage

        public init(computer: String, id: String, round: UInt64, stage: VaultStage) {
            self.computer = computer
            self.id = id
            self.round = round
            self.stage = stage
        }
    }

    public enum VaultStage: Codable, ApprovalPayload {
        case asking
        case unsure
        case telling
        case allowed(leftOut: [LeftOut], heard: Bool)
        case notAllowed(granted: [String], refused: [LeftOut])
        /// The vault's verbatim code. Its protocol allows codes this library does not yet know.
        case refused(code: String)
        case mayBeAllowed
        case needsAnotherYes
        case tooLate
    }

    public struct LeftOut: Codable, ApprovalPayload {
        public let request: String
        public let code: String

        public init(request: String, code: String) {
            self.request = request
            self.code = code
        }
    }

    public enum Action: Decodable, ApprovalPayload {
        case seal(version: UInt64, publicKey: Data, info: Data, maxBytes: UInt)
        case read(number: UInt64, call: Call)
        case openText(number: UInt64, call: Call)
        case showText(number: UInt64, paragraphs: [Paragraph])
        case check(number: UInt64, words: ApprovalWords.Prompt)
        case endCheck(number: UInt64)
        /// Without words nothing may be signed: what the signature would allow can't be said to the person.
        case sign(id: UInt64, words: ApprovalWords.Prompt?, bytes: Data)
        case signByTap(id: UInt64, key: Data, bytes: Data)
        case introduce(id: UInt64, key: Data, statement: Data, signature: Data)
        case endSign(id: UInt64)
        case toTheVault(number: UInt64, computer: String, id: String, round: UInt64, vault: String?, call: VaultCalls.Call,
                        params: String, requests: [String], allOrNothing: Bool, answer: String, tapped: Int64, until: Int64)
        case note(note: Note)
        /// `transfer` has to stand on the disk before the answer leaves. Without it on the disk, the answer ends as not sent.
        case answer(number: UInt64, call: Call, until: Int64, sealed: Bool, sealedAfterCheck: Bool, transfer: TransferAttempt?)
    }

    public struct Call: Decodable, ApprovalPayload {
        public let computer: String
        public let service: String
        public let operation: String
        /// Exact JSON text to send. Do not decode and re-encode it.
        public let params: String
    }

    public enum Note: Decodable, ApprovalPayload {
        case cannotBeWritten
        case wrongSignature(why: WrongSignature)
    }

    public enum WrongSignature: String, Decodable, ApprovalPayload {
        case otherKey = "other_key"
        case otherWay = "other_way"
        case wrong
    }
}

extension ApprovalMachine {
    /// Words supplied on the card. Show them as plain text, never as links or markup.
    public struct CardText: Decodable, Equatable, ApprovalPayload {
        public let text: String
        public let at: At

        /// Whether a translation can stand for it. `ApprovalWords.Page.card` has those of a `card` text under its path.
        public enum At: Decodable, Equatable, ApprovalPayload {
            case card(path: String)
            /// An English sentence, or a part of one, without a place of its own on the card.
            case piece
            /// It's in no language, such as a command, a path or a name.
            case asWritten
        }
    }

    public struct Page: Decodable, ApprovalPayload {
        public let id: String
        public let version: UInt64
        public let choices: UInt64
        public let state: State
        public let place: Place
        public let who: Who?
        public let what: What?
        public let end: End
        public let continueUntil: Int64?
        public let silence: Silence
        public let sections: [Choosing]
        public let ticksAllow: TicksAllow?
        public let text: ToRead?
        public let programs: Programs?
        public let hasLookalikes: Bool
        public let options: [Offer]
        public let onlyDecline: OnlyDecline?
        public let signed: Signed?
        public let line: Line?
        public let keyNote: ApprovalStanding.Note?
    }

    public enum State: Decodable, ApprovalPayload {
        case looking
        case away
        case open(without: Without?)
        case checking(option: String)
        case sending(option: String)
        case signing(length: String)
        case givesWay
        case atTheVault(stage: AtVault)
        case unsure
        case notKnown
        case over
        case settled(settled: Settled)
        case unreadable
        case gone(why: Gone)
        case hasItsOwnPage
    }

    public enum AtVault: String, Decodable, ApprovalPayload {
        case asking, unsure, telling
        case notHeard = "not_heard"
        case mayBeAllowed = "may_be_allowed"
    }

    public enum Without: String, Decodable, ApprovalPayload {
        case onlyInforms = "only_informs"
        case elsewhere
        case keyNotListed = "key_not_listed"
    }

    public enum Gone: String, Decodable, ApprovalPayload {
        case notThere = "not_there"
        case fonsoDecides = "fonso_decides"
    }

    public struct Settled: Decodable, ApprovalPayload {
        public let how: Ending
        public let by: By
        public let at: Int64?
        public let lasting: [ChoiceGrants.Line]
        public let outcome: Outcome?
        public let replacedBy: String?
    }

    public enum Ending: Decodable, ApprovalPayload {
        case allowed(option: CardText?)
        case declined(option: CardText?)
        case unclear(option: CardText?)
        case expired
        case withdrawn
        case accessAdded
        /// The person stopped the Fonso that had asked.
        case personStopped
        /// The yes to a recovery key was taken down. It says nothing about whether the key has arrived.
        case approvalRecorded
    }

    public enum By: String, Decodable, ApprovalPayload {
        case thisPhone = "this_phone"
        case anotherDevice = "another_device"
        case somebody, fonso, nobody
    }

    public enum Outcome: Decodable, ApprovalPayload {
        case done
        /// The one who asked can still report it. The rules end this by the clock.
        case awaited
        case notDone(reason: String?)
        case notKnown
        case other(word: String)
    }

    public enum Place: Decodable, ApprovalPayload {
        case on(computer: String)
        case everyComputer(askedOn: String)
    }

    public enum Who: Decodable, ApprovalPayload {
        case fonso(fonso: Fonso)
        case worker(of: Fonso, title: CardText?)
        case quickSession(project: CardText?)
        case program(name: CardText)
        case notNamed
    }

    public struct Fonso: Decodable, ApprovalPayload {
        public let id: String
        public let name: String?
        public let needsID: Bool
    }

    public enum End: Decodable, ApprovalPayload {
        case never
        case at(steady: Int64)
        case notKnown
    }

    public enum Silence: Decodable, ApprovalPayload {
        case words(text: CardText)
        case option(option: CardText)
        case notSaid
    }

    public struct Choosing: Decodable, ApprovalPayload {
        public let section: Section
        public let chosen: [String]
        /// How each thing of the section stands, in the same order. The ticks are drawn from here, because what is allowed only through the
        /// thing that it lies in isn't among `chosen`.
        public let rows: [Ticked]
        public let fits: Bool
    }

    public struct Ticked: Decodable, Equatable, ApprovalPayload {
        public let mark: Mark
        public let canChange: Bool
        public let noLongerFollows: Bool
    }

    public enum Mark: String, Decodable, ApprovalPayload {
        case off, partly, on, through

        /// Whether it's allowed as it stands. A tap then takes it out.
        public var isOn: Bool { self == .on || self == .through }
    }

    public struct Section: Decodable, ApprovalPayload {
        public let key: String
        public let label: CardText
        public let itemNoun: String?
        public let min: UInt64
        public let max: UInt64
        public let options: [Thing]
        public let signsGrants: Bool
    }

    public struct Thing: Decodable, ApprovalPayload {
        public let id: String
        /// What it's called where it stands alone.
        public let label: CardText
        /// What its row says.
        public let title: CardText
        public let detail: CardText?
        /// The thing that it lies in, such as a mailbox's account.
        public let within: String?
        public let staysOut: Bool
        public let more: UInt64?
    }

    public struct Offer: Decodable, ApprovalPayload {
        public let id: String
        public let label: CardText
        public let detail: CardText?
        public let allows: Bool
        public let isDangerous: Bool
        public let takesTwoTaps: Bool
        public let isArmed: Bool
        public let needsCheck: Bool
        public let thenATapIsEnough: Bool
        public let signs: Signs?
        public let pale: Pale?
        public let isReady: Bool
        public let waitsForTheEnd: Bool
    }

    public enum OnlyDecline: String, Decodable, ApprovalPayload {
        case notBuilt = "not_built"
        case unknownKind = "unknown_kind"
        case unknownChoice = "unknown_choice"
        case notReadable = "not_readable"
        case hiddenCharacters = "hidden_characters"
        case input
        case noDecline = "no_decline"
        case noComputerName = "no_computer_name"
        case appNotProven = "app_not_proven"
    }

    public enum Line: Decodable, ApprovalPayload {
        case changed
        case choicesGone(names: [CardText], more: UInt)
        case replaced
        case textChanged
        case wrongChoices(section: String)
        case nothingApproved
        case confirmationNowNeeded
        case noCheck(why: NoCheck)
        case notOffered
        case phoneNotAccepted
        /// The computer refused a yes from this phone. A no still counts.
        case yesNotAccepted
        case notAnswered
        case notSent
        case signed(line: SignedLine)
    }

    public struct What: Decodable, ApprovalPayload {
        public let kind: Kind
        public let title: CardText?
        public let prompt: CardText?
        public let target: Target?
        public let command: Command?
        public let tool: Tool?
        public let note: CardText?
        public let facts: [Fact]
        public let explanation: Labeled?
        public let changes: Labeled?
        public let warnings: [CardText]
        public let comparison: Comparison?
        public let capabilities: [Fact]
        public let preview: Labeled?
        public let source: Source?
        public let dryRun: DryRun?
        public let field: Field?
        public let hasSignIn: Bool
        /// What a request to spend on generated media is about. The card's own title, prompt, facts and labels are empty then, so the page
        /// says it in the app's words.
        public let media: Media?
        /// Whose limit an ordinary card of the Spending Tracker is about. The ids only find names.
        public let spending: SpendingFor?
    }

    public struct SpendingFor: Decodable, Equatable, ApprovalPayload {
        public let agentID: String?
        public let projectID: String?
        public let credentialID: String?
    }

    public struct Media: Decodable, ApprovalPayload {
        public let agentID: String
        public let projectID: String?
        public let workspaceID: String?
        public let requestID: String?
        public let kind: MediaKind
        public let output: CardText
        public let provider: CardText
        public let model: CardText
        public let estimateNanos: UInt64
        /// What is set aside at most. When it's missing, that's the estimate.
        public let maximumNanos: UInt64?
        public let reason: MediaReason
        /// The rule that decided to ask, for `ruleAsk` and `allowance`.
        public let rule: MediaRule?
        public let allowances: [MediaRule]
        public let limits: [MediaLimit]
    }

    public enum MediaKind: String, Decodable, ApprovalPayload {
        case image, video, speech, transcription, music
    }

    public enum MediaReason: String, Decodable, ApprovalPayload {
        case defaultAsk = "default_ask"
        case ruleAsk = "rule_ask"
        case allowance, limit
    }

    public struct MediaRule: Decodable, ApprovalPayload {
        public let ruleID: String
        public let scope: String
        public let id: String?
        public let covers: String
        public let mode: String
        public let period: String?
        public let limitNanos: UInt64?
        public let spentNanos: UInt64?
        public let remainingNanos: UInt64?
    }

    public struct MediaLimit: Decodable, ApprovalPayload {
        public let scope: String
        public let id: String?
        public let period: String
        public let limitNanos: UInt64
        public let spentNanos: UInt64?
        public let remainingNanos: UInt64
        public let resetsAtMs: UInt64?
        /// Members that this version doesn't know, as JSON. A change of them makes it another request.
        public let extensions: String?
    }

    public struct Field: Decodable, ApprovalPayload {
        public let version: UInt64
        public let label: CardText
        public let requester: CardText?
        public let maxBytes: UInt
        public let state: FieldState
        public let cleared: Bool
    }

    public enum FieldState: String, Decodable, ApprovalPayload {
        case empty, ready
        case tooLong = "too_long"
    }

    public enum Kind: Decodable, ApprovalPayload {
        case consent, toolPermission, macosPermission, sandboxEscape, install, flowDecision, permission, settings, secretUse
        case vaultAccess, recoveryFile, recoveryTransfer
        case other(word: String)
    }

    public struct Target: Decodable, ApprovalPayload {
        public let kind: String
        public let label: CardText
        public let id: String?
        /// The headline names it already, as in "Let Cedar use Editor?".
        public let isNamed: Bool
    }

    public struct Command: Decodable, ApprovalPayload {
        public let text: CardText
        public let folder: CardText
        public let shell: CardText
        public let marked: CommandParts
        public let level: String
        public let keepsRunning: Bool
        public let reason: CardText
        public let note: CardText?
    }

    public struct CommandParts: Decodable, ApprovalPayload {
        public let lines: [Paragraph]
        public let folder: Paragraph
        public let shell: Paragraph
    }

    public struct Tool: Decodable, ApprovalPayload {
        public let command: CardText?
        public let paths: [CardText]
        public let covers: CardText?
    }

    public struct Fact: Decodable, ApprovalPayload {
        public let label: CardText
        public let value: CardText
    }

    public struct Labeled: Decodable, ApprovalPayload {
        public let label: CardText
        public let text: CardText
    }

    public struct Comparison: Decodable, ApprovalPayload {
        public let against: CardText
        public let note: CardText?
        public let rows: [Difference]
    }

    public struct Difference: Decodable, ApprovalPayload {
        public let label: CardText
        public let change: Change
    }

    public enum Change: Decodable, ApprovalPayload {
        case changed(before: CardText?, after: CardText)
        case added(text: CardText)
        case removed(text: CardText)
        case other(texts: [CardText])
    }

    public struct Source: Decodable, ApprovalPayload {
        public let language: String
        public let text: CardText
    }

    public struct DryRun: Decodable, ApprovalPayload {
        public let summary: CardText
        public let would: [CardText]
        public let problems: [CardText]
    }
}

extension ApprovalMachine {
    public struct Signs: Decodable, ApprovalPayload {
        public let choice: ForGood?
        public let rows: Rows?
    }

    public struct ForGood: Decodable, Equatable, ApprovalPayload {
        public let section: String?
        public let lines: [ChoiceGrants.Line]
        public let permission: SignedCard.Permission
        public let lasts: SignedCard.Lasts
    }

    public struct Rows: Decodable, Equatable, ApprovalPayload {
        public let id: UInt64
        public let onASheet: Bool
        public let wasRead: Bool
    }

    public enum Pale: Decodable, Equatable, ApprovalPayload {
        case cannotBeSigned(why: SignedCard.OnlyNo)
        case computerTooOld
        case notReadYet
        case notHere(why: NotHere)
    }

    public enum TicksAllow: Decodable, Equatable, ApprovalPayload {
        case reading
        case these(permissions: [ForGood])
        case notRead
        case cannotBeSigned(why: SignedCard.OnlyNo)
    }

    public struct ToRead: Decodable, ApprovalPayload {
        public let label: CardText
        public let `is`: TextIs
    }

    public enum TextIs: Decodable, ApprovalPayload {
        case opening
        case here(text: UInt64, wasRead: Bool)
        case failed
        case notOnThisPhone
    }

    public struct Paragraph: Decodable, ApprovalPayload {
        public let parts: [Part]
    }

    public enum Part: Decodable, ApprovalPayload {
        case words(text: String)
        case code(text: String)
        case lookalike(text: String)
    }

    public struct Programs: Decodable, ApprovalPayload {
        public let project: CardText
        public let markedProject: Paragraph
        public let programs: [CardText]
        public let markedPrograms: [Paragraph]
        public let worktrees: Worktrees?
        public let are: ProgramsAre
    }

    public struct Worktrees: Decodable, ApprovalPayload {
        public let folders: [CardText]
        public let markedFolders: [Paragraph]
        public let isTicked: Bool
    }

    public enum ProgramsAre: String, Decodable, ApprovalPayload {
        case offered
        case notVisible = "not_visible"
        case notPlain = "not_plain"
        case allowed
    }

    public struct Signed: Decodable, ApprovalPayload {
        public let facts: SignedCard.Facts?
        public let onlyNo: [SignedCard.OnlyNo]
        public let saysItself: SaysItself?
        public let changes: [ChangeRow]
        public let noDoes: NoDoes
        public let things: [Switch]
        public let lengths: [SignedCard.Choice]
        public let length: String?
        public let yes: Yes?
        public let noYes: NoYes?
        public let vault: VaultPlace?
    }

    public struct SaysItself: Decodable, ApprovalPayload {
        public let title: CardText?
        public let explanation: Labeled?
        public let changes: Labeled?
        public let warnings: [CardText]
        public let comparison: Comparison?
        public let capabilities: [Fact]
        public let preview: Labeled?
        public let source: Source?
        public let dryRun: DryRun?
        public let facts: [Fact]
    }

    public struct Switch: Decodable, ApprovalPayload {
        public let id: String?
        public let isOn: Bool
        public let staysOff: StaysOff?
        public let leftOut: String?
        /// A box belongs beside it. Without this, an empty box would say that a yes could still follow.
        public let canChange: Bool
    }

    public enum StaysOff: Decodable, ApprovalPayload {
        case cannotBeAllowed(why: SignedCard.OnlyNo)
        case over
    }

    public struct Yes: Decodable, ApprovalPayload {
        public let choice: SignedCard.Choice
        public let things: [String]
        public let isArmed: Bool
    }

    public enum NoYes: Decodable, ApprovalPayload {
        case onlyNo
        case wordsNotReadable
        case noComputerName
        case vaultRefused(code: String)
        case requestOver
        case computerTooOld
        case notReadYet
        case notHere(why: NotHere)
        case nothingOn(why: SignedCard.NothingOn)
    }

    public struct VaultPlace: Decodable, ApprovalPayload {
        public let id: String?
        public let name: String?
    }

    public struct ChangeRow: Decodable, ApprovalPayload {
        public let change: UInt
        public let loosens: Bool
        public let words: ChangeWords?
        public let changedBy: ChangedBy?
    }

    /// Who changed a setting, as far as its computer knows. Nobody signed it.
    public struct ChangedBy: Decodable, ApprovalPayload {
        public let authors: [Author]
        /// Somebody else had a part in it, too, or nobody knows who it was.
        public let others: Bool
    }

    public struct Author: Decodable, ApprovalPayload {
        public let who: Who
        /// The file changed while a command of theirs ran, and nobody knows more than that.
        public let byCommand: Bool
        public let wrote: CardText?
    }

    /// What a no does to the settings file.
    public enum NoDoes: String, Decodable, ApprovalPayload {
        case putsBack = "puts_back"
        case leavesTheFile = "leaves_the_file"
        /// The computer doesn't say it.
        case notSaid = "not_said"
        case notKnown = "not_known"
    }

    public struct ChangeWords: Decodable, ApprovalPayload {
        public let module: [Part]
        public let title: [Part]
        public let from: [Part]
        public let to: [Part]
    }

    public enum SignedLine: Decodable, ApprovalPayload {
        case changedMeanwhile
        case wrongSignature
        case cannotBeWritten
        case time(timing: SignedCard.Timing)
        case notVerified
        case tapNotSetUp
        case vaultNotAllowed(granted: [String], refused: [LeftOut])
        case vaultRefused(code: String)
        case vaultNotReached
    }
}
