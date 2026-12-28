import Foundation
import Network
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Picking the address that answers, by asking them all at once.
///
/// These run against a real listener on this machine rather than a stand-in,
/// because the property under test is what the network does with a connection
/// attempt, and a double would be asserting my own model of that.
@Suite("fastest address")
struct FastestAddressTests {
    /// A port nothing listens on, in the range reserved for ephemeral use.
    private static let deadPort: UInt16 = 9

    /// Opens a listener and hands back its port, closing it afterwards.
    private func withListener(_ body: (UInt16) async throws -> Void) async throws {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: .global())
        defer { listener.cancel() }

        // Waits for a port that is actually assigned, not merely present. A
        // listener reports port 0 between starting and binding, and 0 is non-nil
        // — so waiting for non-nil returns immediately with a port nothing can
        // ever answer on, and every assertion below fails for a reason that has
        // nothing to do with what is being tested.
        var waited = 0
        while (listener.port?.rawValue ?? 0) == 0 && waited < 300 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        let port = try #require(listener.port?.rawValue, "the listener never bound a port")
        #expect(port != 0, "the listener is still on the placeholder port")
        try await body(port)
    }

    /// The dead address being FIRST is the whole point.
    ///
    /// Serial trying returns the first entry or waits out its deadline; only a
    /// race can pass this while the live address sits second.
    @Test func aDeadAddressFirstDoesNotWin() async throws {
        try await withListener { port in
            let winner = await FastestAddress.firstToAnswer(
                among: [("127.0.0.1", Self.deadPort), ("192.0.2.1", 7841), ("127.0.0.1", port)],
                within: .seconds(20)) // ends at the first answer; a busy machine has needed more than two seconds for it

            #expect(winner?.host == "127.0.0.1", "an address that cannot answer was chosen")
            #expect(winner?.port == port, "the live address was not the one returned")
        }
    }

    /// The probes genuinely overlap rather than running in turn.
    ///
    /// Six addresses that will never answer, one that will. Tried one at a time
    /// each would wait out its own deadline, so the total would be several times
    /// the timeout; raced, the answer arrives in about the time of the fastest.
    /// This is the assertion that fails if the parallelism is quietly lost.
    @Test func theProbesRunAtTheSameTime() async throws {
        try await withListener { port in
            // Addresses in the documentation range, which routes nowhere: these
            // hang until their deadline rather than refusing quickly, which is
            // what makes the serial and parallel timings differ.
            var addresses: [(host: String, port: UInt16)] =
                (1...6).map { ("192.0.2.\($0)", UInt16(7841)) }
            addresses.append(("127.0.0.1", port))

            let started = ContinuousClock.now
            let winner = await FastestAddress.firstToAnswer(
                among: addresses, within: .seconds(2))
            let elapsed = ContinuousClock.now - started

            #expect(winner?.port == port, "the only address that could answer did not win")
            #expect(elapsed < .seconds(2), """
                the race took as long as a single probe's deadline, so the probes \
                are running in turn rather than together
                """)
        }
    }

    @Test func nothingAnsweringYieldsNothing() async throws {
        let winner = await FastestAddress.firstToAnswer(
            among: [("192.0.2.1", 7841), ("192.0.2.2", 7841)],
            within: .milliseconds(300))

        #expect(winner == nil, """
            an address was reported as answering when none did, which would queue \
            a rung that cannot connect
            """)
    }

    /// A lone address is probed, not trusted.
    ///
    /// "Answered" is the rung's verdict: it decides whether the ladder dials
    /// this address or goes on to discovery. Returning a single cached address
    /// unprobed once left a device dialling the computer's old address and never
    /// asking the network where it had moved — the dial failed, and discovery
    /// never ran because the cache had already "won".
    @Test func aLoneDeadAddressYieldsNothing() async throws {
        let winner = await FastestAddress.firstToAnswer(
            among: [("127.0.0.1", Self.deadPort)], within: .seconds(2))

        #expect(winner == nil, """
            a single address nothing listens on was reported as answering, so a \
            stale cache entry would stop the ladder before discovery
            """)
    }

    @Test func aLoneLiveAddressIsChosen() async throws {
        try await withListener { port in
            let winner = await FastestAddress.firstToAnswer(
                among: [("127.0.0.1", port)], within: .seconds(2))
            #expect(winner?.port == port)
        }
    }
}
