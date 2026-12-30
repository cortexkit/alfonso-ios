import Foundation
import SignedCore

/// Shared rules for one open removal question. Serialize calls on each handle.
public final class RemovalRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_removal_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_removal_free(handle)
            throw refusal
        }
    }

    deinit { rules_removal_free(core) }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_removal_handle(core, $0, $1, reply) }
        }
        // An unreadable reply may have consumed the next step. Only a rejected input leaves the handle unchanged.
        if case .failure(let refusal) = result {
            if case .badRequest = refusal {} else { ended = true }
        }
        return try result.get()
    }

    public func othersLeft(_ list: [Listed]) throws(Refusal) -> [String] {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(Question.othersLeft(list: list))
        let (_, result): (Void, Result<[String], Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_removal_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    public static let routes: Routes? = try? info(.routes)

    public static func offered(_ header: String?) -> Bool {
        (try? info(.offered(header: header ?? ""))) ?? false
    }

    /// Whether the vault can answer the same question later, as while it's locked. Anything else it says stands.
    public static func copiesAgain(_ result: Data) -> Bool {
        (try? info(.copiesAgain(result: result))) ?? false
    }

    public static func offer(_ offer: Offer, languages: [String]) throws(Refusal) -> SharedSentence {
        try info(.offer(offer: offer, languages: languages))
    }

    public static func keyList(_ list: String, row: Int? = nil, languages: [String]) throws(Refusal) -> Kept {
        let request = try Bridge.encode(KeyListRequest(list: list, row: row, languages: languages))
        let (_, result): (Void, Result<Kept, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_removal_key_list($0, $1, reply) }
        }
        return try result.get()
    }

    private static func info<T: Decodable>(_ query: Info) throws(Refusal) -> T {
        let request = try Bridge.encode(query)
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_removal_info($0, $1, reply) }
        }
        return try result.get()
    }

    private struct KeyListRequest: Encodable {
        let list: String
        let row: Int?
        let languages: [String]
    }

    private enum Question: Encodable { case othersLeft(list: [Listed]) }
    private enum Info: Encodable {
        case routes
        case offered(header: String)
        case copiesAgain(result: Data)
        case offer(offer: Offer, languages: [String])
    }
}
