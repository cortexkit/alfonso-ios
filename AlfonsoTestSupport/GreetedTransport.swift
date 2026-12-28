import Foundation
@testable import Alfonso
@testable import SubcFed

/// A computer greets first: it sends its hello right behind the handshake, and
/// the phone sends its own only after it has read that one. The test computers
/// answer a hello with theirs. So this one gives them a hello at once, and keeps
/// the phone's own from them when it comes.
final class GreetedTransport: FedSessionByteTransport {
    private let computer: any FedSessionByteTransport
    private let waitsForHello = LockedValue(true)

    init(to computer: any FedSessionByteTransport) async throws {
        self.computer = computer
        let hello = FedHelloCodec.buildLocalHello(
            policy: try FedHelloPolicy(), incarnation: "00000000-0000-4000-8000-0000000000cc",
            ledgerEpoch: "00000000-0000-4000-8000-0000000000dd", connectionAttemptID: String(repeating: "e", count: 32))
        try await computer.send(try FedFrameCodec.encode(hello, negotiationComplete: false, negotiatedFeatures: []))
    }

    func receive() async throws -> Data { try await computer.receive() }
    func close() async { await computer.close() }

    func send(_ data: Data) async throws {
        if waitsForHello.withLock({ waits in defer { waits = false }; return waits }) { return }
        try await computer.send(data)
    }
}
