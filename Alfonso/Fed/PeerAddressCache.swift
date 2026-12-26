import Foundation
import Network
import SubcFed

/// Addresses this device has learned for a peer, kept so a later dial can try
/// them before local discovery or a relay.
///
/// The rendezvous mirror already carries where the computer actually is, and the
/// client fetches it while assembling a relay rung. Discarding those addresses
/// made a nearby phone dial a stale cached location and reach the same computer through
/// the cloud while the correct location was already in memory.
///
/// Learning costs nothing extra: these are written from a response the dial
/// already made. What they buy is the NEXT dial, which can try them directly and
/// never build a relay rung at all.
struct PeerAddressCache {
    /// Namespaced per peer identity, because an address is only meaningful for
    /// the machine it was learned from — and because a changed pin means a
    /// different machine, whose predecessor's addresses describe a peer that no
    /// longer exists.
    private static func key(peerPublicKeyHex: String) -> String {
        "fed.peer.addresses.\(peerPublicKeyHex.lowercased())"
    }

    private let preferences: SharedPreferences

    init(preferences: SharedPreferences = .current) {
        self.preferences = preferences
    }

    init(defaults: UserDefaults) {
        self.init(preferences: SharedPreferences(shared: defaults, legacy: defaults))
    }

    /// Replaces what is held for this peer.
    ///
    /// A whole-set replacement rather than a merge: the mirror describes where
    /// the peer is NOW, and an address it has stopped publishing is one this
    /// device should stop trying. Merging would accumulate every address the computer
    /// has ever had and dial them all.
    ///
    /// An empty set is ignored rather than stored. A mirror read that returned
    /// nothing is far more likely to mean the read failed than that the computer has
    /// no addresses, and forgetting on that would throw away the very thing that
    /// rescues the next dial.
    ///
    /// Returns whether what is held changed. Every dial reads the mirror, and
    /// it usually says what it said last time.
    @discardableResult
    func store(addresses: [String], peerPublicKeyHex: String) -> Bool {
        let cleaned = addresses
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.isEmpty == false }
        guard cleaned.isEmpty == false else { return false }
        guard cleaned != self.addresses(peerPublicKeyHex: peerPublicKeyHex) else { return false }
        let key = Self.key(peerPublicKeyHex: peerPublicKeyHex)
        preferences.store(forKey: key).set(cleaned, forKey: key)
        return true
    }

    func addresses(peerPublicKeyHex: String) -> [String] {
        let key = Self.key(peerPublicKeyHex: peerPublicKeyHex)
        return preferences.store(forKey: key).stringArray(forKey: key) ?? []
    }

    func forget(peerPublicKeyHex: String) {
        preferences.forget(Self.key(peerPublicKeyHex: peerPublicKeyHex))
        forgetProvenPublicAddress(peerPublicKeyHex: peerPublicKeyHex)
    }

    // Keep an authenticated public endpoint out of the learned LAN rung.
    private static func provenPublicKey(peerPublicKeyHex: String) -> String {
        "\(key(peerPublicKeyHex: peerPublicKeyHex)).proven-public"
    }

    private static let provenPublicLifetime: TimeInterval = 24 * 60 * 60
    private static let provenPublicLock = NSLock()

    func recordProvenPublicAddress(_ endpoint: String, peerPublicKeyHex: String, at now: Date) {
        let key = Self.provenPublicKey(peerPublicKeyHex: peerPublicKeyHex)
        Self.provenPublicLock.withLock {
            // An in-flight dial can reach ready while unpairing. Check the saved
            // list under the same lock used to forget removed computers, so
            // the finished dial cannot restore their addresses.
            guard PairedComputerList.load(preferences: preferences).contains(where: { $0.id == peerPublicKeyHex })
            else { return }
            let record: [String: Any] = ["endpoint": endpoint, "provedAt": now]
            preferences.store(forKey: key).set(record, forKey: key)
        }
    }

    func provenPublicAddress(peerPublicKeyHex: String, now: Date) -> String? {
        let key = Self.provenPublicKey(peerPublicKeyHex: peerPublicKeyHex)
        return Self.provenPublicLock.withLock {
            guard let record = preferences.store(forKey: key).dictionary(forKey: key),
                  let endpoint = record["endpoint"] as? String,
                  let provedAt = record["provedAt"] as? Date
            else { return nil }
            let age = now.timeIntervalSince(provedAt)
            guard age >= 0, age < Self.provenPublicLifetime else {
                preferences.forget(key)
                return nil
            }
            return endpoint
        }
    }

    func forgetProvenPublicAddress(peerPublicKeyHex: String, matching endpoint: String? = nil) {
        let key = Self.provenPublicKey(peerPublicKeyHex: peerPublicKeyHex)
        Self.provenPublicLock.withLock {
            if let endpoint {
                let saved = preferences.store(forKey: key).dictionary(forKey: key)?["endpoint"] as? String
                guard saved == endpoint else { return }
            }
            preferences.forget(key)
        }
    }
}

