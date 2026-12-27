import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Builds pairing-code texts in the layout the SubcFed library reads, so a
/// test can make a code with exactly the fields it needs.
enum QRSample {
    static let key = Data((1...32).map { UInt8($0) })
    static let secret = Data(repeating: 0xAB, count: 32)
    static let expiry: UInt32 = 2_000_000_000
    /// A clock reading before `expiry`.
    static let now = Date(timeIntervalSince1970: 1_900_000_000)

    static func payload(
        expiry: UInt32 = expiry,
        secret: Data = secret,
        name: [UInt8] = Array("Studio".utf8),
        hints: [([UInt8], UInt16)] = [([192, 168, 1, 20], 7841)]
    ) -> Data {
        var bytes: [UInt8] = [1]
        bytes += key
        bytes += secret
        bytes += [UInt8(expiry >> 24 & 0xff), UInt8(expiry >> 16 & 0xff), UInt8(expiry >> 8 & 0xff), UInt8(expiry & 0xff)]
        bytes.append(UInt8(name.count))
        bytes += name
        bytes.append(UInt8(hints.count))
        for (address, port) in hints {
            bytes += address
            bytes += [UInt8(port >> 8), UInt8(port & 0xff)]
        }
        return Data(bytes)
    }

    static func text(_ payload: Data = payload()) -> String {
        "ckpair:1/" + payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// A code as the library reads it.
    static func code(_ payload: Data = payload()) throws -> FedPairingQR {
        try FedPairingQR.parse(text(payload), now: now)
    }
}

/// Pairing by code also goes over the account, for a computer that the code's
/// addresses don't reach. It never waits long for that connection.
struct QRPairingAccountTests {
    /// Nobody listens at the code's only address.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aCodesAddressesAreTriedWithoutTheAccountsConnection(neverComes: Bool) async throws {
        // No route leads there, so the attempt fails at once instead of waiting for its limit.
        let code = try QRSample.code(QRSample.payload(hints: [([0, 0, 0, 1], 9)]))
        let dialer = FedQRPairingDialer(account: {
            if neverComes { try await Task.sleep(for: .seconds(3_600)) }
            throw ManagementCallError(message: "no account")
        }, accountLimit: .milliseconds(20))
        await #expect(throws: (any Error).self) { _ = try await dialer.dial(code) }
    }
}

/// What the person is told about a scan the library refused.
struct QRRefusalMessageTests {
    private func message(_ text: String, now: Date = QRSample.now) -> String? {
        do {
            _ = try FedPairingQR.parse(text, now: now)
            return nil
        } catch {
            return QRPairingModel.refusalMessage(for: error as? FedPairingQR.Refusal, scanned: text)
        }
    }

    @Test func eachKindOfScanGetsItsOwnSentence() {
        #expect(message("https://example.com") == QRPairingModel.notAPairingCode)
        #expect(message("ckpair:2/" + QRSample.text().dropFirst("ckpair:1/".count)) == QRPairingModel.newerCode)
        #expect(message("ckpair:x/abc") == QRPairingModel.unreadableCode)
        #expect(message(QRSample.text() + "==") == QRPairingModel.unreadableCode)
        #expect(message(QRSample.text(), now: Date(timeIntervalSince1970: TimeInterval(QRSample.expiry)))
                == QRPairingModel.expiredCode)
        #expect(message(QRSample.text()) == nil, "setup: the sample code was refused")
    }

    /// The name shown is the library's, without its padding, and a code
    /// without a name still names something.
    @Test func theComputerIsNamedFromItsCode() throws {
        #expect(try QRSample.code().computerName == "Studio")
        #expect(try QRSample.code(QRSample.payload(name: Array("  Office  ".utf8))).computerName == "Office")
        #expect(try QRSample.code(QRSample.payload(name: [])).computerName == "Unnamed computer")
        #expect(try QRSample.code().computerKeyHex == QRSample.key.map { String(format: "%02x", $0) }.joined())
    }
}

/// The pairing steps around the dial, driven by a scripted dial.
@MainActor
struct QRPairingModelTests: AsyncPredicateTestWaits {
    private static let studioKey = QRSample.key.map { String(format: "%02x", $0) }.joined()
    private static let words = ["river", "apple", "cloud", "lamp"]

    @MainActor
    private final class Saved {
        var computers: [PairedComputer] = []
    }

    private static func row(_ key: String, serves: Bool = true, name: String = "Studio") -> RdvRegistryRow {
        RdvRegistryRow(
            x25519PubkeyHex: key, ed25519PubkeyHex: String(repeating: "f", count: 64), name: name,
            platform: "macos", candidates: [], lastSeenMs: "1", online: true,
            reenrolledAfterTombstone: false, capabilities: serves ? ["fed-serve"] : [])
    }

    private func makeModel(
        dialer: ScriptedDialer, rows: [RdvRegistryRow]? = [row(studioKey)], saved: Saved,
        spentCodes: SpentPairingCodes = SpentPairingCodes(),
        appAttestSupported: Bool = true, now: Date = QRSample.now, phoneClock: PhoneClockCheck = PhoneClockCheck(),
        endedPairings: Set<String> = [],
        reconnectAfterProof: @escaping @MainActor (String) async -> Void = { _ in }
    ) -> QRPairingModel {
        QRPairingModel(
            dialer: dialer,
            accountRows: {
                guard let rows else { throw ManagementCallError(message: "account unreadable") }
                return rows
            },
            paired: { saved.computers },
            endedPairings: { endedPairings },
            save: { saved.computers.append($0) },
            reconnectAfterProof: reconnectAfterProof,
            now: { now },
            spentCodes: spentCodes,
            appAttestSupported: appAttestSupported, phoneClock: phoneClock)
    }

    /// A provider for the code's computer that attests with a fake App Attest service.
    private static func attest(_ keys: any PhoneAppAttestKeyStoring) -> PhoneAppAttestProvider {
        PhoneAppAttestProvider(computerKey: QRSample.key, service: FakePhoneAppAttestService(), keys: keys)
    }

    private struct UnwritableAttestKeys: PhoneAppAttestKeyStoring {
        struct WriteError: Error {}
        func load(computerKey: Data) throws -> String? { "old" }
        func save(_ keyID: String, computerKey: Data) throws { throw WriteError() }
        func delete(computerKey: Data) throws {}
    }

    /// The reference the fake service's first generated key has.
    private static let firstKeyID = Data([1]).base64EncodedString()


