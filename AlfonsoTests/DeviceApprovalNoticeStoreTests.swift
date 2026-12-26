import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// The notice store and sink the rendezvous client is configured with,
/// driven through a real `FedRendezvousClient` over a scripted control
/// socket: a notice is acknowledged only after it is recorded, and a store
/// failure means no acknowledgement at all.
@MainActor
struct DeviceApprovalNoticeStoreTests {
    /// The service's side of a control socket: frames the test pushes are
    /// what the client receives, and every frame the client sends is kept.
    actor ScriptedControlSocket: FedWebSocketStream {
        private var inbound: [FedWebSocketMessage] = []
        private var waiting: CheckedContinuation<FedWebSocketMessage?, Never>?
        private(set) var sent: [String] = []
        private(set) var closed = false

        func push(_ text: String) {
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: .text(text))
            } else {
                inbound.append(.text(text))
            }
        }

        func send(_ message: FedWebSocketMessage) async throws {
            if case let .text(text) = message { sent.append(text) }
        }

        func receive() async throws -> FedWebSocketMessage? {
            if !inbound.isEmpty { return inbound.removeFirst() }
            if closed { return nil }
            return await withCheckedContinuation { waiting = $0 }
        }

        func close() async {
            closed = true
            waiting?.resume(returning: nil)
            waiting = nil
        }

        var acks: [String] { sent.filter { $0.contains("_ack\"") } }
    }

    private static let accountKey = try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 9, count: 32))
    private static let keyID = "test-account-key"
    private static let account = "01ARZ3NDEKTSV4RRFFQ69G5FAV"

    private static func signed(_ payload: [String: Any]) throws -> String {
        let object = try RdvJSONValue.parseObject(DeviceApprovalVectors.json(payload))
        let digest = Data(SHA256.hash(data: try RdvCanonicalJSON.canonicalize(.object(object))))
        let envelope = RdvJSONObject([
            "type": .string("signed"), "key_id": .string(keyID), "payload": .object(object),
            "sig_hex": .string(HexEncoding.encode(try accountKey.signature(for: digest))),
        ])
        return try RdvCanonicalJSON.canonicalString(.object(envelope))
    }

    /// Connects a client configured with the app's notice handling over
    /// `inner`, and returns it with its socket and the model it feeds.
    private func connect(
        inner: any FedDeviceApprovalNoticeStore
    ) async throws -> (FedRendezvousClient, ScriptedControlSocket, DeviceApprovalModel) {
        let model = DeviceApprovalModel()
        let inbox = DeviceApprovalNoticeInbox { notice in model.apply(notice) }
        let identity = try FedRendezvousIdentity(
            accountId: Self.account, tokenId: "token", tokenVersion: "1", deviceToken: "device-token",
            x25519Key: FedNoiseKeyPair(privateKey: Data(repeating: 5, count: 32)),
            ed25519PrivateKey: Data(repeating: 6, count: 32))
        var configuration = FedRendezvousClient.Configuration(
            controlURL: URL(string: "wss://rdv.test.invalid/v1/ws")!, identity: identity,
            signingKeyPin: RdvAccountSigningKeyPin(keyId: Self.keyID, ed25519PublicKey: Self.accountKey.publicKey))
        configuration.deviceApprovals = DeviceApprovalNotices.handling(
            store: inner, inbox: inbox, nowMS: { 2_000 })
        let socket = ScriptedControlSocket()
        let client = FedRendezvousClient(configuration: configuration) { _ in socket }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        await socket.push(try RdvCanonicalJSON.canonicalString(.object(RdvJSONObject([
            "type": .string("hello_challenge"), "challenge_id": .string("01HZTESTCHALLENGE"),
            "nonce": .string(String(repeating: "ab", count: 32)),
            "server_eph_x25519_pubkey": .string(HexEncoding.encode(ephemeral.publicKey.rawRepresentation)),
            "expires_at_ms": .string("4102444800000"),
        ]))))
        await socket.push(try Self.signed(["type": "registry_snapshot", "server_seq": "100", "devices": []]))
        try await client.connect()
        return (client, socket, model)
    }

    /// Waits until the socket has sent an acknowledgement or been closed.
    private func settle(_ socket: ScriptedControlSocket) async throws {
        for _ in 0..<200 {
            if await !socket.acks.isEmpty { return }
            if await socket.closed { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The published merge notice, renumbered to follow the snapshot so the
    /// client applies it rather than resyncing over a gap.
    private static func mergeNotice() throws -> [String: Any] {
        var payload = try DeviceApprovalVectors.noticePayload(4)
        payload["server_seq"] = "101"
        return payload
    }

    private func openedMemoryStore() async throws -> FedMemoryStateStore {
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: Data(repeating: 5, count: 32))
        return store
    }

    /// A merge notice is presented and then acknowledged.
    @Test func aMergeNoticeIsPresentedAndAcknowledged() async throws {
        let (client, socket, model) = try await connect(inner: try await openedMemoryStore())
        await socket.push(try Self.signed(try Self.mergeNotice()))
        try await settle(socket)
        #expect(await socket.acks.count == 1)
        for _ in 0..<100 where model.merges.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.merges.first?.noticeID == "01ARZ3NDEKTSV4RRFFQ69G5FB0")
        await client.disconnect()
    }

    /// The same when SubcFed's own seen-mark store fails underneath: a store
    /// that isn't open can't commit the mark.
    @Test func aSeenMarkFailureSendsNoAcknowledgement() async throws {
        let (client, socket, _) = try await connect(inner: FailingNoticeStore())
        await socket.push(try Self.signed(try DeviceApprovalVectors.noticePayload(0)))
        try await settle(socket)
        #expect(await socket.acks.isEmpty)
        #expect(await socket.closed)
        await client.disconnect()
    }
}

