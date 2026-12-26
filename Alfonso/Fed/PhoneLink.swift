import Foundation
import SubcFed

/// What every paired computer's client shares: the one rendezvous control
/// socket this device holds, and the one open store of transport state.
///
/// Rendezvous keeps one control socket per device: when a second socket
/// completes its hello, the server closes the device's other sockets. A
/// socket per computer's client would make the clients evict each other on
/// every dial. One socket serves them all, because its lookups and relay
/// grants name the computer they are for (`candidates(forPubkey:)`,
/// `establishRelayGrant(responderPublicKey:)`). Holding it across dials also
/// spares every dial after the first the TLS handshake, WebSocket upgrade,
/// challenge exchange, proof of possession and snapshot wait of a new one.
///
/// SubcFed keeps this device's send log and effects for every computer in one
/// database, in rows keyed by each computer's key. One open store handed to
/// every client also puts them all on one database connection.
actor PhoneLink {
    /// The rendezvous control socket.
    let rendezvous = SharedSocket<FedRendezvousClient>(
        isUsable: { FedManagementClient.isRendezvousUsable(await $0.state) },
        close: { await $0.disconnect() })
    /// Names this phone's identity in the store's folder (`FedSettings`).
    nonisolated let stateStoreNamespace: String
    nonisolated let deletionGate: AccountDeletionGate
    nonisolated let pairingPins = PairingPinSnapshot()
    @MainActor var onPairingProofStored: (@MainActor (Data) async -> Void)?
    private let stateStoreBaseURL: URL
    /// The stores this link was made with. Its computers' clients take the
    /// device token and the phone's keys from here, however long they live.
    nonisolated let stores = AppStores.current
    private var store: FedSQLiteStateStore?
    private var retiredForAccountDeletion = false
    /// Approval-notice handling over `store`, built once the store has opened.
    private var approvalHandling: DeviceApprovalNoticeHandling?
    private var approvalGeneration: UUID?

    init(stateStoreNamespace: String, deletionGate: AccountDeletionGate = .live, stateStoreBaseURL: URL? = nil) {
        self.stateStoreNamespace = stateStoreNamespace
        self.deletionGate = deletionGate
        self.stateStoreBaseURL = stateStoreBaseURL ?? stores.places.support
    }

    @MainActor func pairingProofStored(target: Data) async {
        await onPairingProofStored?(target)
    }

    /// The device's transport state store, opened on first use.
    ///
    /// It lives in the app's own folder, never an app-group container: iOS
    /// terminates a suspended app that holds a lock on a shared file. A failed
    /// open isn't kept, so the next dial tries again; before the phone's first
    /// unlock after a restart, the file can't be opened yet.
    func stateStore() throws -> FedSQLiteStateStore {
        guard !retiredForAccountDeletion else { throw FedFailure.accountDeleted }
        if let store { return store }
        let opened = try makeStateStore()
        store = opened
        return opened
    }

    private func makeStateStore(named name: String? = nil) throws -> FedSQLiteStateStore {
        try FedSQLiteStateStore(applicationSupportBaseURL: stateStoreBaseURL, identityNamespace: name ?? stateStoreNamespace)
    }

    /// Old clients may still hold this link. Close its store permanently, then
    /// give the reset a different, unopened actor for the very same directory.
    /// `name` puts the new, empty state under another name than the old one had.
    func retireForAccountDeletion(startingAgainAs name: String? = nil) async throws -> FedSQLiteStateStore {
        retiredForAccountDeletion = true
        pairingPins.replace(with: [])
        approvalHandling = nil
        approvalGeneration = nil
        try await store?.close()
        store = nil
        return try makeStateStore(named: name)
    }

    /// Closes the rendezvous socket, after a change that leaves it stale for
    /// every computer: a new network path or a new credential.
    func dropRendezvous() async {
        await rendezvous.drop()
    }

    /// The approval-notice handling every rendezvous socket is opened with,
    /// over this link's store. Built once: opening the store reads its whole
    /// document, which a dial shouldn't pay for each time. Nil while the store
    /// can't be opened, which is tried again on the next call.
    func deviceApprovalHandling(localPublicKey: Data) async -> DeviceApprovalNoticeHandling? {
        guard let generation = try? deletionGate.activeGeneration() else { return nil }
        if let approvalHandling, approvalGeneration == generation { return approvalHandling }
        do {
            let store = try stateStore()
            _ = try await store.open(localPublicKey: localPublicKey)
            let model = await stores.deviceApprovals
            try deletionGate.check(generation)
            let gate = deletionGate
            let inbox = DeviceApprovalNoticeInbox { notice in
                guard (try? gate.check(generation)) != nil else { return }
                model.apply(notice)
            }
            let made = DeviceApprovalNotices.handling(store: store, inbox: inbox)
            approvalHandling = made
            approvalGeneration = generation
            return made
        } catch {
            return nil
        }
    }
}

