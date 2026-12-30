import Foundation
import SignedCore

/// The rules for what a computer says about an answer to "Verify it's you": whether it counted, and why not. All Alfonso apps share them.
///
/// One of these belongs to one computer, one pairing and one approval key, and stays over reconnects. Neither a call that went well nor the
/// ordinary end of a request says that an answer counted, so no result means that nobody knows. The rules can only be used from one place at
/// a time.
public final class PresenceResults {
    /// What a session lists when its watch can say it.
    public static let feature = "presence-result-v1"

    private let core: OpaquePointer?

    public init() {
        let (handle, _): (OpaquePointer?, Result<Nothing, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(Data("{}".utf8)) { rules_presence_new($0, $1, reply) }
        }
        core = handle
    }

    deinit { rules_presence_free(core) }

    private struct Nothing: Decodable {}

    /// Say it before the first try of sending. The same answer has the same number. Nil if its result can't be recognized.
    public func sent(request: String, statement: Data, signature: Data, now: Int64) -> UInt64? {
        struct Number: Decodable { let number: UInt64 }
        let reply: Number? = handle(.sent(request: request, statement: statement, signature: signature, now: now))
        return reply?.number
    }

    /// Give it every notice of the watch as it came. Only an `ordinary` one is for the reader of requests and their ends.
    public func notice(_ body: Data, now: Int64) -> Notice { handle(.notice(body: body, now: now)) ?? .ordinary }

    public enum Notice: Decodable, Equatable, Sendable {
        case ordinary
        /// Not a result for this phone, or one that it has already read.
        case ignored
        /// `reason` is nil for an answer that counted, whether it was a yes or a no.
        case matched(number: UInt64, reason: Reason?)
    }

    public enum Reason: String, Codable, Equatable, Sendable, CaseIterable {
        case keyWaits = "key_waits", keyUnknown = "key_unknown", invalidProof = "invalid_proof"
        case alreadyClosed = "already_closed", unknown
    }

    /// The person reads this until they close it.
    public struct Words: Decodable, Equatable, Sendable {
        /// Nil where the computer's name stands as the title.
        public let heading: SharedSentence?
        public let lines: [SharedSentence]
    }

    public func words(_ reason: Reason, computer: String, languages: [String]) -> Words? {
        guard let request = try? Bridge.encode(Question.words(reason: reason, computer: computer, languages: languages)) else { return nil }
        let (_, result): (Void, Result<Words, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_presence_ask(core, $0, $1, reply) }
        }
        return try? result.get()
    }

    private func handle<T: Decodable>(_ event: Event) -> T? {
        guard let request = try? Bridge.encode(event) else { return nil }
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_presence_handle(core, $0, $1, reply) }
        }
        return try? result.get()
    }

    private enum Event: Encodable {
        case sent(request: String, statement: Data, signature: Data, now: Int64)
        case notice(body: Data, now: Int64)
    }

    private enum Question: Encodable {
        case words(reason: Reason, computer: String, languages: [String])
    }
}
