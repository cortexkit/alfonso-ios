import Foundation
import Network
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Turning a discovered computer into an address the dial can use.
///
/// Finding the computer's advertisement is only half of local discovery: the address
/// it resolves to must survive the dial's own parsing, and the resolution must be
/// given time to finish. Either failing drops a computer that is in the same room, and
/// the dial quietly falls back to the relay.
@Suite("local peer resolution")
struct LocalPeerResolutionTests {

    /// An IPv4 answer is written plainly; an IPv6 one is bracketed so its colons
    /// are not mistaken for the port separator.
    @Test func resolvedAddressesSurviveTheDialsParsing() throws {
        let port = try #require(NWEndpoint.Port(rawValue: 7841))

        let v4Host = try #require(IPv4Address("192.168.1.109"))
        let v4 = LocalPeerBrowser.dialableAddress(host: .ipv4(v4Host), port: port)
        #expect(v4 == "192.168.1.109:7841")

        let v6Host = try #require(IPv6Address("fd38::ded2"))
        let v6 = try #require(LocalPeerBrowser.dialableAddress(host: .ipv6(v6Host), port: port))
        #expect(v6 == "[fd38::ded2]:7841")
        let split = try #require(PeerAddressSelection.splitHostPort(v6), """
            the IPv6 address is not bracketed, so the dial reads it as carrying no port \
            and drops it
            """)
        #expect(split.host == "fd38::ded2")
        #expect(split.port == 7841)
    }

    /// A link-local IPv6 address needs its interface scope to be dialled, and the
    /// dial takes a host as text; written without the scope it names no network.
    /// It is dropped rather than kept as though it were dialable.
    @Test func aLinkLocalAddressIsNotPresentedAsDialable() throws {
        let port = try #require(NWEndpoint.Port(rawValue: 7841))
        let linkLocal = try #require(IPv6Address("fe80::1c2b:3aff:fe4d:5e6f"))

        #expect(LocalPeerBrowser.dialableAddress(host: .ipv6(linkLocal), port: port) == nil)
    }

    /// A match found late in the browse window still gets its address.
    ///
    /// The browse returns its match just before its own deadline would have
    /// passed, and resolving that match takes longer than the whole browse window.
    /// Resolution has its own deadline, so the answer still arrives.
    @Test func aLateMatchIsResolvedPastTheBrowseDeadline() async {
        let browseDeadline = Duration.milliseconds(100)
        let addresses = await LocalPeerBrowser.discover(
            resolveTimeout: .seconds(5),
            browse: {
                try? await Task.sleep(for: .milliseconds(80))
                return ["mac"]
            },
            resolveOne: { _ in
                // Longer than the browse window, well inside the resolution one.
                try? await Task.sleep(for: browseDeadline * 3)
                return "192.168.1.109:7841"
            })

        #expect(addresses == ["192.168.1.109:7841"], """
            resolution was cut off before its own deadline, so a computer found on this \
            network was dropped
            """)
    }

    /// Matches resolve at the same time rather than one after another.
    ///
    /// Each stand-in resolution answers only once every one of them has started.
    /// Resolved together they all answer; resolved one at a time the first waits
    /// for the others, which never start, until it gives up with nothing.
    @Test func matchesResolveConcurrently() async {
        let gate = StartGate(expected: 3)
        let addresses = await LocalPeerBrowser.resolve(
            ["a", "b", "c"],
            timeout: .seconds(10),
            resolveOne: { name in
                guard await gate.arriveAndWait(giveUpAfter: .seconds(1)) else { return nil }
                return "\(name):1"
            })

        // Best first: the order of the matches, not the order answers arrived in.
        #expect(addresses == ["a:1", "b:1", "c:1"])
    }

    /// Resolution that has not answered by the deadline is abandoned.
    @Test func resolutionStopsAtItsDeadline() async {
        let clock = ContinuousClock()
        let started = clock.now
        let addresses = await LocalPeerBrowser.resolve(
            ["slow"],
            timeout: .milliseconds(100),
            resolveOne: { _ in
                try? await Task.sleep(for: .seconds(30))
                return "never"
            })

        #expect(addresses.isEmpty)
        #expect(clock.now - started < .seconds(10))
    }
}

/// Lets each caller through only once the expected number have arrived, or tells
/// a caller it gave up waiting.
private actor StartGate {
    private let expected: Int
    private var arrived = 0

    init(expected: Int) {
        self.expected = expected
    }

    func arriveAndWait(giveUpAfter limit: Duration) async -> Bool {
        arrived += 1
        let deadline = ContinuousClock.now + limit
        while arrived < expected, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return arrived >= expected
    }
}