    /// A good code dials, shows the words, and after the grant asks the
    /// person; only their Yes saves the computer, by the code's key.
    @Test func aGrantIsSavedOnlyAfterThePersonConfirms() async throws {
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted)
        let dialer = ScriptedDialer(attempt: attempt)
        let saved = Saved()
        let model = makeModel(dialer: dialer, saved: saved)

        await model.scanned(QRSample.text())
        guard case let .confirming(code, words) = model.step else {
            Issue.record("expected the confirmation, got \(model.step)")
            return
        }
        #expect(code.computerName == "Studio" && words == Self.words)
        #expect(saved.computers.isEmpty, "a grant alone saved the computer")

        await model.confirmAccepted(token: model.confirmationToken!).value
        #expect(saved.computers == [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")])
        #expect(model.step == .paired(code))
        #expect(await dialer.dialed.count == 1)
    }

    @Test(arguments: ["", " \n\t", "\r\n"])
    func pastedPairingTextUsesTheScanCeremony(padding: String) async throws {
        let dialer = ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted))
        let saved = Saved()
        let model = makeModel(dialer: dialer, saved: saved)

        await model.scanned(padding + QRSample.text() + padding)
        guard case let .confirming(computer, words) = model.step else {
            Issue.record("expected the confirmation for pasted text, got \(model.step)")
            return
        }
        #expect(computer.key == Self.studioKey)
        #expect(computer.computerName == "Studio" && words == Self.words)
        #expect(saved.computers.isEmpty)
        #expect(await dialer.dialed.map(\.computerKeyHex) == [Self.studioKey])

        let token = try #require(model.confirmationToken)
        await model.confirmAccepted(token: token).value
        #expect(model.step == .paired(computer))
        #expect(saved.computers == [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")])
    }

    @Test(arguments: [
        (" \nnot a pairing code\r\n", "This isn't a computer's pairing code."),
        (" \nckpair:2/AAAA\n", "This pairing code is newer than this app. Update Alfonso and scan again."),
    ])
    func pastedTextKeepsTheExistingRefusal(text: String, message: String) async {
        let dialer = ScriptedDialer(attempt: nil)
        let saved = Saved()
        let model = makeModel(dialer: dialer, rows: nil, saved: saved)

        await model.scanned(text)
        #expect(model.step == .refused(message))
        #expect(await dialer.dialed.isEmpty)
        #expect(saved.computers.isEmpty)
    }

    /// On a phone that is ahead of the time, a new code doesn't help.
    @Test func aCodeThatOnlyLooksExpiredBlamesThePhonesTime() async throws {
        let ahead = Date(timeIntervalSince1970: TimeInterval(QRSample.expiry) + 600)
        let wrong = PhoneClockCheck(), right = PhoneClockCheck()
        wrong.note(PhoneClockCheckTests.reply(at: QRSample.now))
        right.note(PhoneClockCheckTests.reply(at: ahead))
        for (clock, message) in [(wrong, "Check this phone's time. It's ahead, so every code looks expired."),
                                 (right, QRPairingModel.expiredCode), (PhoneClockCheck(), QRPairingModel.expiredCode)] {
            let model = makeModel(dialer: ScriptedDialer(attempt: nil), saved: Saved(), now: ahead, phoneClock: clock)
            await model.scanned(QRSample.text())
            #expect(model.step == .refused(message))
        }
    }

    @Test func aFailedDialSpendsTheCodeAcrossScans() async throws {
        let dialer = ScriptedDialer(attempt: nil)
        let model = makeModel(dialer: dialer, saved: Saved())
        await model.scanned(QRSample.text())
        try #require(model.step == .failed(QRPairingModel.noAnswer("Studio")))
        await model.scanAgain().value
        await model.scanned(" \n" + QRSample.text() + "\n")

        #expect(await dialer.dialed.count == 1)
        #expect(model.step == .refused("This code was already used. Make a new one on the computer."))
    }

    @Test func aNewScannerStillRefusesASpentSecret() async throws {
        let domain = "spent-pairing-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let dialer = ScriptedDialer(attempt: nil)
        let first = makeModel(dialer: dialer, saved: Saved(), spentCodes: SpentPairingCodes(defaults: defaults))
        await first.scanned(QRSample.text())
        await first.cancel().value

        let reopened = makeModel(dialer: dialer, saved: Saved(), spentCodes: SpentPairingCodes(defaults: defaults))
        await reopened.scanned(QRSample.text(QRSample.payload(name: Array("Changed name".utf8))))
        #expect(reopened.step == .refused("This code was already used. Make a new one on the computer."))
        #expect(await dialer.dialed.count == 1)
    }

    /// The words show while the computer decides.
    @Test func theWordsShowWhileTheComputerDecides() async {
        let attempt = ScriptedAttempt(words: Self.words)
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: Saved())
        let flow = Task { await model.scanned(QRSample.text()) }
        #expect(await eventually {
            if case let .words(_, words) = model.step { return words == Self.words }
            return false
        })
        await attempt.decide(.granted)
        await flow.value
        if case .confirming = model.step {} else { Issue.record("expected the confirmation, got \(model.step)") }
    }

    /// A code whose key isn't a serving computer on the account is refused
    /// before any dial, and so is one the account couldn't be checked for.
    @Test func aCodeFromOffTheAccountIsNeverDialed() async {
        for rows in [[Self.row(String(repeating: "9", count: 64))], [Self.row(Self.studioKey, serves: false)]] {
            let dialer = ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted))
            let model = makeModel(dialer: dialer, rows: rows, saved: Saved())
            await model.scanned(QRSample.text())
            #expect(model.step == .refused(QRPairingModel.notOnAccount))
            #expect(await dialer.dialed.isEmpty)
        }
        let dialer = ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted))
        let unread = makeModel(dialer: dialer, rows: nil, saved: Saved())
        await unread.scanned(QRSample.text())
        #expect(unread.step == .refused(QRPairingModel.accountUnreadable))
        #expect(await dialer.dialed.isEmpty)
    }

    /// A code from a computer this phone already paired isn't refused: it
    /// leads to the prove step, which dials only after Continue. A grant
    /// stores the new App Attest key and reconnects without saving a pairing.
    @Test func anAlreadyPairedComputerIsProvenToWithoutSaving() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        try keys.save("old", computerKey: QRSample.key)
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted, attest: Self.attest(keys))
        let dialer = ScriptedDialer(attempt: attempt)
        let saved = Saved()
        let known = PairedComputer(peerPublicKeyHex: Self.studioKey.uppercased(), name: "Studio")
        saved.computers = [known]
        var reconnects: [String] = []
        let model = makeModel(dialer: dialer, saved: saved, reconnectAfterProof: { computerID in
            reconnects.append(computerID)
            let keyAtReconnect = try? keys.load(computerKey: QRSample.key)
            #expect(keyAtReconnect == Self.firstKeyID, "reconnected before storing the key")
        })

        model.startScan(QRSample.text())
        #expect(await eventually { if case .prove = model.step { return true }; return false })
        guard case let .prove(computer) = model.step else {
            Issue.record("expected the prove step, got \(model.step)")
            return
        }
        #expect(computer.computerName == "Studio" && computer.proving)
        #expect(await dialer.dialed.isEmpty, "dialed before the person chose to go on")

        await model.proveApp()
        #expect(model.step == .proved(computer))
        #expect(await dialer.dialed.count == 1)
        #expect(saved.computers == [known], "proving the app called the save callback")
        #expect(try keys.load(computerKey: QRSample.key) == Self.firstKeyID)
        #expect(reconnects == [known.id], "a granted proof must reconnect the proved computer exactly once")
        #expect(await attempt.closed)
        #expect(QRPairingModel.provedTitle("Studio") == "Studio has checked this phone")
        #expect(QRPairingModel.proveTitle("Studio") == "Studio is already paired with this phone")
    }

    /// A computer that has ended the pairing is still in the list. It is paired
    /// as one that isn't: with the account's list, the words and the person's
    /// yes, and it isn't warned about for having its own name.
    @Test func aListedComputerThatEndedThePairingIsPairedAnew() async throws {
        let listed = PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")
        let saved = Saved()
        saved.computers = [listed]
        // Without App Attest, too: a listed computer would stop there.
        let model = makeModel(dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)),
                              saved: saved, appAttestSupported: false, endedPairings: [listed.id])
        await model.scanned(QRSample.text())
        guard case let .confirming(computer, words) = model.step else {
            Issue.record("expected the confirmation, got \(model.step)")
            return
        }
        #expect(words == Self.words && !computer.proving)
        #expect(saved.computers == [listed], "saved before the person confirmed")
        let token = try #require(model.confirmationToken)
        await model.confirmAccepted(token: token).value
        #expect(model.step == .paired(computer))
        #expect(saved.computers.count == 2, "the pairing wasn't saved")

        // The account still has a say, and so does another computer's name.
        let off = makeModel(dialer: ScriptedDialer(attempt: nil), rows: [], saved: saved, endedPairings: [listed.id])
        await off.scanned(QRSample.text())
        #expect(off.step == .refused(QRPairingModel.notOnAccount))
        let twin = Saved()
        twin.computers = [listed, PairedComputer(peerPublicKeyHex: String(repeating: "9", count: 64), name: "Studio")]
        let warned = makeModel(dialer: ScriptedDialer(attempt: nil), saved: twin, endedPairings: [listed.id])
        warned.startScan(QRSample.text())
        #expect(await eventually { if case .sameName = warned.step { return true }; return false })
        await warned.cancel().value
    }

    @Test func attestCommandUsesThePhoneFingerprint() async {
        let key = Data([
            0x89, 0xcf, 0x8a, 0x15, 0x98, 0xf2, 0x27, 0x47,
            0xd7, 0x74, 0x9d, 0x71, 0xb0, 0x74, 0xce, 0x36,
            0xd1, 0xb8, 0x94, 0x93, 0x6a, 0x1f, 0x0d, 0x0c,
            0xeb, 0x20, 0x94, 0xd0, 0xfb, 0x65, 0x53, 0xa6,
        ])
        let fingerprint = await QRPairingModel.phoneFingerprint { key }
        #expect(fingerprint == "ec2525531d1d24d613cdc1432f7e39fa")
        let command = "`ck callosum pair --qr --attest ec2525531d1d24d613cdc1432f7e39fa`"
        #expect(QRPairingModel.notRecordedHint("Studio", fingerprint: fingerprint).contains(command))
    }

    @Test func attestCommandFallsBackWhenTheKeyCannotBeRead() async {
        struct KeyReadError: Error {}
        let fingerprint = await QRPairingModel.phoneFingerprint { throw KeyReadError() }
        #expect(fingerprint == nil)
        let command = "`ck callosum pair --qr --attest <this phone's fingerprint>`"
        #expect(QRPairingModel.notRecordedHint("Studio", fingerprint: fingerprint).contains(command))
    }

    /// A declined proof keeps the reference the computer already knows and
    /// tells the person what the computer needs.
    @Test func aDeclinedProofKeepsTheOldKeyAndSaysHowToRetry() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        try keys.save("old", computerKey: QRSample.key)
        let attempt = ScriptedAttempt(words: Self.words, decision: .declined, attest: Self.attest(keys))
        let dialer = ScriptedDialer(attempt: attempt)
        let saved = Saved()
        saved.computers = [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")]
        let model = makeModel(dialer: dialer, saved: saved, reconnectAfterProof: { _ in
            Issue.record("a declined proof reconnected the computer")
        })

        model.startScan(QRSample.text())
        #expect(await eventually { if case .prove = model.step { return true }; return false })
        await model.proveApp()
        guard case let .proofDeclined(computer) = model.step else {
            Issue.record("expected the declined proof, got \(model.step)")
            return
        }
        #expect(computer.computerName == "Studio")
        #expect(await dialer.dialed.count == 1)
        #expect(try keys.load(computerKey: QRSample.key) == "old", "a declined proof replaced the stored key")
        #expect(saved.computers.count == 1)
        #expect(await attempt.closed)
        #expect(QRPairingModel.notRecordedTitle("Studio") == "Studio didn't confirm this phone")
        #expect(QRPairingModel.notRecordedHint("Studio", fingerprint: nil).contains("`ck callosum pair --qr --attest <this phone's fingerprint>`"))

        // Try again goes back to the camera for a new code.
        await model.scanAgain().value
        #expect(model.step == .scanning)
    }

    @Test func anExpiredProofDoesNotReconnect() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        try keys.save("old", computerKey: QRSample.key)
        let attempt = ScriptedAttempt(words: Self.words, decision: .expired, attest: Self.attest(keys))
        let saved = Saved()
        saved.computers = [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")]
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: saved, reconnectAfterProof: { _ in
            Issue.record("an expired proof reconnected the computer")
        })

        model.startScan(QRSample.text())
        try #require(await eventually { if case .prove = model.step { return true }; return false })
        await model.proveApp()
        guard case .failed = model.step else {
            Issue.record("expected the proof to expire, got \(model.step)")
            return
        }
        #expect(try keys.load(computerKey: QRSample.key) == "old")
    }

    @Test func aProofWhoseKeyCouldNotBeStoredDoesNotReconnect() async throws {
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted, attest: Self.attest(UnwritableAttestKeys()))
        let saved = Saved()
        saved.computers = [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")]
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: saved, reconnectAfterProof: { _ in
            Issue.record("a failed attestation commit reconnected the computer")
        })

        model.startScan(QRSample.text())
        try #require(await eventually { if case .prove = model.step { return true }; return false })
        await model.proveApp()
        #expect(model.step == .failed(QRPairingModel.keyNotKept("Studio")))
    }

    /// A device without App Attest says so and dials nothing.
    @Test func aDeviceWithoutAppAttestCannotProve() async {
        let dialer = ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted))
        let saved = Saved()
        saved.computers = [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")]
        let model = makeModel(dialer: dialer, saved: saved, appAttestSupported: false)
        await model.scanned(QRSample.text())
        guard case let .cannotProve(computer) = model.step else {
            Issue.record("expected the cannot-prove step, got \(model.step)")
            return
        }
        #expect(computer.computerName == "Studio")
        #expect(await dialer.dialed.isEmpty)
    }

    /// A fresh pairing stores the new App Attest key once the person confirms,
    /// before the computer is saved and starts asserting it.
    @Test func aFreshPairingStoresTheKeyBeforeSaving() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted, attest: Self.attest(keys))
        let saved = Saved()
        let model = QRPairingModel(
            dialer: ScriptedDialer(attempt: attempt),
            accountRows: { await [Self.row(Self.studioKey)] }, paired: { saved.computers },
            save: { computer in
                // Saved only if the key reference was already stored.
                if (try? keys.load(computerKey: QRSample.key)) == Self.firstKeyID { saved.computers.append(computer) }
            },
            now: { QRSample.now }, spentCodes: SpentPairingCodes(), appAttestSupported: true)
        await model.scanned(QRSample.text())
        let token = try #require(model.confirmationToken)
        #expect(try keys.load(computerKey: QRSample.key) == nil, "stored before the person confirmed")
        await model.confirmAccepted(token: token).value
        #expect(saved.computers.count == 1, "the key wasn't stored before the save")
        if case .paired = model.step {} else { Issue.record("expected paired, got \(model.step)") }
    }

    @Test func leavingAfterTheKeyWasWrittenDoesNotInterruptTheSave() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted, attest: Self.attest(keys), holdCommit: true)
        let saved = Saved()
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: saved)
        await model.scanned(QRSample.text())
        let saving = model.confirmAccepted(token: try #require(model.confirmationToken))
        #expect(await eventually { await attempt.isHoldingCommit })
        #expect(try keys.load(computerKey: QRSample.key) == Self.firstKeyID)
        await model.cancel().value
        #expect(model.isSaving)
        await attempt.releaseCommit()
        await saving.value
        #expect(saved.computers.map(\.id) == [Self.studioKey])
        #expect(await attempt.closed)
        if case .paired = model.step {} else { Issue.record("expected the accepted save to finish") }
    }

    /// The person's No after a grant stores no key.
    @Test func aFreshPairingThePersonRejectsStoresNoKey() async throws {
        let keys = MemoryPhoneAppAttestKeys()
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted, attest: Self.attest(keys))
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: Saved())
        await model.scanned(QRSample.text())
        await model.confirmNotAccepted(token: try #require(model.confirmationToken)).value
        #expect(try keys.load(computerKey: QRSample.key) == nil)
    }

    /// A paired computer of the same name stops the scan until the person
    /// says to go on; pairing then adds the new key beside the old one.
    @Test func aSameNamedComputerIsAddedOnlyOnRequestAndNeverReplaces() async {
        let dialer = ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted))
        let saved = Saved()
        let other = PairedComputer(peerPublicKeyHex: String(repeating: "7", count: 64), name: "studio")
        saved.computers = [other]
        let model = makeModel(dialer: dialer, saved: saved)

        model.startScan(QRSample.text())
        #expect(await eventually {
            if case .sameName = model.step { return true }
            return false
        })
        guard case .sameName = model.step else {
            Issue.record("expected the same-name warning, got \(model.step)")
            return
        }
        #expect(await dialer.dialed.isEmpty)

        await model.pairAnyway()
        await model.confirmAccepted(token: model.confirmationToken!).value
        #expect(saved.computers == [other, PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")])
    }

    /// Every way a dial ends without a grant says so, closes the attempt and
    /// saves nothing.
    @Test func everyEndWithoutAGrantSavesNothing() async {
        let cases: [(QRPairingDecision, String)] = [
            (.declined, "Studio didn't accept this phone. Look there for the reason."),
            (.expired, "Studio didn't confirm in time. Show a new code on it and scan again."),
            (.noAnswer, QRPairingModel.noAnswer("Studio")),
            (.failed, "Pairing with Studio didn't finish. Show a new code on it and scan again."),
        ]
        for (decision, text) in cases {
            let attempt = ScriptedAttempt(words: Self.words, decision: decision)
            let saved = Saved()
            let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: saved)
            await model.scanned(QRSample.text())
            #expect(model.step == .failed(text))
            #expect(saved.computers.isEmpty)
            #expect(await attempt.closed, "a \(decision) attempt was left open")
        }
        let saved = Saved()
        let unanswered = makeModel(dialer: ScriptedDialer(attempt: nil), saved: saved)
        await unanswered.scanned(QRSample.text())
        #expect(unanswered.step == .failed(QRPairingModel.noAnswer("Studio")))
        #expect(saved.computers.isEmpty)
    }

    /// The person's No means the phone may have reached another computer:
    /// nothing is saved and the attempt ends.
    @Test func thePersonsNoSavesNothing() async {
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted)
        let saved = Saved()
        let model = makeModel(dialer: ScriptedDialer(attempt: attempt), saved: saved)
        await model.scanned(QRSample.text())
        await model.confirmNotAccepted(token: model.confirmationToken!).value
        #expect(saved.computers.isEmpty)
        #expect(await attempt.closed)
        #expect(model.step == .failed("Pairing stopped. Studio wasn't saved on this phone."))
    }

    /// A result that arrives after the person scanned again changes nothing:
    /// a late dial is closed, and a late grant is never asked about or saved.
    @Test func lateResultsFromAnEarlierAttemptChangeNothing() async {
        let lateAttempt = ScriptedAttempt(words: Self.words, decision: .granted)
        let held = ScriptedDialer(attempt: lateAttempt, holdDial: true)
        let saved = Saved()
        let model = makeModel(dialer: held, saved: saved)
        let flow = Task { await model.scanned(QRSample.text()) }
        #expect(await eventually { await held.isHolding })
        await model.scanAgain().value
        await held.release()
        await flow.value
        #expect(model.step == .scanning)
        #expect(await lateAttempt.closed, "the late attempt was left open")

        let waiting = ScriptedAttempt(words: Self.words)
        let second = makeModel(dialer: ScriptedDialer(attempt: waiting), saved: saved)
        let secondFlow = Task { await second.scanned(QRSample.text()) }
        #expect(await eventually {
            if case .words = second.step { return true }
            return false
        })
        await second.scanAgain().value
        await waiting.decide(.granted)
        await secondFlow.value
        #expect(second.step == .scanning)
        #expect(saved.computers.isEmpty)
    }

    @Test func aCancelledConfirmationCannotSave() async throws {
        let saved = Saved()
        let model = makeModel(dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)), saved: saved)
        await model.scanned(QRSample.text())
        let token = try #require(model.confirmationToken)
        let closing = model.cancel()
        #expect(model.step == .cancelled)
        await model.confirmAccepted(token: token).value
        await closing.value
        #expect(saved.computers.isEmpty)
    }

    @Test func noAndScanAgainCannotInterruptASave() async throws {
        let saved = Saved()
        let gate = SharedSocketTests.Gate()
        let model = QRPairingModel(
            dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)),
            accountRows: { await [Self.row(Self.studioKey)] }, paired: { saved.computers },
            save: { saved.computers.append($0); await gate.wait() }, now: { QRSample.now }, spentCodes: SpentPairingCodes())
        await model.scanned(QRSample.text())
        let token = try #require(model.confirmationToken)
        let saving = model.confirmAccepted(token: token)
        #expect(model.isSaving, "Yes must revoke the buttons before returning")
        await model.confirmNotAccepted(token: token).value
        await model.scanAgain().value
        #expect(model.isSaving)
        await gate.release()
        await saving.value
        #expect(saved.computers.count == 1)
        if case .paired = model.step {} else { Issue.record("save was reported as cancelled: \(model.step)") }
    }

    @Test func anOldConfirmationDoesNotAuthorizeANewAttempt() async throws {
        let saved = Saved()
        let model = makeModel(dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)), saved: saved)
        await model.scanned(QRSample.text())
        let oldToken = try #require(model.confirmationToken)
        await model.scanAgain().value
        await model.scanned(QRSample.text(QRSample.payload(secret: Data(repeating: 0xCD, count: 32))))
        #expect(model.confirmationToken != oldToken)
        await model.confirmAccepted(token: oldToken).value
        await model.confirmNotAccepted(token: oldToken).value
        #expect(model.confirmationToken != nil)
        #expect(saved.computers.isEmpty)
        await model.cancel().value
    }

    @Test func anOldCloseCannotOverwriteANewScan() async {
        let attempt = ScriptedAttempt(words: Self.words, decision: .declined, holdClose: true)
        let waiting = ScriptedAttempt(words: Self.words)
        let dialer = ScriptedDialer(attempt: attempt, nextAttempt: waiting)
        let model = makeModel(dialer: dialer, saved: Saved())
        let old = Task { await model.scanned(QRSample.text()) }
        #expect(await eventually { await attempt.isClosing })
        await model.scanAgain().value
        model.startScan(QRSample.text(QRSample.payload(secret: Data(repeating: 0xCD, count: 32))))
        #expect(await eventually {
            if case .words = model.step { return true }
            return false
        })
        let newStep = model.step
        await attempt.releaseClose()
        await old.value
        #expect(model.step == newStep)
        await model.cancel().value
    }

    @Test func anAlreadyListedKeyStillCompletesFirstRun() async throws {
        let store = InMemoryPairingStateStore()
        let flow = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                                    localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), stateStore: store,
                                    deviceName: "Test iPhone")
        flow.continueFromWelcome()
        await flow.signInContinue()
        #expect(flow.state == .pairComputer)
        let saved = Saved()
        let model = QRPairingModel(
            dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)),
            accountRows: { await [Self.row(Self.studioKey)] }, paired: { saved.computers },
            save: { _ in await flow.computerPaired() }, now: { QRSample.now }, spentCodes: SpentPairingCodes())
        await model.scanned(QRSample.text())
        let token = try #require(model.confirmationToken)
        saved.computers = [PairedComputer(peerPublicKeyHex: Self.studioKey, name: "Studio")]
        await model.confirmAccepted(token: token).value
        #expect(flow.state == .paired)
        #expect(await store.isPaired())
        if case .paired = model.step {} else { Issue.record("first-run save did not complete") }
    }

    @Test func cancellingDuringDialReachesTheDialer() async {
        let attempt = ScriptedAttempt(words: Self.words, decision: .granted)
        let dialer = ScriptedDialer(attempt: attempt, holdDial: true)
        let model = makeModel(dialer: dialer, saved: Saved())
        let scan = Task { await model.scanned(QRSample.text()) }
        #expect(await eventually { await dialer.isHolding })
        await model.cancel().value
        #expect(await eventually { await dialer.cancelled })
        await dialer.release()
        await scan.value
        #expect(model.step == .cancelled)
        #expect(await attempt.closed)
    }

    @Test func registryNamesWarnAfterCompatibilityFolding() async {
        for (name, cleaned) in [("Mac\u{200B} Studio", "Mac Studio"), ("Ｍａｃ Ｓｔｕｄｉｏ", "Ｍａｃ Ｓｔｕｄｉｏ")] {
            let saved = Saved()
            saved.computers = [PairedComputer(peerPublicKeyHex: String(repeating: "7", count: 64), name: "Mac Studio")]
            let model = makeModel(dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)),
                                  rows: [Self.row(Self.studioKey, name: name)], saved: saved)
            model.startScan(QRSample.text())
            #expect(await eventually { if case .sameName = model.step { return true }; return false })
            await model.pairAnyway()
            await model.confirmAccepted(token: model.confirmationToken!).value
            #expect(saved.computers.last?.name == cleaned)
        }
    }

    @Test func theSavedNameComesFromTheMatchedRegistryRow() async throws {
        let saved = Saved()
        let model = makeModel(dialer: ScriptedDialer(attempt: ScriptedAttempt(words: Self.words, decision: .granted)),
                              rows: [Self.row(Self.studioKey, name: "\u{2028}Account\u{2029} computer\u{2060}")], saved: saved)
        await model.scanned(QRSample.text())
        guard case let .confirming(computer, _) = model.step else { Issue.record("no confirmation"); return }
        #expect(computer.computerName == "Account computer")
        await model.confirmAccepted(token: computer.token).value
        #expect(saved.computers.last?.name == "Account computer")
        #expect(QRPairingModel.displayName("Mac\u{2028}\u{2029}\u{2060} Studio") == "Mac Studio")
        #expect(QRPairingModel.comparisonName("Mac\u{034F} Studio") == QRPairingModel.comparisonName("MAC STUDIO"))
    }

    @Test func pairingActivityIsBalancedOnEveryExit() async {
        for exit in ["success", "refusal", "cancel", "disappear", "dial failure", "expiration"] {
            let activity = ActivityProbe()
            let attempt = ScriptedAttempt(words: Self.words)
            let dialer = ScriptedDialer(attempt: exit == "dial failure" ? nil : attempt, holdDial: true)
            let model = QRPairingModel(dialer: dialer, accountRows: { await [Self.row(Self.studioKey)] },
                                      paired: { [] }, save: { _ in }, now: { QRSample.now },
                                      spentCodes: SpentPairingCodes(), activity: activity)
            let scan = Task { await model.scanned(QRSample.text()) }
            #expect(await eventually { await dialer.isHolding })
            #expect(activity.awake, "not awake while dialing: \(exit)")
            if exit == "cancel" || exit == "disappear" { await model.cancel().value }
            await dialer.release()
            if exit != "cancel" && exit != "disappear" && exit != "dial failure" {
                #expect(await eventually { activity.waiting })
                #expect(activity.awake)
                if exit == "expiration" { activity.expiration?() }
                else { await attempt.decide(exit == "success" ? .granted : .declined) }
            }
            await scan.value
            if exit == "success" {
                #expect(activity.awake, "confirmation still shows the words")
                #expect(!activity.waiting, "the computer has already answered")
                await model.confirmAccepted(token: model.confirmationToken!).value
            }
            #expect(!activity.awake && !activity.waiting, "activity leaked: \(exit)")
            #expect(activity.starts == activity.ends)
            await model.cancel().value
        }
    }

    @Test func backgroundExpiryEndsSynchronouslyBeforeNotifyingTheModel() throws {
        var expirationHandler: (@Sendable () -> Void)?
        var events: [String] = []
        let activity = SystemQRPairingActivity(
            beginBackgroundTask: { handler in
                expirationHandler = handler
                events.append("begin")
                return UIBackgroundTaskIdentifier(rawValue: 42)
            },
            endBackgroundTask: { identifier in
                #expect(identifier.rawValue == 42)
                events.append("end")
            })
        activity.beginWaiting { events.append("expired") }
        let expire = try #require(expirationHandler)
        expire()
        #expect(events == ["begin", "end", "expired"], "expiry must end the task on the handler's turn, before model cleanup")
        activity.endWaiting()
        #expect(events == ["begin", "end", "expired"], "the model's later cleanup must not end the task twice")
        expirationHandler = nil
    }

    @Test func aDamagedCodeIsRefusedWithoutReadingTheAccount() async {
        let dialer = ScriptedDialer(attempt: nil)
        let model = makeModel(dialer: dialer, rows: nil, saved: Saved())
        await model.scanned("https://example.com")
        #expect(model.step == .refused("This isn't a computer's pairing code."))
        #expect(await dialer.dialed.isEmpty)
    }
}

