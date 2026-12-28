import CryptoKit
import Foundation
import Security
import Synchronization
import Testing
@testable import Alfonso

/// The time a test's stores see, which moves only when the test says so.
final class MovableClock: Sendable {
    private let time: Synchronization.Mutex<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { time = Synchronization.Mutex(start) }

    var now: Date { time.withLock { $0 } }

    func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    func advance(days: Double) { advance(days * 24 * 60 * 60) }
}

/// A phone's sealing keys in a keychain in memory, with a clock of its own.
///
/// Tests compare public keys only, so that no failure text can show a private
/// one.
struct SealingKeyPhone {
    static let service = "tests.earlier-sealing-keys"
    let keychain = FakeKeychain()
    let clock = MovableClock()

    var keys: PushSealingKey {
        PushSealingKey(service: Self.service, account: "seal", accessGroup: nil, calls: keychain, now: { [clock] in clock.now })
    }

    /// Replaces the published key and returns the public half of the new one.
    @discardableResult
    func replaceKey() throws -> String {
        let rotation = try keys.beginRotation()
        try keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        try keys.completeRotation(rotation)
        return rotation.newPublicKeyHex
    }

    /// The public halves of every key that opens an alert, in the order tried.
    func opening() throws -> [String] {
        try keys.privateKeys().map { HexEncoding.encode($0.publicKey.rawRepresentation) }
    }

    /// The names of the earlier keys' items.
    var earlierItems: [String] {
        keychain.items.keys.map(\.account).filter { $0.hasPrefix("seal.earlier.") }.sorted()
    }

    func item(_ account: String) -> FakeKeychain.Entry? {
        keychain.items.first { $0.key.account == account }?.value
    }

    /// The generation written in an item, which follows its four-byte marker.
    func generation(of account: String) -> UInt64? {
        item(account)?.data.dropFirst(4).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}
