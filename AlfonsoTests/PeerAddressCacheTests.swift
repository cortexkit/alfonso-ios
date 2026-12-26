import Foundation
import Testing

@testable import Alfonso

/// The phone learns where the computer is from the computer's own published locations,
/// rather than carrying a manually maintained location in configuration.
@Suite("learned peer addresses")
struct PeerAddressCacheTests {
    private func store() -> (PeerAddressCache, UserDefaults) {
        let suite = "peer-address-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (PeerAddressCache(defaults: defaults), defaults)
    }

    private let peer = "a1b2c3d4dd12ebc5"

    /// Addresses survive to the next dial, which is the one they can rescue.
    @Test func learnedAddressesAreKeptForTheNextDial() {
        let (cache, _) = store()
        cache.store(addresses: ["192.168.1.109:7841", "100.64.10.20:7841"], peerPublicKeyHex: peer)

        #expect(cache.addresses(peerPublicKeyHex: peer)
            == ["192.168.1.109:7841", "100.64.10.20:7841"])
    }

    /// A different peer's addresses are never returned.
    ///
    /// The pinned key changing means a different machine, and its predecessor's
    /// addresses describe a peer that no longer exists. Dialling one is
    /// meaningless, and nothing observable happens until it is dialled — which is
    /// why this is asserted rather than assumed.
    @Test func addressesDoNotCrossPeers() {
        let (cache, _) = store()
        cache.store(addresses: ["192.168.1.109:7841"], peerPublicKeyHex: peer)

        #expect(cache.addresses(peerPublicKeyHex: "deadbeefdeadbeef").isEmpty, """
            addresses learned for one peer are offered for another, so a re-pinned \
            device would dial the previous machine's address
            """)
    }

    /// A read that came back empty does not erase what is held.
    ///
    /// An empty mirror is far more likely to be a failed read than a computer with no
    /// addresses, and forgetting on it would throw away the very thing that
    /// rescues the next dial.
    @Test func anEmptyReadDoesNotForget() {
        let (cache, _) = store()
        cache.store(addresses: ["192.168.1.109:7841"], peerPublicKeyHex: peer)
        cache.store(addresses: [], peerPublicKeyHex: peer)

        #expect(cache.addresses(peerPublicKeyHex: peer) == ["192.168.1.109:7841"])
    }

    /// Storing reports only a change. Every dial reads the mirror, and an
    /// unchanged read must not announce new share facts.
    @Test func storingReportsOnlyAChange() {
        let (cache, _) = store()
        #expect(cache.store(addresses: ["192.168.1.109:7841"], peerPublicKeyHex: peer))
        #expect(!cache.store(addresses: [" 192.168.1.109:7841 "], peerPublicKeyHex: peer))
        #expect(!cache.store(addresses: [], peerPublicKeyHex: peer))
        #expect(cache.store(addresses: ["192.168.1.110:7841"], peerPublicKeyHex: peer))
    }

    /// A later read REPLACES the set rather than adding to it.
    ///
    /// The mirror describes where the peer is now. Merging would accumulate every
    /// address the computer has ever had and dial them all.
    @Test func aLaterReadReplacesTheSet() {
        let (cache, _) = store()
        cache.store(addresses: ["192.168.1.44:7841"], peerPublicKeyHex: peer)
        cache.store(addresses: ["192.168.1.109:7841"], peerPublicKeyHex: peer)

        #expect(cache.addresses(peerPublicKeyHex: peer) == ["192.168.1.109:7841"], """
            an address the computer has stopped publishing is still offered for dialling
            """)
    }
}

/// Which learned addresses are worth dialling from where the device sits.
@Suite("dialable address selection")
struct PeerAddressSelectionTests {
    /// Only addresses this network can plausibly reach are tried.
    ///
    /// The computer publishes its whole set at once. From a phone elsewhere, the LAN
    /// and unique-local entries are unreachable, and dialling them in turn is the
    /// same stall this exists to remove.
    @Test func unreachableAddressesAreNotDialled() {
        let published = [
            "192.168.1.109:7841",
            "[fd12:3456:789a:cd00:ea:6f78:70f3:ded2]:7841",
            "100.64.10.20:7841",
        ]

        let picked = PeerAddressSelection.dialable(
            addresses: published,
            isReachable: { $0 == "192.168.1.109" })

        #expect(picked.map(\.host) == ["192.168.1.109"], """
            an address this network cannot route to was offered for dialling
            """)
        #expect(picked.first?.port == 7841, "the published port was lost")
    }

    /// An IPv6 address is not split down the middle.
    ///
    /// Published addresses carry ports, and IPv6 arrives bracketed. Splitting on
    /// the last colon would take the address apart between its own groups.
    @Test func bracketedAddressesKeepTheirHost() {
        let split = PeerAddressSelection.splitHostPort("[fd12:3456:789a:cd00:ea:6f78:70f3:ded2]:7841")

        #expect(split?.host == "fd12:3456:789a:cd00:ea:6f78:70f3:ded2", """
            a bracketed IPv6 address was parsed as a host and port at the wrong colon
            """)
        #expect(split?.port == 7841)
    }

    /// A bare IPv6 address carries no port and is not guessed at.
    @Test func anUnbracketedIPv6AddressIsRefused() {
        #expect(PeerAddressSelection.splitHostPort("fd12:3456:789a::1") == nil, """
            an address with no port was accepted, so some group of it was read as one
            """)
    }

    /// Learned addresses are read before local discovery is attempted.
    ///
    /// This is the half that silently went missing once: the write path landed,
    /// the component was tested, the suite was green, and the application never
    /// consulted the cache.
    @Test func theLadderConsultsWhatItLearned() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        let source = try String(contentsOf: url, encoding: .utf8)

        #expect(source.contains("PeerAddressSelection.dialable("), """
            nothing filters the learned addresses, so cached locations are never used
            """)
        #expect(source.contains("addressCache.store("), """
            nothing writes learned addresses, so there is never anything to read
            """)

        let learnedAt = try #require(source.range(of: "addressCache.addresses("))
        let discoveredAt = try #require(source.range(of: "LocalPeerBrowser().addresses("))
        #expect(learnedAt.lowerBound < discoveredAt.lowerBound, """
            local discovery runs before the learned-address cache, reversing the dial \
            ladder and paying for a browse when the cache already has an answer
            """)
    }

    /// The same address published twice is dialled once.
    @Test func duplicatesAreCollapsed() {
        let picked = PeerAddressSelection.dialable(
            addresses: ["192.168.1.109:7841", "192.168.1.109:7841"],
            isReachable: { _ in true })

        #expect(picked.count == 1, "the same address was queued for dialling twice")
    }
}
