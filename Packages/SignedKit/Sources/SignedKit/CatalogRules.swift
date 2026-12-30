import Foundation
import SignedCore

/// Shared catalog and installation rules. Keep one handle, including while the catalog is closed.
public final class CatalogRules {
    private let core: OpaquePointer
    private var ended = false
    public let firstTurn: Turn

    public init(start: Start) throws(Refusal) {
        let request = try Bridge.encode(start)
        let (handle, result): (OpaquePointer?, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_catalog_new($0, $1, reply) }
        }
        switch result {
        case .success(let turn):
            guard let handle else { throw .unreadableReply }
            core = handle
            firstTurn = turn
        case .failure(let refusal):
            rules_catalog_free(handle)
            throw refusal
        }
    }

    deinit { rules_catalog_free(core) }

    public func handle(_ event: Event, now: Now) throws(Refusal) -> Turn {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(Request(now: now, event: event))
        let (_, result): (Void, Result<Turn, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_catalog_handle(core, $0, $1, reply) }
        }
        switch result {
        case .success(let turn): return turn
        case .failure(let refusal):
            // The rules may already have handed off work from an unreadable turn. Don't replay it.
            if case .badRequest = refusal {} else { ended = true }
            throw refusal
        }
    }

    /// Reads the current cache bytes without advancing the rules. Nil means delete that cache entry.
    public func toStore(_ name: String) throws(Refusal) -> Data? {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(StoreQuestion(name: name))
        let (_, result): (Void, Result<StoreReply, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_catalog_to_store(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get().bytes
    }

    private struct StoreReply: Decodable, ApprovalPayload { let bytes: Data? }
    private struct StoreQuestion: Encodable, ApprovalPayload { let name: String }
    private struct Request: Encodable, ApprovalPayload { let now: Now; let event: Event }

    /// Reads the current list. Use the `looks` event to change the filter, search, or top row.
    public func list(now: Now) throws(Refusal) -> List { try ask(.list(now: now)) }

    public func package(_ key: PackageKey, now: Now) throws(Refusal) -> Package { try ask(.package(key: key, now: now)) }

    /// Reads at most 200 lines. Pass `nextOffset` from the last piece to read the next one.
    public func text(_ id: UInt64, offset: UInt64 = 0) throws(Refusal) -> Text? {
        let reply: TextReply = try ask(.text(id: id, offset: offset))
        return reply.text
    }

    private func ask<View: Decodable>(_ question: Question) throws(Refusal) -> View {
        guard !ended else { throw .unreadableReply }
        let request = try Bridge.encode(question)
        let (_, result): (Void, Result<View, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_catalog_ask(core, $0, $1, reply) }
        }
        if case .failure(.panicked) = result { ended = true }
        return try result.get()
    }

    private struct TextReply: Decodable, ApprovalPayload { let text: Text? }
    private enum Question: Encodable, ApprovalPayload {
        case list(now: Now)
        case package(key: PackageKey, now: Now)
        case text(id: UInt64, offset: UInt64)
    }
}
