import Foundation

extension ManagementClient {
    func awaitedApprovals() async throws -> AwaitedApprovals {
        let body = try await call(method: FedOperation.awaitedApprovals.rawValue, params: [:])
        return try JSONDecoder().decode(AwaitedApprovals.self, from: body)
    }
}

/// One reader per computer, only while the bell has a pending media card.
/// A notice can arrive while a read is in flight. Discard that answer and
/// make one covering read rather than letting an old card reappear.
@MainActor
final class ChatApprovalFeed {
    private let client: any ManagementClient
    private let changed: () -> Void
    private(set) var rows: [AwaitedApprovals.Row] = []
    private var watch: WatchLoop?
    private var watching: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var watchOpen = false
    private var needsRead = true
    private var generation = 0
    private var noticeNumber: UInt64 = 0
    private let notices = NoticeReadPacer(gap: .seconds(2))

    init(client: any ManagementClient, changed: @escaping () -> Void) {
        self.client = client
        self.changed = changed
    }

    deinit {
        watching?.cancel()
        reading?.cancel()
    }

    func start() {
        guard watching == nil else { return }
        let loop = WatchLoop(client: client, request: {
            (FedOperation.awaitedApprovalsWatch.rawValue, [:])
        }, apply: { [weak self] data in
            _ = try JSONDecoder().decode(AwaitedApprovals.self, from: data)
            self?.noticed()
        }, openChanged: { [weak self] open in
            self?.watchOpen = open
            if !open { self?.invalidate() }
        })
        watch = loop
        watching = Task { await loop.run() }
        poll()
    }

    func stop() {
        watch = nil
        watching?.cancel()
        watching = nil
        invalidate()
    }

    private func invalidate() {
        generation &+= 1
        notices.cancel()
        reading?.cancel()
        reading = nil
        needsRead = true
        replace([])
    }

    func poll() {
        guard !notices.isWaiting(0), !watchOpen || needsRead else { return }
        read()
    }

    private func noticed() {
        noticeNumber &+= 1
        needsRead = true
        notices.noticed(0) { [weak self] in self?.read() }
    }

    private func read() {
        guard watch != nil, reading == nil else { return }
        needsRead = false
        reading = Task { [weak self, client, generation] in
            let reply = try? await client.awaitedApprovals()
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.reading = nil
            if self.needsRead { self.poll(); return }
            self.needsRead = reply == nil
            if reply != nil { self.watch?.retryAfterReconnect() }
            self.replace(reply?.rows ?? [])
        }
    }

    private func replace(_ next: [AwaitedApprovals.Row]) {
        guard rows != next else { return }
        generation &+= 1
        rows = next
        changed()
    }

    /// A touch can span a withdrawal, a replacement, or a reconnect. Only
    /// the exact job still naming the displayed card is a valid destination.
    func stillWaiting(_ approval: ChatApproval) async -> Bool {
        guard client.computerID == approval.computerID, rows.contains(approval.row) else { return false }
        let seen = generation
        let lastNotice = noticeNumber
        let reply = try? await client.awaitedApprovals()
        guard !Task.isCancelled, generation == seen, lastNotice == noticeNumber else { return false }
        guard let reply else { invalidate(); return false }
        let matches = reply.rows.filter { $0.job == approval.row.job || $0.cardId == approval.row.cardId }
        if matches == [approval.row] { return true }
        noticed()
        return false
    }
}
