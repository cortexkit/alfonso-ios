import Foundation
import Observation

/// What this phone may use on one computer, read for one visit to that computer's
/// page. The page and the list pages opened from it share this answer, so going
/// back and forth doesn't read again; the next visit starts empty.
@MainActor @Observable
final class PhoneOperationsVisit: Hashable {
    /// Nil for a computer without a name.
    let computerName: String?
    private(set) var answer: PhoneOperations?
    private(set) var checkedAt: Date?
    private(set) var failed: Bool

    private let client: (any ManagementClient)?
    private let now: () -> Date
    private let log: ConnectionLog
    @ObservationIgnored private var visible: Set<ObjectIdentifier> = []
    @ObservationIgnored private var readsOwed = 0
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    init(computerName: String?, client: (any ManagementClient)?, now: @escaping () -> Date = { Date() },
         log: ConnectionLog = .app,
         answer: PhoneOperations? = nil, checkedAt: Date? = nil, failed: Bool = false) {
        self.computerName = computerName
        self.client = client
        self.now = now
        self.log = log
        self.answer = answer
        self.checkedAt = checkedAt
        self.failed = failed
    }

    deinit {
        readTask?.cancel()
        watchTask?.cancel()
    }

    nonisolated static func == (lhs: PhoneOperationsVisit, rhs: PhoneOperationsVisit) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    func appear(_ page: AnyObject) {
        let wasHidden = visible.isEmpty
        visible.insert(ObjectIdentifier(page))
        guard wasHidden else { return }
        guard let client else {
            if answer == nil { failed = true }
            return
        }
        requestRead(from: client)
        watchTask = Task { [weak self] in
            let loop = WatchLoop(client: client, request: {
                (FedOperation.ownDeclaredOperationsWatch.rawValue, [:])
            }, apply: { [weak self] _ in
                self?.requestRead(from: client)
            }, openChanged: { _ in }, onError: { [weak self] error in
                guard !Task.isCancelled,
                      (error as? ManagementWatchEnd)?.reason == ManagementWatchEnd.sessionLost else { return }
                self?.failed = true
            })
            await loop.run()
        }
    }

    func disappear(_ page: AnyObject) {
        visible.remove(ObjectIdentifier(page))
        guard visible.isEmpty else { return }
        readTask?.cancel()
        watchTask?.cancel()
        readTask = nil
        watchTask = nil
        readsOwed = 0
    }

    static func decode(_ body: Data) throws -> PhoneOperations {
        try JSONDecoder().decode(PhoneOperations.self, from: body)
    }

    private func requestRead(from client: any ManagementClient) {
        // A watch notice starts a fresh read without supplying its answer.
        // Reads run in order: one already in flight may predate the change.
        guard !visible.isEmpty, !Task.isCancelled else { return }
        readsOwed += 1
        guard readTask == nil else { return }
        readTask = Task { [weak self] in
            while !Task.isCancelled, self?.takeRead() == true {
                do {
                    let body = try await client.call(method: FedOperation.ownDeclaredOperationsRead.rawValue, params: [:])
                    guard !Task.isCancelled, let self else { return }
                    let answer = try Self.decode(body)
                    self.answer = answer
                    checkedAt = now()
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    // The call's own log row says whether a reply came back;
                    // this one says why a reply that came back couldn't be read.
                    if let error = error as? DecodingError {
                        self?.log.record(.unreadable(operation: FedOperation.ownDeclaredOperationsRead.rawValue,
                                                     failure: ConnectionLog.unreadableFailure(error)))
                    }
                    self?.failed = true
                }
            }
            if !Task.isCancelled { self?.readTask = nil }
        }
    }

    private func takeRead() -> Bool {
        guard readsOwed > 0 else { return false }
        readsOwed -= 1
        return true
    }
}
