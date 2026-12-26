import Foundation
import SubcFed

/// The durable notice store the rendezvous client is given.
///
/// SubcFed's own store (`FedSQLiteStateStore`, the phone's transport state
/// database) keeps the seen marks: it calls the presentation sink, commits
/// the mark, and only then does the client acknowledge the notice. If the
/// store write fails, the error reaches the client, which closes the
/// connection without acknowledging; the service then sends the notice again
/// in a later session.
struct DeviceApprovalNoticeStore: FedDeviceApprovalNoticeStore {
    let inner: any FedDeviceApprovalNoticeStore

    func processDeviceApprovalNotice(
        _ notice: DeviceApprovalNotice, account: String, nowMS: UInt64,
        present: @Sendable (DeviceApprovalNotice) -> Void
    ) async throws {
        try await inner.processDeviceApprovalNotice(notice, account: account, nowMS: nowMS, present: present)
    }

    func pruneDeviceApprovalNotices(nowMS: UInt64) async throws {
        try await inner.pruneDeviceApprovalNotices(nowMS: nowMS)
    }

    // The rendezvous client uses this store only for notices. The rest of
    // the transport-state protocol, which SubcFed requires of any notice
    // store, passes straight through to the store underneath.

    func open(localPublicKey: Data) async throws -> FedStateOpenResult {
        try await inner.open(localPublicKey: localPublicKey)
    }

    func acknowledgeReenrollment(_ acknowledgment: FedReenrollmentAcknowledgment) async throws {
        try await inner.acknowledgeReenrollment(acknowledgment)
    }

    func reserveCatalogGeneration() async throws -> FedReservation {
        try await inner.reserveCatalogGeneration()
    }

    func reserveEffectSequence() async throws -> FedReservation {
        try await inner.reserveEffectSequence()
    }

    func commitIntent(_ record: FedUnresolvedEffectRecord) async throws {
        try await inner.commitIntent(record)
    }

    func reserveEffectSequenceAndCommitIntent(
        responderStaticPublicKey: Data, peerLedgerEpoch: String?, peerIncarnation: String?
    ) async throws -> FedEffectID {
        try await inner.reserveEffectSequenceAndCommitIntent(
            responderStaticPublicKey: responderStaticPublicKey,
            peerLedgerEpoch: peerLedgerEpoch, peerIncarnation: peerIncarnation)
    }

    func markSent(effect: FedEffectID, responderStaticPublicKey: Data) async throws {
        try await inner.markSent(effect: effect, responderStaticPublicKey: responderStaticPublicKey)
    }

    func commitTerminal(
        effect: FedEffectID, responderStaticPublicKey: Data, disposition: FedEffectDisposition,
        terminalBody: Data?, terminalKind: String?, terminalCode: String?
    ) async throws {
        try await inner.commitTerminal(
            effect: effect, responderStaticPublicKey: responderStaticPublicKey, disposition: disposition,
            terminalBody: terminalBody, terminalKind: terminalKind, terminalCode: terminalCode)
    }

    func commitConfirmedWatermark(responderStaticPublicKey: Data, watermark: FedConfirmedWatermark) async throws {
        try await inner.commitConfirmedWatermark(responderStaticPublicKey: responderStaticPublicKey, watermark: watermark)
    }

    func observePeerHello(responderStaticPublicKey: Data, peerIncarnation: String, peerLedgerEpoch: String) async throws {
        try await inner.observePeerHello(
            responderStaticPublicKey: responderStaticPublicKey,
            peerIncarnation: peerIncarnation, peerLedgerEpoch: peerLedgerEpoch)
    }

    func observePeerHello(
        responderStaticPublicKey: Data, peerIncarnation: String, peerLedgerEpoch: String, peerMachineID: String?
    ) async throws {
        try await inner.observePeerHello(
            responderStaticPublicKey: responderStaticPublicKey, peerIncarnation: peerIncarnation,
            peerLedgerEpoch: peerLedgerEpoch, peerMachineID: peerMachineID)
    }

    func poisonLedgerEpoch(responderStaticPublicKey: Data, epoch: String) async throws {
        try await inner.poisonLedgerEpoch(responderStaticPublicKey: responderStaticPublicKey, epoch: epoch)
    }

    func snapshot() async throws -> FedStateDocument {
        try await inner.snapshot()
    }

    func destination(forResponderPublicKey publicKey: Data) async throws -> FedDestinationState? {
        try await inner.destination(forResponderPublicKey: publicKey)
    }

    func unsettledEffects(forResponderPublicKey publicKey: Data) async throws -> [FedUnresolvedEffectRecord] {
        try await inner.unsettledEffects(forResponderPublicKey: publicKey)
    }
}

/// Carries verified notices from SubcFed's presentation sink to the model.
///
/// The sink is synchronous and runs inside the store's write, off the main
/// actor; the model lives on the main actor. Notices queue here in arrival
/// order and are applied in that order, so a resolved notice can't be
/// applied before the pending one it resolves.
final class DeviceApprovalNoticeInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [DeviceApprovalNotice] = []
    private let apply: @MainActor @Sendable (DeviceApprovalNotice) -> Void

    init(apply: @escaping @MainActor @Sendable (DeviceApprovalNotice) -> Void) {
        self.apply = apply
    }

    static var shared: DeviceApprovalNoticeInbox { AppStores.current.deviceApprovalNotices }

    func deliver(_ notice: DeviceApprovalNotice) {
        lock.withLock { queued.append(notice) }
        Task { @MainActor in self.drain() }
    }

    @MainActor
    private func drain() {
        let notices = lock.withLock {
            defer { queued.removeAll() }
            return queued
        }
        for notice in notices { apply(notice) }
    }
}

/// Builds the approval-notice handling the rendezvous client is configured
/// with: the durable store, the presentation sink and the clock.
enum DeviceApprovalNotices {
    static func handling(
        store: any FedDeviceApprovalNoticeStore,
        inbox: DeviceApprovalNoticeInbox = .shared,
        nowMS: @escaping @Sendable () -> UInt64 = { UInt64(Date().timeIntervalSince1970 * 1_000) }
    ) -> DeviceApprovalNoticeHandling {
        DeviceApprovalNoticeHandling(
            store: DeviceApprovalNoticeStore(inner: store),
            nowMS: nowMS,
            present: { notice in inbox.deliver(notice) })
    }

    /// The handling for the phone's rendezvous socket, over the phone's
    /// transport state store (`PhoneLink.deviceApprovalHandling`). Nil when
    /// that store can't be opened (before the phone's first unlock after a
    /// restart, say): the socket then connects without approval handling,
    /// leaves notices unacknowledged, and the service sends them again on a
    /// later connection. The store is opened first because the rendezvous
    /// client prunes it before connecting, and a store that isn't open would
    /// fail the connection.
    static func handling(link: PhoneLink, localPublicKey: Data) async -> DeviceApprovalNoticeHandling? {
        await link.deviceApprovalHandling(localPublicKey: localPublicKey)
    }
}