/// Finds which of several addresses answers, by asking them all at once.
///
/// The transport's ladder tries rungs one at a time and gives each its full
/// deadline before moving on, so a dead address ahead of a live one is paid for
/// in seconds. Ordering helps and cannot fix it: whichever address is first,
/// something has to be wrong first for the ordering to matter.
///
/// Racing removes the question. These probes are side-effect free — a TCP
/// connection either completes or does not — which is what makes them safe to
/// send in parallel. THE RELAY RUNG IS NOT, and must never join this race:
/// asking for a relay grant sends the peer to wait at a meeting point for the
/// grant's whole lifetime, so a relay attempt that loses a race leaves the computer
/// parked at a pipe nobody is coming to. That cost a minute per connection when
/// it was built eagerly, and it is why relay stays lazy while these do not.
///
/// Answering here proves only that something accepted a connection. Who it is
/// remains the handshake's question, exactly as for every other rung.
enum FastestAddress {
    /// The first address to accept a connection, or nothing if none does.
    static func firstToAnswer(
        among addresses: [(host: String, port: UInt16)],
        within timeout: Duration = .seconds(2)
    ) async -> (host: String, port: UInt16)? {
        guard addresses.isEmpty == false else { return nil }
        // A lone address is probed like any other. Returning it unprobed looked
        // free — the dial repeats the attempt anyway — but "answered" is what
        // decides whether the ladder stops here or goes on to discovery, and a
        // single stale cache entry then blocked discovery outright: the dial
        // failed on the computer's old address and nothing ever asked the network
        // where the computer had moved to.

        let deadline = ContinuousClock.now.advanced(by: timeout)
        return await withTaskGroup(of: (host: String, port: UInt16)?.self) { group in
            for address in addresses {
                group.addTask { await probe(address, deadline: deadline) }
            }
            // The first non-nil answer wins and the rest are cancelled: a race
            // whose losers keep running holds sockets open against machines that
            // are not there.
            for await result in group where result != nil {
                group.cancelAll()
                return result
            }
            return nil
        }
    }

    /// Whether one endpoint accepted a connection before a shared round deadline.
    static func answers(
        _ address: (host: String, port: UInt16),
        before deadline: ContinuousClock.Instant
    ) async -> Bool {
        await probe(address, deadline: deadline) != nil
    }

    private static func probe(
        _ address: (host: String, port: UInt16),
        deadline: ContinuousClock.Instant
    ) async -> (host: String, port: UInt16)? {
        let box = ProbeBox(address: address)
        // Cancellation has to reach the socket, or losing the race costs as much
        // as winning it. A probe waiting on a machine that is not there answers
        // only at its deadline, and a task group does not return until every
        // child has finished — so without this the caller waits out the SLOWEST
        // probe having already known the answer, which is the serial cost the
        // race exists to avoid.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.adopt(continuation)
                let connection = NWConnection(
                    host: NWEndpoint.Host(address.host),
                    port: NWEndpoint.Port(rawValue: address.port) ?? .any,
                    using: .tcp)
                box.adopt(connection)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: box.finish(answered: true)
                    case .failed, .cancelled: box.finish(answered: false)
                    default: break
                    }
                }
                connection.start(queue: .global(qos: .userInitiated))
                box.adopt(Task {
                    try? await ContinuousClock().sleep(until: deadline)
                    box.finish(answered: false)
                })
            }
        } onCancel: {
            box.finish(answered: false)
        }
    }
}

