import Foundation
import Testing

@testable import Alfonso

/// What the phone must compute to recognise the computer on the local network.
///
/// Both values here are pinned against the ADVERTISER, not against this app's
/// own reading of a contract. A matcher that is merely self-consistent finds
/// nothing and reports the host as absent — which on a network where the host
/// genuinely may be absent is indistinguishable from working correctly. This
/// suite exists because both values were wrong at once and nothing failed.
@Suite("local discovery match")
struct LocalDiscoveryMatchTests {
    /// The digest is the federation layer's transport-key fingerprint.
    ///
    /// The key is invented and its fingerprint was made outside this app, by the
    /// daemon's rule: the first 16 bytes of SHA-256 over the raw key. So the
    /// derivation is checked against another implementation, not against itself.
    @Test func theDigestMatchesTheFederationFingerprint() throws {
        let deviceKey = "89cf8a1598f22747d7749d71b074ce36d1b894936a1f0d0ceb2094d0fb6553a6"
        let key = try #require(HexEncoding.decode(deviceKey))

        let fingerprint = FedManagementClient.localDiscoveryFingerprint(key)

        #expect(fingerprint == "ec2525531d1d24d613cdc1432f7e39fa", """
            the digest does not match the fingerprint the daemon files this exact \
            device under, so an advertisement for it would never be recognised
            """)
    }

    /// Sixteen bytes, not the sealing domain's eight.
    ///
    /// Stated as its own assertion because the shorter value is a plausible
    /// mistake — it is the length the push envelope uses to name a key — and its
    /// only symptom is a browse that matches nothing.
    @Test func theDigestIsSixteenBytes() throws {
        let key = try #require(HexEncoding.decode(String(repeating: "ab", count: 32)))

        let fingerprint = FedManagementClient.localDiscoveryFingerprint(key)

        #expect(fingerprint.count == 32, """
            the fingerprint is \(fingerprint.count / 2) bytes rather than 16, so it \
            cannot equal what is advertised
            """)
    }

    /// The record's key is spelled the way the advertiser spells it.
    @Test func theRecordKeyIsSpelledAsAdvertised() {
        #expect(LocalPeerBrowser.fingerprintKey == "fingerprint", """
            the record is read under a different key than it is written, so every \
            advertisement is skipped as unrecognised
            """)
    }

    @Test func theServiceTypeIsTheAdvertisedOne() {
        #expect(LocalPeerBrowser.serviceType == "_cortexkit._tcp")
    }
}
