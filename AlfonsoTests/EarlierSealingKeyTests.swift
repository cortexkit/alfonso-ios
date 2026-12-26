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

/// A replaced sealing key goes on opening alerts until no paired computer can
/// seal to it any more.
struct EarlierSealingKeyTests {
    private let phone = SealingKeyPhone()

    /// A key that a computer took now.
    private func taken(_ key: String) -> TakenSealKey {
        TakenSealKey(publicKeyHex: key, since: LateAlerts.milliseconds(phone.clock.now))
    }

    // MARK: Moving the replaced key

    @Test(arguments: [false, true])
    func aFinishedReplacementKeepsTheOldKeyForOpening(_ byRoute: Bool) throws {
        let old = try phone.keys.privateKey()
        let oldHex = try phone.keys.publicKeyHex()
        let harness = AuthenticatedPushHarness()
        let plaintext = try harness.plaintext(["askId": "ask_sealed_before"])
        let alert = try harness.seal(plaintext, to: old.publicKey)

        let rotation = try phone.keys.beginRotation()
        try phone.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        if byRoute {
            #expect(try phone.keys.routeRegistered(publicKeyHex: rotation.newPublicKeyHex))
        } else {
            try phone.keys.completeRotation(rotation)
        }

        #expect(try phone.keys.storedPublicKeyHexes() == [rotation.newPublicKeyHex])
        #expect(try phone.keys.publicKeyHex() == rotation.newPublicKeyHex)
        #expect(try phone.opening() == [rotation.newPublicKeyHex, oldHex])
        #expect(try harness.open(alert, keys: phone.keys.privateKeys()) == plaintext)
    }

