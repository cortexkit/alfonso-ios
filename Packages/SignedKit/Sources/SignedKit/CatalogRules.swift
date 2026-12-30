import Foundation
import SignedCore

/// Shared catalog and installation rules. Keep one handle, including while the catalog is closed.
public final class CatalogRules {
    private let core: OpaquePointer
    private var ended = false
    /// The rows that were read already. A row that looks different has another number.
    private var rows: [UInt64: Row] = [:]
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
    public func list(now: Now) throws(Refusal) -> List {
        let page: ListPage = try ask(.list(now: now))
        return List(page: page, rows: try rows(page.rows), inUseRows: try rows(page.inUseRows))
    }

    /// Only the rows that weren't read before are asked for. A letter in the search mostly shows those that were there.
    private func rows(_ numbers: [UInt64]) throws(Refusal) -> [Row] {
        let unread = numbers.filter { rows[$0] == nil }
        if !unread.isEmpty {
            let reply: RowsReply = try ask(.rows(numbers: unread))
            guard reply.rows.count == unread.count else { throw .unreadableReply }
            if rows.count > 3_000 {
                let shown = Set(numbers)
                rows = rows.filter { shown.contains($0.key) }
            }
            for (number, row) in zip(unread, reply.rows) { rows[number] = row }
        }
        return numbers.compactMap { rows[$0] }
    }

    public func shelf(_ code: String, now: Now) throws(Refusal) -> [Row]? {
        let reply: ShelfReply = try ask(.shelf(code: code, now: now))
        guard let numbers = reply.rows else { return nil }
        return try rows(numbers)
    }

    public func package(_ key: PackageKey, now: Now) throws(Refusal) -> Package { try ask(.package(key: key, now: now)) }

    public func underWay(_ key: PackageKey) throws(Refusal) -> [UnderWay] {
        let reply: UnderWayReply = try ask(.underWay(key: key))
        return reply.requests
    }

    public func sheet(now: Now) throws(Refusal) -> Sheet? {
        let reply: SheetReply = try ask(.sheet(now: now))
        return reply.sheet
    }

    public func review(now: Now) throws(Refusal) -> Review? {
        let reply: ReviewReply = try ask(.review(now: now))
        return reply.review
    }

    /// Reads the current review's sign-in facts for calls to its computer, not for drawing.
    public func needs(now: Now) throws(Refusal) -> Needs? {
        let reply: NeedsReply = try ask(.needs(now: now))
        return reply.needs
    }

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

    struct ShelfReply: Decodable, ApprovalPayload { let rows: [UInt64]? }
    struct RowsReply: Decodable, ApprovalPayload { let rows: [Row?] }
    struct UnderWayReply: Decodable, ApprovalPayload { let requests: [UnderWay] }
    struct SheetReply: Decodable, ApprovalPayload { let sheet: Sheet? }
    struct ReviewReply: Decodable, ApprovalPayload { let review: Review? }
    struct NeedsReply: Decodable, ApprovalPayload { let needs: Needs? }
    private struct TextReply: Decodable, ApprovalPayload { let text: Text? }
    private enum Question: Encodable, ApprovalPayload {
        case list(now: Now)
        case shelf(code: String, now: Now)
        case rows(numbers: [UInt64])
        case package(key: PackageKey, now: Now)
        case underWay(key: PackageKey)
        case sheet(now: Now)
        case review(now: Now)
        case needs(now: Now)
        case text(id: UInt64, offset: UInt64)
    }
}
