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
