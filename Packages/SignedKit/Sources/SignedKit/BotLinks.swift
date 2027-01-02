import Foundation
import SignedCore

/// A Fonso's Bot links. The shared rules decide what it says and what happens next.
/// Calls on a handle must not overlap. Carry out a returned send once, then give its answer back to the same handle.
public final class BotLinks: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let core: OpaquePointer
    private let zone: TimeZone

    public var description: String { "BotLinks" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(_ fonso: Fonso, languages: [String], zone: TimeZone = .current) throws(Refusal) {
        struct Start: Encodable, ApprovalPayload { let fonso: Fonso, languages: [String] }
        let request = try Bridge.encode(Start(fonso: fonso, languages: languages))
        let (made, reply): (OpaquePointer?, Result<Reply<Bool>, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_bot_links_new($0, $1, reply) }
        }
        do { _ = try reply.get() } catch { rules_bot_links_free(made); throw error }
        guard let made else { throw .unreadableReply }
        core = made
        self.zone = zone
    }

    deinit { rules_bot_links_free(core) }

    public func said(github: Heard, chats: Heard) throws(Refusal) {
        let _: Bool? = try handle(.said(github: github, chats: chats))
    }

    /// Nil means the requested page is no longer available.
    public func draw(_ what: Drawing, now: Date) throws(Refusal) -> Drawn? {
        try handle(.draw(what: what, clock: Clock(now, zone)))
    }

    public func press(_ number: UInt64, labels: [String] = []) throws(Refusal) -> Press? {
        try handle(.press(number: number, labels: labels))
    }

    /// `at` is the steady clock, in milliseconds. If a reply was lost, read Chat Bots again and give it to `said` first.
    public func answered(_ number: UInt64, _ answer: Answer, at: Int64) throws(Refusal) -> Outcome? {
        try handle(.answered(number: number, answer: answer, at: at))
    }

    public func saved(_ number: UInt64, entry: Saved?) throws(Refusal) -> Send? {
        try handle(.saved(number: number, entry: entry))
    }

    /// After the connection attempt has ended, give the latest list to `said` before asking to take the key back.
    public func left(_ number: UInt64) throws(Refusal) -> Send? {
        try handle(.left(number: number))
    }

    public func giveTo(_ id: String, other: Fonso) throws(Refusal) -> Question? {
        try handle(.giveTo(id: id, other: other))
    }

    private func handle<T: Decodable & Sendable>(_ event: Event) throws(Refusal) -> T? {
        let request = try Bridge.encode(event)
        let reply: Result<Reply<T>, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_bot_links_handle(core, $0, $1, reply) }
        }.1
        return try reply.get().value
    }

    struct Reply<T: Decodable & Sendable>: Decodable, ApprovalPayload {
        let value: T?
    }

    private enum Event: Encodable, ApprovalPayload {
        case said(github: Heard, chats: Heard)
        case draw(what: Drawing, clock: Clock)
        case press(number: UInt64, labels: [String])
        case answered(number: UInt64, answer: Answer, at: Int64)
        case saved(number: UInt64, entry: Saved?)
        case left(number: UInt64)
        case giveTo(id: String, other: Fonso)
    }

    private struct Clock: Encodable, Sendable {
        struct Turn: Encodable, Sendable { let from: Int64, seconds: Int32 }
        let now: Int64
        let turns: [Turn]

        init(_ now: Date, _ zone: TimeZone) {
            func turn(_ at: Date) -> Turn {
                Turn(from: Int64((at.timeIntervalSince1970 * 1_000).rounded(.down)), seconds: Int32(zone.secondsFromGMT(for: at)))
            }
            // A person can have written yesterday across a time-zone offset change.
            let first = now - 3 * 86_400
            self.now = turn(now).from
            turns = [turn(first)] + (zone.nextDaylightSavingTimeTransition(after: first).map { [turn($0)] } ?? [])
        }
    }

    public struct Computer: Encodable, Equatable, ApprovalPayload {
        public let id: String, name: String
        public init(id: String, name: String) { (self.id, self.name) = (id, name) }
    }

    public struct Fonso: Encodable, Equatable, ApprovalPayload {
        public let id: String, name: String, computer: Computer
        public init(id: String, name: String, computer: Computer) { (self.id, self.name, self.computer) = (id, name, computer) }
    }

    public enum Heard: Encodable, Equatable, ApprovalPayload {
        case notOffered, reading, noAnswer
        case body(text: String)
    }

    public enum Answer: Encodable, Equatable, ApprovalPayload {
        case body(text: String), refused(text: String), lost
    }

    public enum Service: String, Encodable, Sendable {
        case slack, discord, telegram
    }

    public enum Drawing: Encodable, Equatable, ApprovalPayload {
        case page, chat(id: String), github, setup(service: Service)
    }

    public struct Saved: Encodable, Equatable, ApprovalPayload {
        public let id: String, incarnation: String?
        public init(id: String, incarnation: String?) { (self.id, self.incarnation) = (id, incarnation) }
    }
}
