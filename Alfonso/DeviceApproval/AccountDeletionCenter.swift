import Foundation
import Observation
import SubcFed

/// Device-pass calls share the approvals transport. The SubcFed SDK builds
/// the requests and decodes the replies.
struct AccountDeletionCalls: Sendable {
    var transport: any DeviceApprovalTransport = AccountClient()
    var bearer: @Sendable () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() }

    func run(_ request: FedAccountDeletionRequest) async throws -> (view: FedAccountDeletionView?, raw: Data) {
        guard let token = bearer() else { throw DeviceApprovalCallError.notSignedIn }
        let reply = try await transport.exchange(method: request.method, path: request.path,
                                                 body: request.body, bearer: token)
        return (try request.decodeReply(reply.body, statusCode: reply.status), reply.body)
    }
}

@MainActor @Observable
final class AccountDeletionCenter {
    static var live: AccountDeletionCenter { AppStores.current.accountDeletion }

    private let calls: AccountDeletionCalls
    private let marker: URL?
    private let retained: URL?
    private(set) var pending: FedAccountDeletionView?
    private(set) var isCancelling = false
    /// Why the last cancellation failed, in words for the person.
    private(set) var failureSentence: String?
    /// Set while the answer to a cancellation is lost and nothing newer is known.
    @ObservationIgnored private var mayBeCancelled = false
    @ObservationIgnored var onCancelled: () -> Void = {}
    @ObservationIgnored private var readGeneration = 0
    @ObservationIgnored private var deferredRead = false

    init(calls: AccountDeletionCalls, marker: URL? = nil, retained: URL? = nil, accountID: () -> String? = { nil }) {
        self.calls = calls
        self.marker = marker
        self.retained = retained
        if let retained, let raw = try? Data(contentsOf: retained), let id = accountID(),
           let view = try? FedAccountDeletionRequest.read.decodeReply(raw, statusCode: 200), view.account == id, view.state == .pending {
            pending = view
        }
    }

    func refresh() async { _ = await read() }

    private enum Read { case known, failed, accountDeleted }

    private func read() async -> Read {
        guard !isCancelling else { deferredRead = true; return .failed }
        let accepted = marker.flatMap(AccountDeletionNoticeInbox.marker(at:))
        let generation = nextRead()
        do {
            let reply = try await calls.run(.read)
            guard !Task.isCancelled, readGeneration == generation else { return .failed }
            update(reply.view, raw: reply.raw)
            if let marker, let accepted { AccountDeletionNoticeInbox.clear(at: marker, matching: accepted) }
            return .known
        } catch {
            // A failed read is not permission to hide the last known warning.
            return AccountDeletionGate.isAccountDeleted(error) ? .accountDeleted : .failed
        }
    }

    /// Reads the state again, for a request whose answer was lost. For one that
    /// has begun, the service answers every device that the account is deleted,
    /// and the deletion gate learns that.
    func isWaitingAfterReading() async -> Bool {
        await refresh()
        return pending != nil
    }

    func cancel() async {
        guard pending != nil, !isCancelling else { return }
        let generation = nextRead()
        isCancelling = true
        failureSentence = nil
        do {
            let reply = try await calls.run(.cancel)
            guard generation == readGeneration else { return }
            update(reply.view, raw: reply.raw)
            isCancelling = false
            if deferredRead {
                deferredRead = false
                await refresh()
            }
        } catch {
            guard generation == readGeneration else { return }
            isCancelling = false
            deferredRead = false
            let failure: String
            switch error {
            case is AppTooOldError: failure = AppTooOld.sentence
            case is FedAccountDeletionHTTPError, is FedPushServiceRefusal: failure = AccountDeletionPresentation.cancelRefused
            case DeviceApprovalTransportError.notSent, DeviceApprovalCallError.notSignedIn:
                failure = AccountDeletionPresentation.cancelUnreachable
            default:
                // The cancellation may have been recorded even if its answer was lost.
                mayBeCancelled = true
                failure = AccountDeletionPresentation.cancelUnreachable
            }
            let read = await read()
            guard pending != nil, !isCancelling, read != .accountDeleted, !AccountDeletionGate.isAccountDeleted(error) else { return }
            failureSentence = mayBeCancelled ? AccountDeletionPresentation.cancelUnanswered : failure
        }
    }

    func reset() {
        _ = nextRead()
        isCancelling = false
        deferredRead = false
        failureSentence = nil
        mayBeCancelled = false
        pending = nil
    }

    func forgetDeletedAccount() {
        reset()
        if let retained { try? FileManager.default.removeItem(at: retained) }
        if let marker, let accepted = AccountDeletionNoticeInbox.marker(at: marker) {
            AccountDeletionNoticeInbox.clear(at: marker, matching: accepted)
        }
    }

    func rememberRequestedDeletion(_ raw: Data) {
        guard let view = try? FedAccountDeletionRequest.read.decodeReply(raw, statusCode: 200), view.state == .pending else { return }
        _ = nextRead()
        update(view, raw: raw)
    }

    private func nextRead() -> Int {
        readGeneration &+= 1
        return readGeneration
    }

    private func update(_ view: FedAccountDeletionView?, raw: Data) {
        let wasPending = pending
        pending = view?.state == .pending ? view : nil
        if let retained {
            if pending != nil {
                try? FileManager.default.createDirectory(at: retained.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? raw.write(to: retained, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: retained)
            }
        }
        // The service has said how it stands, so nothing is open any more.
        mayBeCancelled = false
        if pending == nil {
            failureSentence = nil
        } else if failureSentence == AccountDeletionPresentation.cancelUnanswered {
            failureSentence = AccountDeletionPresentation.cancelUnreachable
        }
        if let wasPending, view?.state == .cancelled, view?.deletionID == wasPending.deletionID {
            onCancelled()
        }
    }
}

/// SubcFed calls `accept` after verifying a frame, then sends a receipt only
/// once `accept` returns successfully. A failed write leaves it unacknowledged.
/// Store the wake-up, not the view: all presentation comes from a fresh read.
struct AccountDeletionNoticeInbox: Sendable {
    private static let custody = NSLock()
    let file: URL
    let refresh: @MainActor @Sendable () async -> Void

    static var live: Self {
        let stores = AppStores.current
        return Self(file: stores.places.accountDeletionNotice, refresh: { await stores.accountDeletion.refresh() })
    }

    func accept(_ notice: FedAccountDeletionNotice) throws {
        try Self.custody.withLock {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(notice.noticeID.utf8).write(to: file, options: .atomic)
        }
        Task { @MainActor in await refresh() }
    }

    static func marker(at file: URL) -> Data? {
        custody.withLock { try? Data(contentsOf: file) }
    }

    static func clear(at file: URL, matching marker: Data) {
        custody.withLock {
            guard (try? Data(contentsOf: file)) == marker else { return }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