    @Test func anEarlierKeyIsAnItemOfItsOwnThatTheExtensionCanReadOnALockedPhone() throws {
        let old = try phone.keys.publicKeyHex()
        try phone.replaceKey()

        #expect(phone.earlierItems == ["seal.earlier.0"])
        let item = try #require(phone.item("seal.earlier.0"))
        #expect(item.accessible == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(item.data.count == 4 + 8 + 32 + 8)
        #expect(item.data.starts(with: Data("PSKE".utf8)))
        #expect(phone.generation(of: "seal.earlier.0") == 0)
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: item.data.dropFirst(12).prefix(32))
        #expect(HexEncoding.encode(key.publicKey.rawRepresentation) == old)
        let replacedAt = item.data.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        #expect(replacedAt == 1_800_000_000_000)
    }

    @Test func threeKeysOpenAfterTwoReplacementsWithASilentComputer() throws {
        let first = try phone.keys.publicKeyHex()
        let second = try phone.replaceKey()
        let third = try phone.replaceKey()
        phone.clock.advance(days: 60)

        try phone.keys.forgetEarlierKeys(pairedComputers: ["a", "b"]) { $0 == "a" ? taken(third) : nil }

        #expect(try phone.opening() == [third, second, first])
    }

    /// The app stops after the earlier key was stored and before its slot is
    /// emptied. The key is then in both places, which harms nothing.
    @Test func aStopInTheMiddleOfTheMoveLosesNothing() throws {
        let old = try phone.keys.publicKeyHex()
        let rotation = try phone.keys.beginRotation()
        try phone.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)

        phone.keychain.stop(afterChanges: 1)
        #expect(throws: PushSealingKey.Failure.keychain(FakeKeychain.stopped)) {
            try phone.keys.completeRotation(rotation)
        }
        phone.keychain.relaunch()

        #expect(phone.earlierItems == ["seal.earlier.0"])
        #expect(try phone.keys.storedPublicKeyHexes() == [old, rotation.newPublicKeyHex])
        #expect(try phone.opening() == [old, rotation.newPublicKeyHex], "a key in both places is tried once")

        #expect(try phone.keys.routeRegistered(publicKeyHex: rotation.newPublicKeyHex))
        #expect(try phone.keys.storedPublicKeyHexes() == [rotation.newPublicKeyHex])
        #expect(try phone.opening() == [rotation.newPublicKeyHex, old])
    }

    @Test func anotherKeyUnderTheSameNameStopsTheMove() throws {
        let old = try phone.keys.publicKeyHex()
        let rotation = try phone.keys.beginRotation()
        try phone.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        let stranger = Curve25519.KeyAgreement.PrivateKey()
        phone.keychain.plant(
            Data("PSKE".utf8) + Data(count: 8) + stranger.rawRepresentation + Data(count: 8),
            service: SealingKeyPhone.service, account: "seal.earlier.0")

        #expect(throws: PushSealingKey.Failure.earlierKeyConflict) { try phone.keys.completeRotation(rotation) }

        #expect(try phone.keys.storedPublicKeyHexes() == [old, rotation.newPublicKeyHex])
        #expect(try phone.opening()
                == [old, rotation.newPublicKeyHex, HexEncoding.encode(stranger.publicKey.rawRepresentation)])
    }

    @Test func aFailedCopyLeavesTheKeyInItsSlot() throws {
        let old = try phone.keys.publicKeyHex()
        let rotation = try phone.keys.beginRotation()
        phone.keychain.fail { $0.operation == .add ? errSecInteractionNotAllowed : nil }

        #expect(throws: PushSealingKey.Failure.keychain(errSecInteractionNotAllowed)) {
            try phone.keys.completeRotation(rotation)
        }
        #expect(try phone.keys.storedPublicKeyHexes() == [old, rotation.newPublicKeyHex])
    }

    /// The publisher says when it finished a replacement, so that the app can
    /// tell the computers. An ordinary registration at launch finishes none.
    @MainActor
    @Test func thePublisherSaysOnceThatItFinishedAReplacement() async throws {
        _ = try phone.keys.publicKeyHex()
        #expect(try await !PushRoutePublisher.publish(keys: phone.keys) { _ in })
        let rotation = try phone.keys.beginRotation()
        try phone.keys.recordEnrolled(publicKeyHex: rotation.newPublicKeyHex)
        #expect(try await PushRoutePublisher.publish(keys: phone.keys) { _ in })
        #expect(try await !PushRoutePublisher.publish(keys: phone.keys) { _ in })
    }

    // MARK: Reading

    @Test func anEarlierKeyThatCannotBeReadIsLeftOut() throws {
        let first = try phone.keys.publicKeyHex()
        let second = try phone.replaceKey()
        let third = try phone.replaceKey()

        phone.keychain.fail { $0.operation == .read && $0.account == "seal.earlier.1" ? errSecDecode : nil }
        #expect(try phone.opening() == [third, first])
        phone.keychain.clearFailures()

        phone.keychain.plant(Data("not a key".utf8), service: SealingKeyPhone.service, account: "seal.earlier.0")
        #expect(try phone.opening() == [third, second])

        phone.keychain.fail { $0.operation == .list ? errSecInteractionNotAllowed : nil }
        #expect(try phone.opening() == [third], "a list that can't be read stopped the published key")
    }

    /// The generation says which of two keys is newer, also when the earlier
    /// key itself can't be read.
    @Test(arguments: [false, true])
    func aNewFirstKeyIsNewerThanEveryEarlierKey(_ unreadable: Bool) throws {
        _ = try phone.keys.publicKeyHex()
        try phone.replaceKey()
        try phone.replaceKey()
        if unreadable {
            phone.keychain.plant(Data("not a key".utf8), service: SealingKeyPhone.service, account: "seal.earlier.1")
        }
        for account in ["seal", "seal.rotation"] {
            _ = phone.keychain.delete([
                kSecAttrService as String: SealingKeyPhone.service, kSecAttrAccount as String: account,
            ])
        }
        #expect(try phone.keys.newestPublicKeyHex() == nil, "asking for the newest key made one")

        let made = try phone.keys.publicKeyHex()

        #expect(phone.generation(of: "seal") == 2)
        #expect(try phone.opening().first == made)
        #expect(try phone.opening().count == (unreadable ? 2 : 3))
    }

    // MARK: When an earlier key goes

    @Test func anEarlierKeyGoesOnceEveryComputerTookANewerOneAndAWeekHasPassed() throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        let both = taken(new)
        func check() throws {
            try phone.keys.forgetEarlierKeys(pairedComputers: ["a", "b"]) { _ in both }
        }

        try check()
        phone.clock.advance(days: 7)
        phone.clock.advance(-1)
        try check()
        #expect(try phone.opening() == [new, old], "an alert sealed before could still be on its way")

        phone.clock.advance(1)
        try check()
        #expect(try phone.opening() == [new])
        #expect(phone.earlierItems.isEmpty)
    }

    /// Until the last computer took the newer key it sealed to the earlier one,
    /// however long ago that key was replaced.
    @Test func theWeekStartsAgainWhenTheLastComputerTakesTheNewerKey() throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        let early = taken(new)
        phone.clock.advance(days: 30)
        let late = taken(new)
        func check() throws {
            try phone.keys.forgetEarlierKeys(pairedComputers: ["a", "b"]) { $0 == "a" ? early : late }
        }

        try check()
        phone.clock.advance(days: 7)
        phone.clock.advance(-1)
        try check()
        #expect(try phone.opening() == [new, old])
        phone.clock.advance(1)
        try check()
        #expect(try phone.opening() == [new])
    }

    enum Laggard: CaseIterable { case silent, sameKey, unknownKey }

    @Test(arguments: Laggard.allCases)
    func oneComputerWithoutANewerKeyKeepsIt(_ laggard: Laggard) throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        let newer = taken(new)
        let lagging: TakenSealKey? = switch laggard {
        case .silent: nil
        case .sameKey: taken(old)
        case .unknownKey: taken("ab".repeated(32))
        }
        phone.clock.advance(days: 100)

        try phone.keys.forgetEarlierKeys(pairedComputers: ["a", "b"]) { $0 == "a" ? newer : lagging }
        #expect(try phone.opening() == [new, old])

        // The computer is removed.
        try phone.keys.forgetEarlierKeys(pairedComputers: ["a"]) { _ in newer }
        #expect(try phone.opening() == [new])
    }

    @Test func onlyKeysOlderThanTheOldestTakenOneGo() throws {
        _ = try phone.keys.publicKeyHex()
        let second = try phone.replaceKey()
        let third = try phone.replaceKey()
        let taken = (taken(second), taken(third))
        phone.clock.advance(days: 8)

        try phone.keys.forgetEarlierKeys(pairedComputers: ["a", "b"]) { $0 == "a" ? taken.0 : taken.1 }

        #expect(try phone.opening() == [third, second])
    }

    @Test func withNoComputerPairedOnlyTheWeekCounts() throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        phone.clock.advance(days: 6)
        try phone.keys.forgetEarlierKeys(pairedComputers: []) { _ in nil }
        #expect(try phone.opening() == [new, old])
        phone.clock.advance(days: 1)
        try phone.keys.forgetEarlierKeys(pairedComputers: []) { _ in nil }
        #expect(try phone.opening() == [new])
    }

    @Test func aClockThatWasSetBackOnlyKeepsAKeyLonger() throws {
        let old = try phone.keys.publicKeyHex()
        let new = try phone.replaceKey()
        let taken = taken(new)
        phone.clock.advance(days: -400)
        try phone.keys.forgetEarlierKeys(pairedComputers: ["a"]) { _ in taken }
        #expect(try phone.opening() == [new, old])
    }

    // MARK: Deleting the account

    /// Items are found by their names, so one in another group or with
    /// unreadable content doesn't stay behind.
    @Test func deletingTheAccountLeavesNoKey() throws {
        _ = try phone.keys.publicKeyHex()
        try phone.replaceKey()
        try phone.replaceKey()
        _ = try phone.keys.beginRotation()
        phone.keychain.plant(Data("not a key".utf8), group: "another group", service: SealingKeyPhone.service,
                             account: "seal.earlier.not-a-number")

        try phone.keys.forgetDeletedAccount()

        #expect(phone.keychain.items.keys.map(\.account).sorted() == [])
    }
}
