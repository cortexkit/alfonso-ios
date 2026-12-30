import Foundation
import Observation

/// Something that can end and never begins again. It's asked on any thread, right before a change leaves the phone.
final class RevocableLease: Sendable {
    private struct State {
        var isLive = true
        var ends: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = LockedValue(State())
    private let gate: AccountDeletionGate?
    private let generation: UUID?

    init(gate: AccountDeletionGate? = nil) {
        self.gate = gate
        generation = try? gate?.activeGeneration()
    }

    var isLive: Bool {
        // Deletion can latch before the main actor receives the notification.
        // Clearing the latch for a new sign-in must not revive the old account.
        guard state.withLock({ $0.isLive }) else { return false }
        guard let gate else { return true }
        return generation != nil && (try? gate.activeGeneration()) == generation
    }

    func revoke() {
        let ends = state.withLock { state in
            defer { state = State(isLive: false) }
            return state.ends
        }
        for end in ends.values { end() }
    }

    fileprivate func listen(_ id: UUID, _ end: @escaping @Sendable () -> Void) {
        let isOver = state.withLock { state in
            if state.isLive { state.ends[id] = end }
            return !state.isLive
        }
        if isOver { end() }
    }

    fileprivate func stopListening(_ id: UUID) { state.withLock { $0.ends[id] = nil } }
}

/// Hears of the end of a lease on the thread that ends it, for as long as somebody holds this. A deletion of the account that has only closed its
/// gate isn't heard; the app ends the leases right after that.
final class LeaseEnd: Sendable {
    private let id = UUID()
    private let leases: [RevocableLease]

    init(of lease: PairedLease, _ end: @escaping @Sendable () -> Void) {
        leases = [lease.account, lease.pairing, lease.connection]
        for one in leases { one.listen(id, end) }
    }

    deinit { for one in leases { one.stopListening(id) } }
}

/// A paired computer of the account that is signed in, over one client. It ends with the account, with the pairing and with the client, and it stays
/// ended even if the same account or client comes back.
struct PairedLease: Sendable {
    struct Identity: Hashable, Sendable {
        let accountID: String
        let computerKey: String
        let clientID: ObjectIdentifier
    }

    let identity: Identity
    let client: any ManagementClient & AnyObject
    fileprivate let account: RevocableLease
    let pairing: RevocableLease
    fileprivate let connection: RevocableLease

    var computerKey: String { identity.computerKey }
    var isLive: Bool { account.isLive && pairing.isLive && connection.isLive }
    /// Also true when only the client has been replaced.
    var stillPaired: Bool { account.isLive && pairing.isLive }
}

/// The leases of all paired computers. Whatever changes something on a computer asks its lease right before it leaves.
@MainActor @Observable
final class PairingLeases {
    struct Computer: Sendable {
        let publicKey: String
        let client: any ManagementClient & AnyObject
        var clientID: ObjectIdentifier { ObjectIdentifier(client) }
    }

    private(set) var accountID: String?
    private(set) var account = RevocableLease()
    private var leases: [String: PairedLease] = [:]
    private let deletionGate: AccountDeletionGate?

    init(deletionGate: AccountDeletionGate? = nil) { self.deletionGate = deletionGate }

    /// Ends what a coming change makes obsolete, before the account, a client or the list of computers changes. The new leases can't be used until the
    /// change is published.
    func revokeObsolete(accountID: String?, computers: [Computer]) {
        guard self.accountID == Self.known(accountID) else { return account.revoke() }
        let incoming = Dictionary(computers.map { ($0.publicKey, $0.clientID) }, uniquingKeysWith: { first, _ in first })
        for (key, lease) in leases {
            if let clientID = incoming[key] {
                if clientID != lease.identity.clientID { lease.connection.revoke() }
            } else { lease.pairing.revoke() }
        }
    }

    func set(accountID: String?, computers: [Computer]) {
        let accountID = Self.known(accountID)
        revokeObsolete(accountID: accountID, computers: computers)
        if self.accountID != accountID || !account.isLive {
            account.revoke()
            account = RevocableLease(gate: deletionGate)
            self.accountID = accountID
            leases = [:]
        }
        guard let accountID else { return }
        var next: [String: PairedLease] = [:]
        for computer in computers where next[computer.publicKey] == nil {
            let identity = PairedLease.Identity(accountID: accountID, computerKey: computer.publicKey, clientID: computer.clientID)
            let prior = leases[computer.publicKey]
            if let prior, prior.isLive, prior.identity == identity { next[computer.publicKey] = prior } else {
                let pairing = prior.flatMap { $0.pairing.isLive ? $0.pairing : nil } ?? RevocableLease()
                next[computer.publicKey] = PairedLease(identity: identity, client: computer.client, account: account, pairing: pairing,
                                                       connection: RevocableLease())
            }
        }
        if leases.mapValues({ ObjectIdentifier($0.connection) }) != next.mapValues({ ObjectIdentifier($0.connection) }) { leases = next }
    }

    func lease(accountID: String, computerKey: String) -> PairedLease? {
        guard self.accountID == accountID, let lease = leases[computerKey], lease.isLive else { return nil }
        return lease
    }

    private static func known(_ accountID: String?) -> String? { accountID.flatMap { $0.isEmpty ? nil : $0 } }
}
