import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The sealing key has to be the same key every time it is read.
///
/// A registry holds one copy of the public half, written once during enrollment.
/// If the device ever produced a different key afterwards, the registry's copy
/// would be stale and every payload sealed to it would arrive unopenable — which
/// presents as a decryption fault and sends the search to the cryptography rather
/// than to the key's lifetime.
struct SealingKeyStabilityTests {

    /// Repeated reads return one key.
    @Test func theKeyIsStableAcrossReads() throws {
        let first = try PushSealingKey.shared.publicKeyHex()
        let second = try PushSealingKey.shared.publicKeyHex()
        let third = try PushSealingKey.shared.publicKeyHex()

        #expect(first == second)
        #expect(second == third)
        #expect(first.count == 64)
    }

    /// The key survives a fresh accessor over the same keychain item.
    ///
    /// The shared instance could hold the key in memory and satisfy the check
    /// above without anything being stored. A separate accessor reads the
    /// keychain again, so this is the assertion that the key is PERSISTED rather
    /// than remembered \u2014 the property that matters, since the extension is a
    /// different process and shares nothing but the keychain.
    @Test func theKeyIsPersistedNotRemembered() throws {
        // A separate store, addressed to its own keychain item so it cannot
        // collide with the app's. Reading it twice through two instances proves
        // the key is retrieved from the keychain rather than held in memory by a
        // long-lived object — which is what makes it the same key the extension
        // sees, since that runs in a different process sharing only the keychain.
        let service = "io.cortexkit.alfonso.tests.sealstability"
        let account = "probe-\(UUID().uuidString)"
        let first = PushSealingKey(service: service, account: account, accessGroup: nil)
        let second = PushSealingKey(service: service, account: account, accessGroup: nil)

        let created = try first.publicKeyHex()
        let reread = try second.publicKeyHex()

        #expect(created == reread, """
            a second accessor over the same item produced a different key, so the \
            key is remembered rather than stored — and the registry's copy would \
            not be what this device can decrypt with
            """)
    }

    /// Enrollment reads the key rather than creating its own.
    ///
    /// Scanned because running enrollment needs an account and a network. The
    /// property is that the ceremony obtains the key from the same store the
    /// extension reads: a ceremony that generated its own would register a key
    /// this device does not hold, and nothing would fail until the first
    /// notification.
    @Test func enrollmentReadsTheStoredKey() throws {
        let source = try accountClientSource()

        #expect(source.contains("keychain.pushSealingKey.publicKeyHex()"), """
            enrollment does not read the stored sealing key, so what it registers \
            may not be the key this device can decrypt with
            """)
        #expect(!source.contains("Curve25519.KeyAgreement.PrivateKey()"), """
            enrollment constructs a key of its own, which would be registered and \
            then never used to open anything
            """)
    }

    private func accountClientSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let path = root.appendingPathComponent("Alfonso/Enrollment/AccountClient.swift")
        let contents = try String(contentsOf: path, encoding: .utf8)
        // Refuse an empty read here, so the caller's checks cannot pass without
        // having examined real code: its `!contains` assertion is satisfied by
        // any file that says nothing.
        #expect(!contents.isEmpty, "the account client source is empty or missing")
        return contents
    }
}