/// Answers a probe exactly once.
///
/// The ready callback, a failure and the deadline all race, and a continuation
/// resumed twice is a crash rather than a wrong answer.
private final class ProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>?
    private var connection: NWConnection?
    private var deadline: Task<Void, Never>?
    private var answered: Bool?
    private let address: (host: String, port: UInt16)

    init(address: (host: String, port: UInt16)) {
        self.address = address
    }

    /// Takes the continuation, answering at once if the outcome already arrived.
    ///
    /// Cancellation can land before the continuation is installed, and a result
    /// recorded against nothing would leave the caller waiting forever.
    func adopt(_ continuation: CheckedContinuation<(host: String, port: UInt16)?, Never>) {
        lock.lock()
        if let settled = answered {
            lock.unlock()
            continuation.resume(returning: settled ? address : nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func adopt(_ connection: NWConnection) {
        lock.lock()
        let alreadySettled = answered != nil
        self.connection = connection
        lock.unlock()
        if alreadySettled { connection.cancel() }
    }

    func adopt(_ deadline: Task<Void, Never>) {
        lock.lock()
        let alreadySettled = answered != nil
        self.deadline = deadline
        lock.unlock()
        if alreadySettled { deadline.cancel() }
    }

    func finish(answered outcome: Bool) {
        lock.lock()
        guard answered == nil else { lock.unlock(); return }
        answered = outcome
        let pending = continuation
        let socket = connection
        let timer = deadline
        continuation = nil
        lock.unlock()

        socket?.cancel()
        timer?.cancel()
        pending?.resume(returning: outcome ? address : nil)
    }
}

/// Authenticated routed-private connections valid only on one observed network path.
///
/// A private address can name unrelated machines on two networks. Keeping these
/// proofs in memory and changing their namespace with the path prevents a connection
/// observed at home from authorizing the same address after a Wi-Fi or cellular hop.
struct NetworkScopedReachabilityCache {
    private var networkID: String?
    private var verifiedEndpointKeys = Set<String>()

    mutating func verified(
        among addresses: [(host: String, port: UInt16)],
        on networkID: String
    ) -> [(host: String, port: UInt16)] {
        move(to: networkID)
        return addresses.filter { verifiedEndpointKeys.contains(PeerAddressSelection.endpointKey($0)) }
    }

    mutating func record(
        _ addresses: [(host: String, port: UInt16)],
        on networkID: String
    ) {
        move(to: networkID)
        verifiedEndpointKeys.formUnion(addresses.map(PeerAddressSelection.endpointKey))
    }

    mutating func reset() {
        networkID = nil
        verifiedEndpointKeys.removeAll()
    }

    private mutating func move(to currentNetworkID: String) {
        guard networkID != currentNetworkID else { return }
        networkID = currentNetworkID
        verifiedEndpointKeys.removeAll()
    }
}

/// Public or routed-private addresses whose direct dial failed after a TCP answer,
/// remembered for one network path and a few minutes.
///
/// An open port is not the computer: a router's DMZ host, or a forward to the wrong
/// machine, answers the probe and then fails the Noise handshake. Without this
/// memory every poll would probe, win, spend one of the computer's handshakes and fail
/// again, and the relay would never be tried.
///
/// Keyed on `ObservedNetwork.pathIdentity()`, the device's current interface
/// addresses, the same way as `NetworkScopedReachabilityCache`: an entry learned
/// on one network says nothing about another, so moving to a new path forgets
/// everything.
struct NetworkScopedHandshakeFailures {
    /// Five minutes. The surfaces poll every few seconds and the computer allows one
    /// handshake per 10 seconds once the burst is spent, so a memory much shorter
    /// than a minute would let polling keep spending handshakes on an address that
    /// has already failed. Much longer, and a computer whose port forward was just
    /// repaired (router restart, renewed UPnP mapping) stays on the slower relay
    /// longer than someone testing it would wait. A path change clears it anyway.
    static let lifetimeNanos: UInt64 = 300_000_000_000

    private var networkID: String?
    private var failedAtNanos: [String: UInt64] = [:]

    var hasEntries: Bool { !failedAtNanos.isEmpty }

    func remainingSeconds(_ endpointKey: String, on networkID: String, nowNanos: UInt64) -> Double? {
        guard self.networkID == networkID, let failedAt = failedAtNanos[endpointKey] else { return nil }
        let elapsed = nowNanos &- failedAt
        guard elapsed < Self.lifetimeNanos else { return nil }
        return Double(Self.lifetimeNanos - elapsed) / 1_000_000_000
    }

    mutating func hasRecentFailure(_ endpointKey: String, on networkID: String, nowNanos: UInt64) -> Bool {
        move(to: networkID)
        guard let failedAt = failedAtNanos[endpointKey] else { return false }
        if nowNanos &- failedAt < Self.lifetimeNanos { return true }
        failedAtNanos[endpointKey] = nil
        return false
    }

    mutating func record(_ endpointKey: String, on networkID: String, nowNanos: UInt64) {
        move(to: networkID)
        failedAtNanos[endpointKey] = nowNanos
    }

    mutating func reset() {
        networkID = nil
        failedAtNanos.removeAll()
    }

    private mutating func move(to currentNetworkID: String) {
        guard networkID != currentNetworkID else { return }
        networkID = currentNetworkID
        failedAtNanos.removeAll()
    }
}

struct RoutedPrivateAddressPlan {
    let addresses: [(host: String, port: UInt16)]
    let newlyAnswered: [(host: String, port: UInt16)]
    let diagnostics: [String]
}

private struct RoutedPrivateProbeCandidate: Sendable {
    let index: Int
    let host: String
    let port: UInt16

    var endpoint: (host: String, port: UInt16) { (host, port) }
}

typealias RoutedPrivateAddressProbe = @Sendable (
    _ address: (host: String, port: UInt16),
    _ deadline: ContinuousClock.Instant
) async -> Bool

/// Chooses which learned addresses are worth dialling from where this device
/// currently sits.
enum PeerAddressSelection {
    /// A speculative routed-LAN check gets one small slice of a cold dial. LAN TCP
    /// handshakes normally finish in milliseconds; 300 ms tolerates mobile scheduling
    /// jitter while keeping relay fallback well below the transport's multi-second rung.
    static let routedPrivateProbeDeadlineMilliseconds = 300
    static let routedPrivateProbeDeadline: Duration = .milliseconds(
        routedPrivateProbeDeadlineMilliseconds)

    /// A public address gets one second to answer: cellular round trips to a home
    /// line are tens of milliseconds, so a live address answers well inside it,
    /// while a dead one delays the relay fallback by no more than this.
    static let publicProbeDeadlineMilliseconds = 1000
    static let publicProbeDeadline: Duration = .milliseconds(publicProbeDeadlineMilliseconds)

    /// Adds RFC1918 endpoints whose TCP service answers, without weakening the
    /// subnet rule for any other address.
    ///
    /// Callers supply only addresses from the paired peer's self-reported mirror
    /// rows. Public, malformed and non-RFC1918 private entries are never handed to
    /// the probe, and every eligible endpoint shares one absolute deadline.
    static func dialableVerifyingRoutedPrivate(
        addresses: [String],
        observedNetwork: FedObservedNetworkSnapshot,
        cachedVerified: [(host: String, port: UInt16)] = [],
        failedEndpointKeys: Set<String> = [],
        within timeout: Duration = routedPrivateProbeDeadline,
        skipped: @Sendable (String, ConnectionLog.Cause) -> Void = { _, _ in },
        probe: @escaping RoutedPrivateAddressProbe = { address, deadline in
            await FastestAddress.answers(address, before: deadline)
        }
    ) async -> RoutedPrivateAddressPlan {
        let cachedKeys = Set(cachedVerified.map(endpointKey))
        var seen = Set<String>()
        var parsed: [RoutedPrivateProbeCandidate] = []
        var diagnostics: [String] = []
        var accepted = Set<Int>()
        var probes: [RoutedPrivateProbeCandidate] = []

        for entry in addresses {
            guard let endpoint = splitHostPort(entry) else {
                skipped(entry, .invalid)
                diagnostics.append("probe \(entry): skipped (invalid endpoint)")
                continue
            }
            let key = endpointKey(endpoint)
            guard seen.insert(key).inserted else {
                skipped(key, .duplicates)
                diagnostics.append("probe \(key): skipped (duplicate)")
                continue
            }
            let candidate = RoutedPrivateProbeCandidate(
                index: parsed.count, host: endpoint.host, port: endpoint.port)
            parsed.append(candidate)

            if FedManagementClient.hostIsOnObservedSubnet(
                endpoint.host, observedNetwork: observedNetwork)
            {
                accepted.insert(candidate.index)
                diagnostics.append("probe \(key): skipped (observed subnet)")
            } else if ObservedNetwork.isRFC1918(endpoint.host) == false {
                skipped(key, .noScope)
                diagnostics.append("probe \(key): skipped (not RFC1918)")
            } else if failedEndpointKeys.contains(key) {
                diagnostics.append("probe \(key): skipped, its handshake failed on this network")
            } else if cachedKeys.contains(key) {
                accepted.insert(candidate.index)
                diagnostics.append("probe \(key): reused answer on current network")
            } else {
                probes.append(candidate)
            }
        }

        let deadline = ContinuousClock.now.advanced(by: timeout)
        let outcomes = await withTaskGroup(of: (Int, Bool).self) { group in
            for candidate in probes {
                group.addTask {
                    (candidate.index, await probe(candidate.endpoint, deadline))
                }
            }
            var outcomes: [Int: Bool] = [:]
            for await (index, answered) in group {
                outcomes[index] = answered
            }
            return outcomes
        }

        var newlyAnswered: [(host: String, port: UInt16)] = []
        for candidate in probes {
            let key = endpointKey(candidate.endpoint)
            if outcomes[candidate.index] == true {
                accepted.insert(candidate.index)
                newlyAnswered.append(candidate.endpoint)
                diagnostics.append("probe \(key): answered")
            } else {
                diagnostics.append("probe \(key): no answer before shared deadline")
            }
        }

        let dialable = parsed
            .filter { accepted.contains($0.index) }
            .map(\.endpoint)
            .sorted { left, right in
                let leftMesh = ObservedNetwork.isMeshAddress(left.host)
                let rightMesh = ObservedNetwork.isMeshAddress(right.host)
                return leftMesh != rightMesh ? rightMesh : false
            }
        return RoutedPrivateAddressPlan(
            addresses: dialable,
            newlyAnswered: newlyAnswered,
            diagnostics: diagnostics)
    }

    static func endpointKey(_ address: (host: String, port: UInt16)) -> String {
        address.host.contains(":")
            ? "[\(address.host)]:\(address.port)"
            : "\(address.host):\(address.port)"
    }

    /// The addresses worth trying, and only those.
    ///
    /// A learned address is a HINT ABOUT WHERE, never about who: dialling one
    /// proves nothing, because the Noise handshake pins identity for every direct
    /// address. So the only question here is reachability.
    ///
    /// The computer publishes its whole set — an IPv4 LAN address, a mesh address,
    /// unique-local IPv6, and public IPv6. From a phone on a café network none of
    /// the private ones can be reached, and dialling them in turn reproduces the
    /// stall this exists to remove. Only addresses this device can plausibly
    /// route to survive.
    ///
    /// Membership is asked of the one place that already knows. A second copy of
    /// subnet arithmetic is a copy that will drift from the one the dial ladder
    /// uses to decide whether a relay rung is needed, and the two disagreeing is
    /// how a device mints a grant for a peer it could have reached directly.
    static func dialable(
        addresses: [String],
        skipped: (String, ConnectionLog.Cause) -> Void = { _, _ in },
        isReachable: (String) -> Bool = FedManagementClient.hostIsOnObservedSubnet,
        isMesh: (String) -> Bool = ObservedNetwork.isMeshAddress
    ) -> [(host: String, port: UInt16)] {
        var seen = Set<String>()
        let reachable = addresses.compactMap { entry -> (host: String, port: UInt16)? in
            guard let split = splitHostPort(entry) else {
                skipped(entry, .invalid)
                return nil
            }
            guard seen.insert("\(split.host):\(split.port)").inserted else {
                skipped(endpointKey(split), .duplicates)
                return nil
            }
            guard isReachable(split.host) else {
                skipped(endpointKey(split), .noScope)
                return nil
            }
            return split
        }
        // THE ONE ON THIS DEVICE'S OWN NETWORK FIRST, and this is not cosmetic.
        //
        // A dial that cannot connect waits out its full stage deadline before the
        // next rung is tried, so ordering decides how long a connection takes.
        // Measured: a mesh address tried first cost three seconds before the LAN
        // address behind it connected — a peer that is one hop away on the same
        // network, reached fourth-fastest because it was queued second.
        //
        // A mesh address is reachable from anywhere the mesh is up, which is
        // exactly why it is the WORSE first guess: it stays plausible everywhere,
        // so it is never ruled out cheaply, while a same-network address either
        // answers immediately or is not there at all.
        return reachable.sorted { left, right in
            let leftMesh = isMesh(left.host)
            let rightMesh = isMesh(right.host)
            if leftMesh != rightMesh { return rightMesh }
            return false
        }
    }

    /// Splits a published address into its host and port.
    ///
    /// The mirror publishes addresses WITH ports, and IPv6 arrives bracketed —
    /// `192.168.1.109:7841` and `[fd12:...:ded2]:7841`. Splitting on the last
    /// colon would take an IPv6 address apart in the middle, so the bracketed
    /// form is unwrapped first and its port read from after the closing bracket.
    static func splitHostPort(_ entry: String) -> (host: String, port: UInt16)? {
        let text = entry.trimmingCharacters(in: .whitespaces)
        guard text.isEmpty == false else { return nil }

        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            guard rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) else { return nil }
            return host.isEmpty ? nil : (host, port)
        }

        guard let colon = text.lastIndex(of: ":") else { return nil }
        // More than one colon and no brackets is a bare IPv6 address, which
        // carries no port to read.
        guard text.filter({ $0 == ":" }).count == 1 else { return nil }
        let host = String(text[text.startIndex..<colon])
        guard let port = UInt16(text[text.index(after: colon)...]), host.isEmpty == false else {
            return nil
        }
        return (host, port)
    }
}