/// How the library's answers to a pairing dial become the phone's decisions.
struct FedPairingDecisionTests {
    @Test func eachLibraryOutcomeHasItsDecision() {
        let cases: [(any Error, QRPairingDecision)] = [
            (FedFailure.pairingNotAccepted(reason: .declined), .declined),
            (FedFailure.pairingNotAccepted(reason: .expired), .expired),
            (FedFailure.pairingNotAccepted(reason: .noAnswer), .noAnswer),
            // A reason added to the library later asks the person only to
            // try again.
            (FedFailure.pairingNotAccepted(reason: .init(rawValue: "later_reason")), .noAnswer),
            (FedFailure.cancelled, .noAnswer),
            (FedFailure.protocolViolation(byeCode: "fed_bad_frame"), .failed),
            (CancellationError(), .failed),
        ]
        for (error, decision) in cases {
            #expect(FedQRPairingAttempt.decision(for: error) == decision, "\(error)")
        }
    }
}

/// A pairing attempt whose decision a test gives, now or later.
actor ScriptedAttempt: QRPairingAttempt {
    nonisolated let words: [String]
    private(set) var closed = false
    private var ready: QRPairingDecision?
    private var waiting: CheckedContinuation<QRPairingDecision, Never>?
    private let holdClose: Bool
    private var closeGate: CheckedContinuation<Void, Never>?
    private let attest: PhoneAppAttestProvider?
    private let holdCommit: Bool
    private var commitGate: CheckedContinuation<Void, Never>?
    private var commitReleased = false
    var isClosing: Bool { closeGate != nil }
    var isHoldingCommit: Bool { commitGate != nil }

    init(
        words: [String], decision: QRPairingDecision? = nil, holdClose: Bool = false,
        attest: PhoneAppAttestProvider? = nil, holdCommit: Bool = false
    ) {
        self.holdClose = holdClose
        self.words = words
        self.ready = decision
        self.attest = attest
        self.holdCommit = holdCommit
    }

    /// Attests a key as the library does during the handshake, before the
    /// computer has decided.
    func attestDuringHandshake() async throws {
        _ = try await attest?.attestPairing(clientDataHash: Data(repeating: 7, count: 32), target: QRSample.key)
    }

    func commitAttestation() async throws {
        try await attest?.commitPairingKey()
        if holdCommit && !commitReleased { await withCheckedContinuation { commitGate = $0 } }
    }

    func releaseCommit() {
        commitReleased = true
        commitGate?.resume()
        commitGate = nil
    }

    func discardAttestation() async {
        await attest?.discardPairingKey()
    }

    func decision() async -> QRPairingDecision {
        if let ready { return ready }
        return await withCheckedContinuation { waiting = $0 }
    }

    func releaseClose() {
        closeGate?.resume()
        closeGate = nil
    }

    func decide(_ decision: QRPairingDecision) {
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: decision)
        } else {
            ready = decision
        }
    }

    func close() async {
        if holdClose { await withCheckedContinuation { closeGate = $0 } }
        closed = true
        if let waiting {
            self.waiting = nil
            waiting.resume(returning: .noAnswer)
        }
    }
}

