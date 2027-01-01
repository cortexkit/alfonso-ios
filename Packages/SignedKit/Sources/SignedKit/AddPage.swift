import Foundation
import SignedCore

/// The page on which a person adds a new computer, and the card about one that another device added. All Alfonso apps share what stands there,
/// its words, and what the app does next (the crate `add-computer-page` of github.com/cortexkit/alfonso-rules).
///
/// Hand in everything that happens, carry out the orders of the ``Turn`` in their sequence, and draw its page. Keep this until
/// ``Turn/isOver``, also when the page is closed. Its calls must not overlap.
public final class AddPage {
    private let core: OpaquePointer
    private let zone: TimeZone
    public let first: Turn

    public enum What: Encodable, ApprovalPayload {
        case fresh
        /// Goes on with what ``Order/store(number:request:text:)`` gave before a restart. Send ``Event/woke`` at once.
        case kept(text: String)
        /// A computer that another device added. Of the events only a press, ``Event/closed``, ``Event/standing(number:standing:)``,
        /// ``Event/takenBack(number:taken:)``, ``Event/removedElsewhere(request:)`` and ``Event/woke`` do something then.
        case added(request: String, name: String, by: String?, worksAt: Int64?)
    }

    public init(_ what: What, languages: [String], tablet: Bool, camera: Bool, now: Date, zone: TimeZone = .current) throws(Refusal) {
        struct Start: Encodable { let what: What, languages: [String], tablet: Bool, camera: Bool, clock: Clock }
        let request = try Bridge.encode(Start(what: what, languages: languages, tablet: tablet, camera: camera, clock: Clock(now, zone)))
        let (core, first): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_add_page_new($0, $1, reply) }
        }
        guard let core else { throw .unreadableReply }
        self.core = core
        self.zone = zone
        do { self.first = try first.get() } catch { rules_add_page_free(core); throw error }
    }

    deinit { rules_add_page_free(core) }

    /// `at` is the clock that nobody can set and that goes on while the phone sleeps, in milliseconds.
    public func handle(_ event: Event, at: UInt64, now: Date) throws(Refusal) -> Turn {
        struct Request: Encodable { let at: UInt64, clock: Clock, event: Event }
        let request = try Bridge.encode(Request(at: at, clock: Clock(now, zone), event: event))
        let turn: Result<Turn, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_add_page_handle(core, $0, $1, reply) }
        }.1
        return try turn.get()
    }

    /// How the text in the field looks, and whether it's a whole code. Ask on each letter.
    public func typed(_ text: String) -> Typed? {
        struct Question: Encodable { struct Text: Encodable { let text: String }; let typed: Text }
        guard let request = try? Bridge.encode(Question(typed: .init(text: text))) else { return nil }
        let typed: Result<Typed, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_add_page_ask(core, $0, $1, reply) }
        }.1
        return try? typed.get()
    }

    /// When the next code can be tried, or nil if one can be at once. `begun` has the beginning of each exchange that didn't lead to a computer.
    public static func waitUntil(begun: [Int64], now: Int64) throws(Refusal) -> Int64? {
        struct Until: Decodable { let until: Int64? }
        let until: Until = try info(.waitUntil(begun: begun, now: now))
        return until.until
    }

    /// Stands below a new computer in the list, until somebody has pressed “Continue” on it.
    public static func pressContinueThere(languages: [String]) -> SharedSentence? { try? info(.pressThere(languages: languages)) }

    /// The page that leads to the one for a new computer.
    public struct Before: Decodable, Sendable {
        /// How a computer shows its code.
        public let text: SharedSentence
        /// What stands on the other computer's screen of it.
        public let names: [SharedSentence]
        public let button: SharedSentence
    }

    public static func before(languages: [String]) -> Before? { try? info(.before(languages: languages)) }

    public enum Afterwards: String, Decodable, Sendable {
        /// Ask again with the next reading of the account's list.
        case keepLooking = "keep_looking"
        /// The computer stays paired with this phone, and nobody has to look after it any more.
        case letGo = "let_go"
        case takeOut = "take_out"
    }

    /// What to do with a computer that was taken in and that hasn't joined the account yet. If a day is over and the list has no row for it, look
    /// into the account's signed list of devices first: it's `joined` if it stands there, and `cancelled` if it doesn't.
    public static func afterwards(_ standing: Standing, takenInMsAgo: UInt64) throws(Refusal) -> Afterwards {
        struct Says: Decodable { let what: Afterwards }
        let says: Says = try info(.afterwards(standing: standing, takenInMsAgo: takenInMsAgo))
        return says.what
    }

    private enum Info: Encodable {
        case waitUntil(begun: [Int64], now: Int64), pressThere(languages: [String]), before(languages: [String]), afterwards(standing: Standing, takenInMsAgo: UInt64)
    }

    private static func info<Says: Decodable>(_ question: Info) throws(Refusal) -> Says {
        let request = try Bridge.encode(question)
        let says: Result<Says, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_add_page_info($0, $1, reply) }
        }.1
        return try says.get()
    }

    /// How far the clock is ahead of Greenwich, for the few times on the page: they lie at most a day away.
    private struct Clock: Encodable {
        struct Turn: Encodable { let from: Int64, seconds: Int32 }
        let now: Int64, turns: [Turn]

        init(_ now: Date, _ zone: TimeZone) {
            func turn(_ at: Date) -> Turn {
                Turn(from: Int64((at.timeIntervalSince1970 * 1_000).rounded(.down)), seconds: Int32(zone.secondsFromGMT(for: at)))
            }
            let first = now - 3 * 86_400
            self.now = turn(now).from
            turns = [turn(first)] + (zone.nextDaylightSavingTimeTransition(after: first).map { [turn($0)] } ?? [])
        }
    }

    // MARK: What stands there

    public struct Typed: Decodable, Equatable, ApprovalPayload { public let canContinue: Bool, inGroups: String }

    public struct Turn: Decodable, Equatable, ApprovalPayload {
        /// To be carried out in this sequence.
        public let `do`: [Order]
        public let page: Page
        /// When to send ``Event/woke`` at the latest, on the clock that `at` is from. It can be over already.
        public let wakesAt: UInt64?
        /// Nothing is left to do, also in the background.
        public let isOver: Bool
        /// The card about a computer that another device added can be away while that one is still being taken back.
        public let isShown: Bool
    }

    public struct Page: Decodable, Equatable, ApprovalPayload {
        public enum Ground: String, Decodable, Sendable { case usual, warning }
        public enum Field: String, Decodable, Sendable { case scanner, digits }

        public struct Row: Decodable, Equatable, ApprovalPayload {
            /// The computer's key as the app gave it. Nil is this phone.
            public let computer: String?
            public let name: SharedSentence
            public let says: SharedSentence?
        }

        public struct Button: Decodable, Equatable, ApprovalPayload {
            public enum Look: String, Decodable, Sendable { case strong, plain, red }

            /// What it does. ``continue``: the app sends ``Event/typed(text:)`` with the field's text instead of the press.
            public enum Press: String, Decodable, Sendable {
                case typeInstead = "type_instead", typeCode = "type_code", openSettings = "open_settings", `continue`, cancel
                case add, connect, addAnyway = "add_anyway", connectAnyway = "connect_anyway"
                case pressAgainToAdd = "press_again_to_add", pressAgainToConnect = "press_again_to_connect", dontAdd = "dont_add", notNow = "not_now"
                case close, done, remove, open, scanAgain = "scan_again", typeAgain = "type_again"
                case openComputers = "open_computers", signIn = "sign_in", notMe = "not_me"
            }

            /// For ``Event/pressed(button:)``. A button of another page never has the same one.
            public let number: UInt64
            public let press: Press
            public let label: SharedSentence
            public let look: Look
            public let works: Bool
            /// The system checks the person after the press, so the app draws its sign for that.
            public let checks: Bool
        }

        public let ground: Ground
        public let title: SharedSentence
        public let strong: SharedSentence?
        public let texts: [SharedSentence]
        public let field: Field?
        public let heading: SharedSentence?
        public let rows: [Row]
        public let below: [SharedSentence]
        /// Right above the buttons, where a place is always kept free for it.
        public let note: SharedSentence?
        public let main: Button?
        public let second: Button?
    }

    // MARK: What the app does

    /// What the person says yes to.
    public struct Decision: Decodable, Equatable, ApprovalPayload {
        public let request: String
        /// As the new computer calls itself, before it was cleaned for the eye.
        public let name: String
        public let onlyConnects: Bool
        public let fromOtherNetwork: Bool
        /// The keys of the computers that stand on the page.
        public let computers: [String]
        public let replaces: String?
    }

    /// Each number comes back with the answer.
    public enum Order: Decodable, Equatable, ApprovalPayload {
        case lookUp(number: UInt64, digits: String)
        case exchange(number: UInt64, scanned: Bool, code: String)
        case prepare(number: UInt64, request: String, fromOtherNetwork: Bool)
        case check(number: UInt64, decision: Decision)
        case store(number: UInt64, request: String, text: String)
        case send(number: UInt64, decision: Decision)
        case awaitReceipt(number: UInt64, request: String)
        case approve(number: UInt64, request: String)
        case handOut(number: UInt64, request: String)
        case takeBack(number: UInt64, request: String)
        case readAdds(number: UInt64, request: String)
        case decline(number: UInt64, request: String?)
        /// The new computer is one of this phone's own from now on. Can come twice.
        case takeIn(request: String)
        /// It isn't, or not any more. Can come twice, and without ``takeIn(request:)`` before it.
        case takeOut(request: String)
        case forget(request: String)
        case close, openSettings, openComputers, signIn
        case openComputer(request: String)
        case openRemoval(request: String)
        /// Go on with the app's own pairing: this is the code of a computer that has Alfonso already, whole and as it was read.
        case pairInstead(code: String)
    }

    // MARK: What happened

    public enum Event: Encodable, ApprovalPayload {
        /// Only this lets a time run out, so an app that has slept hands in the answers that came meanwhile first.
        case woke
        /// The phone has a network again.
        case online
        case scanned(text: String)
        case typed(text: String)
        case cameraForbidden, cameraAllowed
        case pressed(button: UInt64)
        case closed
        case found(number: UInt64, found: Found)
        case exchanged(number: UInt64, exchanged: Exchanged)
        case network(number: UInt64, network: Network)
        case paired(computers: [Computer])
        case prepared(number: UInt64, came: Came)
        case checked(number: UInt64, checked: Checked)
        case stored(number: UInt64, stored: Bool)
        case sent(number: UInt64, came: Came)
        case receipt(number: UInt64, receipt: Receipt)
        case approved(number: UInt64, approved: Approved)
        case handedOut(number: UInt64, came: Came)
        case takenBack(number: UInt64, taken: TakenBack)
        case declined(number: UInt64, came: Came)
        case standing(number: UInt64, standing: Standing)
        case links(request: String, links: [Link])
        /// Somebody has pressed “Continue” on the new computer.
        case continued(request: String)
        case removedElsewhere(request: String)
    }

    /// `error` is the service's own word, and `until` when it lets the phone try again.
    public enum Came: Encodable, Equatable, Sendable { case through, refused(error: String, until: Int64?), noAnswer }
    /// Which side is too old for the other.
    public enum Side: String, Encodable, Sendable { case here, there }

    public enum Found: Encodable, Equatable, Sendable {
        case taken(request: String, endsIn: UInt64)
        case tooOld(side: Side)
        case tooManyWrong(until: Int64?)
        case refused(error: String, until: Int64?)
        case noAnswer
    }

    public enum Member: String, Encodable, Sendable { case new, here, elsewhere }

    /// The service's words, but `country` is the country's name.
    public struct Network: Encodable, Equatable, Sendable {
        public let kind: String?, city: String?, country: String?
        public init(kind: String?, city: String?, country: String?) { (self.kind, self.city, self.country) = (kind, city, country) }
    }

    public enum Exchanged: Encodable, Equatable, Sendable {
        case met(name: String, member: Member, network: Network?)
        case noMatch
        case tooOld(side: Side)
        case tooManyWrong(until: Int64?)
        case refused(error: String, until: Int64?)
        case noAnswer
    }

    /// A computer that this phone has.
    public struct Computer: Encodable, Equatable, Sendable {
        public let key: String, name: String, onNow: Bool, sameMachine: Bool, takesYes: Bool
        public init(key: String, name: String, onNow: Bool, sameMachine: Bool, takesYes: Bool) {
            (self.key, self.name, self.onNow, self.sameMachine, self.takesYes) = (key, name, onNow, sameMachine, takesYes)
        }
    }

    public enum Checked: Encodable, Equatable, Sendable { case passed, cancelled, refused(error: String, until: Int64?), noAnswer, noScreenLock }
    public enum Receipt: String, Encodable, Sendable { case stored, accountNotAccepted = "account_not_accepted", storage, expired }

    public enum Approved: Encodable, Equatable, Sendable {
        case added(worksAt: Int64, worksIn: UInt64)
        case takenBack, expired
        case refused(error: String, until: Int64?)
        case notSent, noAnswer
    }

    public enum TakenBack: Encodable, Equatable, Sendable {
        case done, joined, stopped, noScreenLock, refused(error: String, until: Int64?), noAnswer
        /// Nothing was signed yet, and not because the person stopped it.
        case notSent
    }

    public enum Standing: Encodable, Equatable, Sendable {
        /// The row's `state` in the account's list, or nil if the list has none.
        case row(state: String?)
        case refused(error: String, until: Int64?)
        case noAnswer
    }

    /// How the new computer stands with one of the others, or with this phone if `key` is nil.
    public struct Link: Encodable, Equatable, Sendable {
        public enum Stands: Encodable, Equatable, Sendable {
            case connected, needsUpdate
            /// The words of that computer or of the service.
            case told(state: String, why: String?, at: Int64?)
        }

        public let key: String?, stands: Stands
        public init(key: String?, stands: Stands) { (self.key, self.stands) = (key, stands) }
    }
}