/// One socket held for many callers: opened once however many ask at the same
/// moment, reused while it is usable, and closed before it is replaced.
///
/// Generic over the socket so these rules run in tests with stand-in sockets;
/// the app holds the rendezvous control socket in one (see `PhoneLink`).
actor SharedSocket<Socket: AnyObject & Sendable> {
    private let isUsable: @Sendable (Socket) async -> Bool
    private let close: @Sendable (Socket) async -> Void
    private var held: Socket?
    /// Every validation, close and open shares this lifecycle barrier.
    private var lifecycle: Task<Void, Never>?
    private var selection: (id: UUID, task: Task<(socket: Socket, reused: Bool), Error>)?
    /// Raised by `drop()`, so a socket whose open began before a drop is not
    /// kept.
    private var generation = 0
    /// Invalidating a dead socket asks selections to retry, without treating
    /// that local failure as a change of network or credentials.
    private var invalidation = 0
    private enum SelectionFailure: Error {
        case invalidated
        case repeatedlyInvalidated
    }

    init(
        isUsable: @escaping @Sendable (Socket) async -> Bool,
        close: @escaping @Sendable (Socket) async -> Void
    ) {
        self.isUsable = isUsable
        self.close = close
    }

    /// Reuses a held socket during backoff without queuing an open or a close.
    func heldSocketIfUsable() async -> Socket? {
        guard let socket = held, await isUsable(socket), held === socket else { return nil }
        return socket
    }

    /// The held socket when it is still usable, else a new one from `open`,
    /// with whether the held one was reused.
    ///
    /// A caller that arrives while a socket is opening waits for that open
    /// instead of starting its own. For the rendezvous socket a second socket
    /// completing its hello closes the first, so two opens racing would make
    /// the app evict itself.
    func socket(
        open: @escaping @Sendable () async throws -> Socket
    ) async throws -> (socket: Socket, reused: Bool) {
        let started = generation
        // Repeated invalidations must not turn one lookup into an endless loop.
        for _ in 0..<3 {
            guard generation == started else { throw CancellationError() }
            let selected: (id: UUID, task: Task<(socket: Socket, reused: Bool), Error>)
            if let selection {
                selected = selection
            } else {
                let previous = lifecycle
                let expectedInvalidation = invalidation
                let task = Task {
                    await previous?.value
                    try Task.checkCancellation()
                    return try await self.select(open: open, generation: started, invalidation: expectedInvalidation)
                }
                selected = (UUID(), task)
                selection = selected
                lifecycle = Task { _ = try? await task.value }
            }
            do {
                let result = try await selected.task.value
                if selection?.id == selected.id { selection = nil }
                guard generation == started else { throw CancellationError() }
                guard held === result.socket else { throw SelectionFailure.invalidated }
                return result
            } catch SelectionFailure.invalidated {
                if selection?.id == selected.id { selection = nil }
                guard generation == started else { throw CancellationError() }
                // A peer discarded only the dead socket. Join or start the next
                // selection, which waits for its queued close before opening.
                continue
            } catch {
                if selection?.id == selected.id { selection = nil }
                guard generation == started else { throw CancellationError() }
                throw error
            }
        }
        throw SelectionFailure.repeatedlyInvalidated
    }

    private func select(
        open: @escaping @Sendable () async throws -> Socket, generation started: Int, invalidation expectedInvalidation: Int
    ) async throws -> (socket: Socket, reused: Bool) {
        guard generation == started else { throw CancellationError() }
        // Invalidation can land before this queued selection starts. Do not
        // open ahead of the close it just appended to the lifecycle.
        guard invalidation == expectedInvalidation else { throw SelectionFailure.invalidated }
        if let current = held {
            let usable = await isUsable(current)
            guard generation == started else { throw CancellationError() }
            guard held === current else { throw SelectionFailure.invalidated }
            if usable { return (current, true) }
            held = nil
            await close(current)
            guard generation == started else { throw CancellationError() }
        }
        let socket = try await open()
        guard generation == started else {
            await close(socket)
            throw CancellationError()
        }
        held = socket
        return (socket, false)
    }

    /// Closes `socket` if it is still the one held. A caller passes the socket
    /// it used, so a caller that saw an older socket can't close the one
    /// another caller has just opened. Other clients retry their selections;
    /// only a drop for changed network or credentials cancels those callers.
    func invalidate(_ socket: Socket) async {
        guard held === socket else { return }
        held = nil
        invalidation &+= 1
        let previous = lifecycle
        let close = close
        let closing = Task {
            await previous?.value
            await close(socket)
        }
        lifecycle = closing
        await closing.value
    }

    /// Closes the held socket and abandons any open in progress.
    func drop() async {
        generation &+= 1
        selection?.task.cancel()
        selection = nil
        let current = held
        held = nil
        let previous = lifecycle
        let close = close
        let closing = Task {
            await previous?.value
            if let current { await close(current) }
        }
        lifecycle = closing
        await closing.value
    }
}
