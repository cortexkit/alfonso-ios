import Foundation

struct ConnectionHistory {
    enum Problem: Equatable { case failed, unavailable, nonadvancingCursor }

    var isLoading = false
    private(set) var entries: [ConnectionWire.AuditEntry] = []
    private(set) var nextCursor: UInt64?
    private(set) var hasUnreadableRows = false
    private(set) var problem: Problem?
    private(set) var hasReadPage = false
    private var seenCursors: Set<UInt64> = []

    var finished: Bool { hasReadPage && nextCursor == nil || problem == .nonadvancingCursor }
    var isEmpty: Bool { hasReadPage && entries.isEmpty && finished && !hasUnreadableRows && problem == nil }

    mutating func refreshExisting(from page: ConnectionWire.AuditPage?) {
        guard let page, !entries.isEmpty else { return }
        let replacements = Dictionary(page.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in entries.indices {
            if let entry = replacements[entries[index].id] { entries[index] = entry }
        }
    }

    mutating func apply(_ result: ConnectionRead<ConnectionWire.AuditPage>, requested: UInt64?) {
        isLoading = false
        guard let reply = result.value else {
            if case .unavailable = result { problem = .unavailable } else { problem = .failed }
            return
        }
        if let next = reply.nextCursor, next == requested || !seenCursors.insert(next).inserted {
            problem = .nonadvancingCursor
            nextCursor = nil
            return
        }
        refreshExisting(from: reply)
        var ids = Set(entries.map(\.id))
        entries += reply.entries.filter { ids.insert($0.id).inserted }
        hasUnreadableRows = hasUnreadableRows || reply.hasUnreadableRows
        nextCursor = reply.nextCursor
        problem = nil
        hasReadPage = true
    }
}