/// A notice store whose seen-mark commit always fails, standing in for a
/// transport-state database that can't be written.
private struct FailingNoticeStore: FedDeviceApprovalNoticeStore {
    struct Failure: Error {}
    private let inner = FedMemoryStateStore()

    func processDeviceApprovalNotice(
        _ notice: DeviceApprovalNotice, account: String, nowMS: UInt64,
        present: @Sendable (DeviceApprovalNotice) -> Void
    ) async throws { throw Failure() }
    func pruneDeviceApprovalNotices(nowMS: UInt64) async throws {}
    func open(localPublicKey: Data) async throws -> FedStateOpenResult { try await inner.open(localPublicKey: localPublicKey) }
    func acknowledgeReenrollment(_ acknowledgment: FedReenrollmentAcknowledgment) async throws { throw Failure() }
    func reserveCatalogGeneration() async throws -> FedReservation { throw Failure() }
    func reserveEffectSequence() async throws -> FedReservation { throw Failure() }
    func commitIntent(_ record: FedUnresolvedEffectRecord) async throws { throw Failure() }
    func markSent(effect: FedEffectID, responderStaticPublicKey: Data) async throws { throw Failure() }
    func commitTerminal(
        effect: FedEffectID, responderStaticPublicKey: Data, disposition: FedEffectDisposition,
        terminalBody: Data?, terminalKind: String?, terminalCode: String?
    ) async throws { throw Failure() }
    func commitConfirmedWatermark(responderStaticPublicKey: Data, watermark: FedConfirmedWatermark) async throws { throw Failure() }
    func observePeerHello(responderStaticPublicKey: Data, peerIncarnation: String, peerLedgerEpoch: String) async throws { throw Failure() }
    func poisonLedgerEpoch(responderStaticPublicKey: Data, epoch: String) async throws { throw Failure() }
    func snapshot() async throws -> FedStateDocument { throw Failure() }
    func destination(forResponderPublicKey publicKey: Data) async throws -> FedDestinationState? { throw Failure() }
    func unsettledEffects(forResponderPublicKey publicKey: Data) async throws -> [FedUnresolvedEffectRecord] { throw Failure() }
}