/// A pairing dial that answers with the given attempt, or with no answer
/// when there is none, and that can hold the dial until released.
actor ScriptedDialer: QRPairingDialer {
    private(set) var dialed: [FedPairingQR] = []
    private let attempt: ScriptedAttempt?
    private let nextAttempt: ScriptedAttempt?
    private let holdDial: Bool
    private(set) var cancelled = false
    private var gate: CheckedContinuation<Void, Never>?

    var isHolding: Bool { gate != nil }

    init(attempt: ScriptedAttempt?, holdDial: Bool = false, nextAttempt: ScriptedAttempt? = nil) {
        self.nextAttempt = nextAttempt
        self.attempt = attempt
        self.holdDial = holdDial
    }

    func dial(_ code: FedPairingQR) async throws -> any QRPairingAttempt {
        dialed.append(code)
        if holdDial {
            await withTaskCancellationHandler {
                await withCheckedContinuation { gate = $0 }
            } onCancel: {
                Task { await self.didCancel() }
            }
        }
        let selected = dialed.count > 1 ? nextAttempt ?? attempt : attempt
        guard let selected else { throw ManagementCallError(message: "no answer") }
        try await selected.attestDuringHandshake()
        return selected
    }

    func didCancel() { cancelled = true }

    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
private final class ActivityProbe: QRPairingActivity {
    var awake = false
    var waiting = false
    var starts = 0
    var ends = 0
    var expiration: (@MainActor @Sendable () -> Void)?
    func setAwake(_ awake: Bool) { self.awake = awake }
    func beginWaiting(expiration: @escaping @MainActor @Sendable () -> Void) {
        waiting = true
        starts += 1
        self.expiration = expiration
    }
    func endWaiting() {
        if waiting { ends += 1 }
        waiting = false
        expiration = nil
    }
}

struct QRPairingSourceTests {
    private func source(_ path: String) throws -> String {
        try UserFacingCopyTests.sourceWithCatalogCopy(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(path))
    }

    @Test func stepCannotCarryAPairingSecret() throws {
        func carriesSecret(_ source: String) -> Bool {
            guard let start = source.range(of: "enum Step"),
                  let open = source[start.upperBound...].firstIndex(of: "{") else { return false }
            var depth = 1
            var end = source.index(after: open)
            while end < source.endIndex, depth > 0 {
                if source[end] == "{" { depth += 1 }
                if source[end] == "}" { depth -= 1 }
                if depth > 0 { end = source.index(after: end) }
            }
            let body = String(source[source.index(after: open)..<end])
            return body.range(of: #"\bcase\s+\w+\s*\([^)]*\bFedPairingQR\b"#, options: .regularExpression) != nil
        }
        #expect(carriesSecret("enum Step { case paired(\nFedPairingQR\n) }"))
        #expect(carriesSecret("enum Step { case paired(FedPairingQR) }"))
        #expect(!carriesSecret("enum Step { case paired(FedPairingQRLabel) }\nlet code: FedPairingQR"))
        let model = try source("Alfonso/Pairing/QRPairingModel.swift")
        #expect(model.contains("enum Step"), "scan did not reach Step")
        #expect(!carriesSecret(model))
    }

    /// No screen that pairs or lists computers has the old hand-entry rows,
    /// which saved any typed key as a computer with no check.
    @Test func noScreenHasUncheckedKeyEntry() throws {
        func hasEntry(_ text: String) -> Bool {
            text.range(of: #"(?:TextField|PaperSecretField)\s*\(\s*(?:placeholder:\s*)?\"Computer (name|public key \(64 hex chars\))\"|(?:Paper)?Button\s*\(\s*\"Add computer\""#,
                       options: .regularExpression) != nil
        }
        #expect(hasEntry(#"TextField("Computer public key (64 hex chars)", text: $key)"#))
        #expect(hasEntry(#"TextField("Computer name", text: $name)"#))
        #expect(hasEntry(#"Button("Add computer") {}"#))
        #expect(!hasEntry(#"Text("Computer name"); Button("Scan a pairing code") {}"#))
        for (path, anchor) in [
            ("Alfonso/Fed/ConnectionSettingsView.swift", "final class ConnectionSettingsView"),
            ("Alfonso/Computers/ComputersPage.swift", "final class AddComputerSheet"),
            ("Alfonso/Computers/ComputerScreen.swift", "final class ComputerScreen"),
            ("Alfonso/Computers/ComputersController.swift", "final class ComputersController"),
        ] {
            let text = try source(path)
            #expect(text.contains(anchor), "the scan didn't reach \(path)")
            #expect(!hasEntry(text), "\(path) has a row that saves a typed key unchecked")
        }
    }

    @Test func screenDisappearanceCancelsTheOwnedOperation() throws {
        func cancels(_ text: String) -> Bool {
            text.range(of: #"override func viewDidDisappear\([^\n]*\{[^}]*model\.cancel\(\)"#, options: .regularExpression) != nil
        }
        #expect(cancels("override func viewDidDisappear(_ animated: Bool) { model.cancel() }"))
        #expect(!cancels("override func viewDidDisappear(_ animated: Bool) { another.cancel() }"))
        let screen = try source("Alfonso/Pairing/QRPairingScreen.swift")
        #expect(cancels(screen))
        #expect(screen.contains("camera.onCode = { [weak model] text in model?.startScan(text) }"))
        #expect(screen.contains("close.isEnabled = !model.isSaving"))
        #expect(screen.contains("guard !model.isSaving else { return }"))
    }

    @Test func pasteHandsTextToTheScanEntryPointWithoutReadingThePasteboard() throws {
        let screen = try source("Alfonso/Pairing/QRPairingScreen.swift")
        #expect(screen.contains("UIPasteControl(configuration: config)"))
        #expect(screen.contains("paste.target = self"))
        #expect(screen.contains("provider.loadObject(ofClass: NSString.self)"))
        #expect(screen.contains("await model.scanned(text)"))
        #expect(!screen.contains("UIPasteboard"))
        #expect(screen.contains("let paste = pasteButton(menu)"))
        for cameraState in ["camera == .denied", "missing", "camera == .allowed"] {
            let branch = try #require(screen.range(of: "if \(cameraState) {"))
            let nextBranch = screen[branch.upperBound...].range(of: "} else")
            let end = nextBranch?.lowerBound ?? screen.endIndex
            #expect(screen[branch.upperBound..<end].contains("paste]"), "no paste action for \(cameraState)")
        }
    }

    @Test func scannerFixtureOverridesAreAbsentWithoutDebug() throws {
        let screen = try source("Alfonso/Pairing/QRPairingScreen.swift")
        var debugBranches: [Bool] = []
        var releaseLines: [String] = []
        for line in screen.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#if ") { debugBranches.append(text == "#if DEBUG") }
            else if text == "#else", let debug = debugBranches.popLast() { debugBranches.append(!debug) }
            else if text == "#endif" { _ = debugBranches.popLast() }
            else if !debugBranches.contains(true) { releaseLines.append(text) }
        }
        let release = releaseLines.joined(separator: "\n")
        #expect(release.contains("final class QRPairingController"))
        #expect(!release.contains("fixtureCamera"))
        #expect(!release.contains("fixturePreview"))
        #expect(!release.contains("fixtureCapture"))
        #expect(!release.contains("aa:bb:cc:dd"))
    }

    @Test func temporaryPairingClientIsIsolatedAndCancellationReachesSDK() throws {
        let fed = try source("Alfonso/Pairing/FedQRPairing.swift")
        #expect(fed.contains("stateStore: FedMemoryStateStore()"))
        #expect(fed.contains("keyStore: AppStores.current.keychain.phoneKeys()"))
        #expect(fed.contains("withTaskCancellationHandler"))
        #expect(fed.contains("await fed.cancelPairing()"))
        #expect(fed.contains("await pending.cancel()"))
    }
}

/// The QR pairing screens drawn to PNG, light and dark, for review. Writes
/// only when `MOCK_RENDER_DIR` names a folder (pass it to `xcodebuild test`
/// as `TEST_RUNNER_MOCK_RENDER_DIR`); without it each test returns at once.
@MainActor
@Suite(.serialized)
struct QRPairingProveRenderTests: AsyncPredicateTestWaits {
    private static let folder = ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static let size = CGSize(width: 393, height: 852)

    /// A model whose scanned code is from the paired computer "Studio".
    private func makeModel(_ decision: QRPairingDecision, supported: Bool = true) -> QRPairingModel {
        let key = QRSample.key.map { String(format: "%02x", $0) }.joined()
        return QRPairingModel(
            dialer: ScriptedDialer(attempt: ScriptedAttempt(words: ["river", "apple", "cloud", "lamp"], decision: decision)),
            accountRows: { [] },
            paired: { [PairedComputer(peerPublicKeyHex: key, name: "Studio")] },
            save: { _ in Issue.record("proving the app saved a computer") },
            now: { QRSample.now },
            spentCodes: SpentPairingCodes(),
            appAttestSupported: supported)
    }

    /// A model at the prove step.
    private func atProve(_ decision: QRPairingDecision) async -> QRPairingModel {
        let model = makeModel(decision)
        model.startScan(QRSample.text())
        #expect(await eventually { if case .prove = model.step { return true }; return false })
        return model
    }

    @Test func proveSteps() async throws {
        guard Self.folder != nil else { return }
        // Each appearance gets its own model: hiding a drawn screen cancels
        // the model it showed.
        try await render("01-prove") { await atProve(.granted) }
        try await render("02-granted") {
            let model = await atProve(.granted)
            await model.proveApp()
            #expect({ if case .proved = model.step { return true }; return false }())
            return model
        }
        try await render("03-declined") {
            let model = await atProve(.declined)
            await model.proveApp()
            #expect({ if case .proofDeclined = model.step { return true }; return false }())
            return model
        }
        try await render("04-cannot-prove") {
            let model = makeModel(.granted, supported: false)
            await model.scanned(QRSample.text())
            #expect({ if case .cannotProve = model.step { return true }; return false }())
            return model
        }
    }

    @Test func cameraScreenOffersPaste() async throws {
        guard Self.folder != nil else { return }
        try await render("05-scan-or-paste") { makeModel(.granted) }
    }

    @Test func scannerOnlyAcceptsPasteWhileItsSceneIsActive() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let model = makeModel(.granted)
        let scanner = QRPairingController(model: model, fixtureCamera: .denied)
        let window = UIWindow(windowScene: scene)
        let previousKey = scene.keyWindow
        window.rootViewController = scanner
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousKey?.makeKey() }
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        scanner.paste(itemProviders: [NSItemProvider(object: QRSample.text() as NSString)])
        try await Task.sleep(for: .milliseconds(150))
        try #require(model.step == .scanning)

        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        scanner.paste(itemProviders: [NSItemProvider(object: QRSample.text() as NSString)])
        #expect(await eventually { if case .prove = model.step { return true }; return false })
    }

    @Test func cameraStopsOnDeactivationAndRestartsOnlyWhileScanning() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let model = makeModel(.granted)
        var capture: [Bool] = []
        let scanner = QRPairingController(model: model, fixtureCamera: .allowed, fixtureCapture: { capture.append($0) })
        let window = UIWindow(windowScene: scene)
        let previousKey = scene.keyWindow
        window.rootViewController = scanner
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousKey?.makeKey() }
        try #require(await eventually { capture == [true] })

        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        #expect(capture == [true, false])
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        #expect(capture == [true, false, true])
        model.startScan(QRSample.text())
        #expect(await eventually { capture == [true, false, true, false] })
        NotificationCenter.default.post(name: UIScene.willDeactivateNotification, object: scene)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        #expect(capture == [true, false, true, false])
    }

    /// Draws the whole screen, toolbar included, once in each appearance.
    private func render(_ name: String, _ make: () async -> QRPairingModel) async throws {
        guard let folder = Self.folder else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to draw in")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = QRPairingController(model: await make(), fixtureCamera: .allowed)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: Self.size)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file, options: .atomic)
            print("prove-the-app render: \(file.path)")
        }
    }
}
