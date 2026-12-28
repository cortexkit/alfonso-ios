import Foundation
import Network

/// Finds the computer on the local network without asking the cloud.
///
/// Every other way this device learns an address needs something else to be
/// working first: the learned-address cache needs a dial that already
/// succeeded, and the rendezvous mirror needs the internet. So with the WAN
/// down, a phone and a computer in the same room cannot find each other — which is
/// the situation a reader is least able to diagnose, because everything looks
/// fine except the one thing they want.
///
/// The result is an ADDRESS HINT and nothing more. Discovery says where to
/// knock; the Noise handshake against a pinned key says who answered, exactly
/// as it does for every learned address. A machine that advertises itself as
/// the paired computer and is not it fails at the handshake, so the browse
/// does not have to be trusted — only bounded.
package struct LocalPeerBrowser {
    /// The service the host advertises its federation listener under.
    package static let serviceType = "_cortexkit._tcp"

    /// Identifies WHICH peer an advertisement belongs to.
    ///
    /// The record carries a truncated fingerprint of the host's transport key
    /// rather than the key itself: this device holds the pinned key and can
    /// compute the same digest to match, while an observer on the network learns
    /// that a host is present without gaining identity material.
    /// Spelled as the advertiser spells it. A guessed key name matches nothing
    /// and reports the host as absent, which is indistinguishable from a network
    /// where it genuinely is.
    package static let fingerprintKey = "fingerprint"

    /// How long to wait for the computer's advertisement to appear.
    package var browseTimeout: Duration = .milliseconds(1200)

    /// How long to wait for matched advertisements to resolve to addresses.
    ///
    /// Separate from the browse deadline on purpose. Once a match has been found
    /// the computer IS on this network, and cutting its resolution off with the
    /// browse's clock threw that away: a match seen late in the browse window was
    /// discarded before its address arrived, and the dial fell back to the relay
    /// with the computer in the same room.
    package var resolveTimeout: Duration = .milliseconds(1200)

    /// Addresses advertised for the peer whose fingerprint matches, best first.
    ///
    /// Returns nothing rather than throwing when the network has no such host:
    /// absence is the ordinary case on a network where the computer is not present,
    /// and a rung that reports it as a failure would make every away-from-home
    /// dial look broken.
    package func addresses(matching fingerprint: String) async -> [String] {
        await Self.discover(
            resolveTimeout: resolveTimeout,
            browse: { await matches(for: fingerprint) },
            resolveOne: { endpoint in await Self.resolveOne(endpoint) })
    }

    /// Browses for the advertisement, then resolves every match, each phase under
    /// its own deadline.
    ///
    /// Generic over the endpoint so the phasing can be exercised without a
    /// network. `browse` returns the first matches found, or nothing once its own
    /// deadline passes; resolution then runs under `resolveTimeout` alone.
    package static func discover<Endpoint: Sendable>(
        resolveTimeout: Duration,
        browse: () async -> [Endpoint],
        resolveOne: @escaping @Sendable (Endpoint) async -> String?
    ) async -> [String] {
        let matched = await browse()
        guard matched.isEmpty == false else { return [] }
        return await resolve(matched, timeout: resolveTimeout, resolveOne: resolveOne)
    }

    /// Turns discovered services into addresses that can be dialled, best first.
    ///
    /// A browse yields a SERVICE, not an address — the name of something on the
    /// network rather than a place to connect. Resolving is a separate step and
    /// the system does it by opening a connection, so the address is read from
    /// the path once that connection is ready.
    ///
    /// Every match resolves at the same time, under one shared deadline. One at a
    /// time, each with the full deadline, a slow first match could spend the
    /// whole budget before the second was even tried.
    package static func resolve<Endpoint: Sendable>(
        _ endpoints: [Endpoint],
        timeout: Duration,
        resolveOne: @escaping @Sendable (Endpoint) async -> String?
    ) async -> [String] {
        var found = [String?](repeating: nil, count: endpoints.count)
        var answered = 0
        await withTaskGroup(of: ResolveEvent.self) { group in
            for (index, endpoint) in endpoints.enumerated() {
                group.addTask {
                    ResolveEvent.resolved(index: index, address: await resolveOne(endpoint))
                }
            }
            // The deadline is a member of the group: whichever resolutions have
            // not answered when it fires are abandoned.
            group.addTask {
                try? await Task.sleep(for: timeout)
                return ResolveEvent.deadline
            }
            while let event = await group.next() {
                guard case let .resolved(index, address) = event else { break }
                found[index] = address
                answered += 1
                if answered == endpoints.count { break }
            }
            group.cancelAll()
        }
        return found.compactMap { $0 }
    }

    private enum ResolveEvent: Sendable {
        case resolved(index: Int, address: String?)
        case deadline
    }

    /// The text a dialler can use for a resolved host and port, or nil when the
    /// host cannot be dialled from text.
    ///
    /// IPv6 is bracketed, because host and port are split on the colon and an
    /// unbracketed IPv6 address is read as carrying no port at all. A link-local
    /// IPv6 address is refused rather than written without its interface scope:
    /// without the scope it names no particular network and cannot be dialled,
    /// and keeping it would present an undialable address as a found computer.
    package static func dialableAddress(host: NWEndpoint.Host, port: NWEndpoint.Port) -> String? {
        switch host {
        case let .ipv4(address):
            // Formatted from the bytes, so no interface suffix can ride along.
            let text = address.rawValue.map { String($0) }.joined(separator: ".")
            return "\(text):\(port.rawValue)"
        case let .ipv6(address):
            if address.isLinkLocal { return nil }
            // Rebuilt without its interface, which a routable address does not
            // need and which would otherwise print as a "%en0" suffix.
            guard let bare = IPv6Address(address.rawValue) else { return nil }
            return "[\(bare)]:\(port.rawValue)"
        case let .name(name, _):
            return "\(name):\(port.rawValue)"
        @unknown default:
            return nil
        }
    }

    /// Resolves one advertisement, preferring an IPv4 address.
    ///
    /// The system otherwise races both families and on a dual-stack network often
    /// settles on IPv6, frequently link-local. The local-subnet check that admits
    /// a discovered address reads IPv4, so an IPv4 answer is the one that can be
    /// dialled; any family is tried only when no IPv4 answer comes.
    private static func resolveOne(_ endpoint: NWEndpoint) async -> String? {
        if let v4 = await resolveOne(endpoint, version: .v4) { return v4 }
        if Task.isCancelled { return nil }
        return await resolveOne(endpoint, version: .any)
    }

    private static func resolveOne(
        _ endpoint: NWEndpoint, version: NWProtocolIP.Options.Version
    ) async -> String? {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = version
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let box = AddressBox(connection: connection)
        // Cancellation is how the shared deadline in `resolve` abandons this
        // resolution: it closes the connection and reports nothing.
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    box.arm(continuation)
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            guard case let .hostPort(host, port) = connection.currentPath?.remoteEndpoint
                            else {
                                box.finish(with: nil)
                                return
                            }
                            box.finish(with: dialableAddress(host: host, port: port))
                        case .failed, .cancelled:
                            box.finish(with: nil)
                        default:
                            break
                        }
                    }
                    connection.start(queue: .global(qos: .userInitiated))
                }
            },
            onCancel: { box.finish(with: nil) })
    }

    /// The advertisements carrying this fingerprint, as soon as any appear, or
    /// nothing once the browse deadline passes.
    private func matches(for fingerprint: String) async -> [NWEndpoint] {
        await withCheckedContinuation { continuation in
            let parameters = NWParameters.tcp
            // The whole point is to work with no infrastructure at all, so peer
            // to peer must be permitted rather than relying on a router.
            parameters.includePeerToPeer = true

            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil),
                using: parameters)

            let box = ResultBox(continuation: continuation, browser: browser)

            browser.browseResultsChangedHandler = { results, _ in
                let matched = results.compactMap { result -> NWEndpoint? in
                    guard case let .bonjour(record) = result.metadata,
                          let advertised = record[Self.fingerprintKey],
                          advertised.caseInsensitiveCompare(fingerprint) == .orderedSame
                    else { return nil }
                    return result.endpoint
                }
                // The browse ends at the first match. Resolution follows under
                // its own deadline, so the browse clock cannot cut it off.
                if matched.isEmpty == false { box.finish(with: matched) }
            }

            browser.stateUpdateHandler = { state in
                // A browser that cannot start is the same outcome as a network
                // with nothing on it: no addresses. It is not an error a reader
                // could act on, and reporting it as one would put a diagnostic in
                // front of every dial made away from home.
                if case .failed = state { box.finish(with: []) }
                if case .cancelled = state { box.finish(with: []) }
            }

            browser.start(queue: .global(qos: .userInitiated))

            Task {
                try? await Task.sleep(for: browseTimeout)
                box.finish(with: [])
            }
        }
    }

    package init(browseTimeout: Duration = .milliseconds(1200), resolveTimeout: Duration = .milliseconds(1200)) {
        self.browseTimeout = browseTimeout
        self.resolveTimeout = resolveTimeout
    }
}

/// Delivers one resolution's answer exactly once.
///
/// Three things race here — the connection becoming ready, the connection
/// failing, and cancellation by the shared deadline — and a continuation
/// resumed twice is a crash rather than a wrong answer, so the exclusion has to
/// be explicit rather than implied by ordering. Cancellation can also arrive
/// before the continuation exists, which is why finishing is remembered.
private final class AddressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var finished = false
    private let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    func arm(_ continuation: CheckedContinuation<String?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(with address: String?) {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard alreadyFinished == false else { return }
        connection.cancel()
        pending?.resume(returning: address)
    }
}

/// Delivers the browse's first answer exactly once: a match, a browser failure,
/// or the deadline, whichever comes first.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[NWEndpoint], Never>?
    private let browser: NWBrowser

    init(continuation: CheckedContinuation<[NWEndpoint], Never>, browser: NWBrowser) {
        self.continuation = continuation
        self.browser = browser
    }

    func finish(with endpoints: [NWEndpoint]) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return }
        browser.cancel()
        pending.resume(returning: endpoints)
    }
}
