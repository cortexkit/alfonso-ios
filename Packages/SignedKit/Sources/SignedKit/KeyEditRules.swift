import Foundation
import SignedCore

/// Shared rules for one open saved key edit. Serialize calls on each handle.
public final class KeyEditRules {
    private let core: OpaquePointer
    private var ended = false

    public init(name: String, memberID: String, computer: String?) throws(Refusal) {
        let request = try Bridge.encode(Start(name: name, memberID: memberID, computer: computer))
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_key_edit_new($0, $1, reply) }
        }
        switch result {
        case .success:
            guard let handle else { throw .unreadableReply }
            core = handle
        case .failure(let refusal):
            rules_key_edit_free(handle)
            throw refusal
        }
    }

    deinit { rules_key_edit_free(core) }

    public func beginRead() throws(Refusal) -> UInt64 {
        guard let reading = try handle(.beginRead).reading else { throw .unreadableReply }
        return reading
    }

    public func handle(_ event: Event) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(event)
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_key_edit_handle(core, $0, $1, reply) }
        }
        if case .failure(let refusal) = result {
            // An unreadable reply may have lost actions the rules already returned. A bad request leaves the rules alone.
            if case .badRequest = refusal {} else { ended = true }
        }
        return try result.get()
    }

    public func mayDispatch(_ attempt: UInt64) throws(Refusal) -> Bool {
        try ask(.mayDispatch(attempt: attempt))
    }

    public func page(languages: [String]) throws(Refusal) -> Page {
        try ask(.page(languages: languages))
    }

    public static func card(
        row: Data, memberID: String, computer: String?, changes: Changes, languages: [String]
    ) throws(Refusal) -> Card {
        let request = try Bridge.encode(CardRequest(
            row: row, memberID: memberID, computer: computer, changes: changes, languages: languages
        ))
        let (_, result): (Void, Result<Card, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_key_edit_card($0, $1, reply) }
        }
        return try result.get()
    }

    /// Borrows the field bytes for a single C call. They are never put into a bridge request.
    public static func look(_ bytes: UnsafeRawBufferPointer, kind: Kind) -> Looked {
        let code = rules_key_edit_look(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, kind == .apiKey ? 0 : 1)
        switch code {
        case 0: return .empty
        case 1: return .fine
        case 2: return .neverInAHeader
        case 3: return .tooShort
        case 4: return .placeholder
        case 6: return .tooLong
        default: return .cantBeSent
        }
    }

    private func ask<T: Decodable>(_ question: Question) throws(Refusal) -> T {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<T, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_key_edit_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct Start: Encodable {
        let name: String
        let memberID: String
        let computer: String?
    }

    private struct CardRequest: Encodable {
        let row: Data
        let memberID: String
        let computer: String?
        let changes: Changes
        let languages: [String]
    }

    private enum Question: Encodable {
        case page(languages: [String])
        case mayDispatch(attempt: UInt64)
    }
}
