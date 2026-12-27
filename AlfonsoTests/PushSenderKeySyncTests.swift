import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer's prefrontal as the sender key sync sees it: scripted replies to
/// `push.sender_keys`, an acknowledgement handler, and every call recorded.
/// Replies are prefrontal's own samples, decoded as `FedManagementClient.call`
/// returns them.
actor SenderKeyCore: ManagementClient {
    typealias Acknowledge = @Sendable ([String]) throws -> Data

    private var reads: [Result<Data, any Error>]
    private let acknowledge: Acknowledge
    /// What the vault answers, and whether the connection is quantum-safe.
    private let secrets: Result<Data, any Error>?
    private let link: Bool
    /// Held open by `holdNextRead()` until `releaseRead()`.
    private var heldRead: CheckedContinuation<Void, Never>?
    private var holdingNextRead = false
    private var readStarted: [CheckedContinuation<Void, Never>] = []

    private(set) var readCount = 0
    private(set) var acknowledged: [[String]] = []
    /// Every call's method and params, in order.
    private(set) var calls: [(method: String, params: [String: any Sendable])] = []

    /// `reads` are answered in order, the last one again once they run out.
    /// Without an `acknowledge` handler, an acknowledgement is answered with
    /// `{sealWith}` naming its first id.
    /// Without `secrets`, the computer's vault doesn't serve them.
    init(reads: [Result<Data, any Error>], secrets: Result<Data, any Error>? = nil, quantumSafe: Bool = true,
         acknowledge: Acknowledge? = nil) {
        self.reads = reads
        self.secrets = secrets
        link = quantumSafe
        self.acknowledge = acknowledge ?? { ids in
            try JSONSerialization.data(withJSONObject: ["sealWith": ids.first ?? ""])
        }
    }

    nonisolated var computerID: String? { nil }

    func hasQuantumSafeLink() async -> Bool { link }
    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.pushSecretsRead.rawValue || secrets != nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append((method, params))
        switch method {
        case FedOperation.pushSenderKeys.rawValue:
            readCount += 1
            for waiter in readStarted { waiter.resume() }
            readStarted = []
            if holdingNextRead {
                holdingNextRead = false
                await withCheckedContinuation { heldRead = $0 }
            }
            let reply = reads.count > 1 ? reads.removeFirst() : try #require(reads.first)
            return try reply.get()
        case FedOperation.pushSecretsRead.rawValue where secrets != nil:
            return try #require(secrets).get()
        case FedOperation.pushSenderKeyAck.rawValue:
            let ids = try #require(params["keyIds"] as? [String])
            acknowledged.append(ids)
            return try acknowledge(ids)
        default:
            throw ManagementCallError(message: "\(method) is not served here")
        }
    }

    /// The next read waits for `releaseRead()` before answering.
    func holdNextRead() { holdingNextRead = true }

    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }

    /// Returns once a read has started (immediately if one already has).
    func waitForRead() async {
        if readCount > 0 { return }
        await withCheckedContinuation { readStarted.append($0) }
    }
}

/// A key store that keeps only the keys `keeps` accepts, standing in for a
/// Keychain that held less than it was given.
struct PartialSenderKeyStore: PushSenderKeyRecords {
    let store: PushSenderKeyStore
    let keeps: @Sendable (PushSenderKey) -> Bool

    func pairingGeneration(forComputer computerID: String) -> UUID {
        store.pairingGeneration(forComputer: computerID)
    }

    func isCurrentPairingGeneration(_ generation: UUID, forComputer computerID: String) -> Bool {
        store.isCurrentPairingGeneration(generation, forComputer: computerID)
    }

    func replaceKeys(_ keys: [PushSenderKey], forComputer computerID: String, generation: UUID?) throws {
        try store.replaceKeys(keys.filter(keeps), forComputer: computerID, generation: generation)
    }

    func computer(_ computerID: String) throws -> PushSenderComputer? {
        try store.computer(computerID)
    }

    func recordSecrets(_ secrets: [Data: PushSecret], forComputer computerID: String, generation: UUID) throws {
        try store.recordSecrets(secrets, forComputer: computerID, generation: generation)
    }

    func recordSealKeyTaken(_ publicKeyHex: String, forComputer computerID: String, generation: UUID) throws {
        try store.recordSealKeyTaken(publicKeyHex, forComputer: computerID, generation: generation)
    }
}

/// The phone reads each computer's sender keys, stores them, and acknowledges
/// what it stored. Every test runs against a store of its own
/// (`isolatedSenderKeys`), never the shared Keychain item.
@Suite(.serialized, .isolatedSenderKeys)
struct PushSenderKeySyncTests {
    private let computer = "aa".repeated(32)

    private var store: PushSenderKeyStore {
        let store = PushSenderKeyStore.current
        #expect(store.serviceForTesting != PushSenderKeyStore.service, "the test is writing the shared store")
        return store
    }

    private func refusal(_ sample: String) -> any Error {
        do {
            _ = try PushAuthVectorCorpus.reply(sample)
            return ManagementCallError(message: "\(sample) decoded as a reply")
        } catch {
            return error
        }
    }

    private func macKey() throws -> PushSenderKey {
        try #require(try PushSenderKeyWire.keys(from: PushAuthVectorCorpus.reply("sender-keys-current")).first)
    }

    private func storedIDs() throws -> [String]? {
        try store.computer(computer)?.keys.map(\.keyIDHex)
    }

    /// Prefrontal seals version 2 as soon as the acknowledgement commits, so the
    /// keys must be in the store, exactly those, before it is sent.
    @Test func keysAreStoredBeforeTheyAreAcknowledged() async throws {
        let store = store
        let computer = computer
        let core = SenderKeyCore(
            reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-retiring"))],
            acknowledge: { ids in
                let held = try store.computer(computer)?.keys.map(\.keyIDHex)
                #expect(held == ids, "acknowledged \(ids) while the store held \(held ?? [])")
                return try PushAuthVectorCorpus.reply("sender-key-ack")
            })
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        let both = [PushAuthVectorCorpus.imposterKeyID, PushAuthVectorCorpus.macSenderKeyID]
        #expect(outcomes == [.acknowledged(keyIDs: both, sealWith: PushAuthVectorCorpus.imposterKeyID)])
        #expect(await core.acknowledged == [both])
        #expect(try storedIDs() == both)
    }

    @Test func aReadFinishingAfterUnpairCannotRestoreSenderKeys() async throws {
        let store = store
        let computer = computer
        try store.replaceKeys([try macKey()], forComputer: computer)
        let core = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        let sync = PushSenderKeySync(store: store)

        await core.holdNextRead()
        let read = Task { await sync.sync(computerID: computer, client: core) }
        await core.waitForRead()
        try store.retain(only: [])
        await core.releaseRead()
        _ = await read.value

        #expect(try store.computer(computer) == nil)
        #expect(await core.acknowledged.isEmpty)

        try store.retain(only: [computer])
        _ = await sync.sync(computerID: computer, client: core)
        #expect(try storedIDs() == [PushAuthVectorCorpus.macSenderKeyID])
    }

    /// During a vault outage prefrontal refuses the read; the phone keeps what it
    /// had and acknowledges nothing.
    @Test func anOutageKeepsTheStoredKeysAndSendsNoAcknowledgement() async throws {
        try store.replaceKeys([try macKey()], forComputer: computer)
        let core = SenderKeyCore(reads: [.failure(refusal("sender-keys-vault-outage"))])
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.readFailed(code: PushSenderKeyWire.unavailableCode)])
        #expect(try storedIDs() == [PushAuthVectorCorpus.macSenderKeyID])
        #expect(await core.acknowledged.isEmpty)
        #expect(await core.readCount == 1, "a refused read was retried")
    }

    /// A listing the store refuses, here a key whose id is not its digest,
    /// changes nothing and is not acknowledged.
    @Test func aBadKeyStoresNothingAndSendsNoAcknowledgement() async throws {
        let mac = try macKey()
        try store.replaceKeys([mac], forComputer: computer)
        let listing: [String: Any] = ["keys": [
            ["keyId": PushAuthVectorCorpus.imposterKeyID, "publicKey": PushAuthVectorCorpus.imposterPublicKey,
             "state": "current"],
            ["keyId": PushAuthVectorCorpus.imposterKeyID, "publicKey": PushAuthVectorCorpus.macSenderPublicKey,
             "state": "next"],
        ]]
        let core = SenderKeyCore(reads: [.success(try JSONSerialization.data(withJSONObject: listing))])
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.storeFailed])
        #expect(try store.computer(computer)?.keys == [mac], "a refused listing changed the stored keys")
        #expect(await core.acknowledged.isEmpty)
    }

    /// The acknowledgement names what the store gave back, never a listed key
    /// the store doesn't hold.
    @Test func theAcknowledgementNamesOnlyKeysReadBack() async throws {
        let partial = PartialSenderKeyStore(store: store) { $0.state == .current }
        let core = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-retiring"))])
        let outcomes = await PushSenderKeySync(store: partial).sync(computerID: computer, client: core)
        #expect(await core.acknowledged == [[PushAuthVectorCorpus.imposterKeyID]],
                "acknowledged a key the store doesn't hold")
        #expect(outcomes == [.acknowledged(
            keyIDs: [PushAuthVectorCorpus.imposterKeyID], sealWith: PushAuthVectorCorpus.imposterKeyID)])
    }

    /// A computer listing no keys leaves the phone holding none for it, and
    /// an empty acknowledgement is never sent (prefrontal refuses one).
    @Test func anEmptyListingReplacesTheSetAndSendsNoAcknowledgement() async throws {
        try store.replaceKeys([try macKey()], forComputer: computer)
        let core = SenderKeyCore(reads: [.success(Data(#"{"keys":[]}"#.utf8))])
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.nothingToAcknowledge])
        #expect(try storedIDs() == [])
        #expect(await core.acknowledged.isEmpty)
    }

    /// Prefrontal rotated between the read and the acknowledgement: one re-read,
    /// then the new set is acknowledged.
    @Test func anUnknownKeyRefusalReadsAgainOnce() async throws {
        let core = SenderKeyCore(
            reads: [
                .success(try PushAuthVectorCorpus.reply("sender-keys-retiring")),
                .success(try PushAuthVectorCorpus.reply("sender-keys-current")),
            ],
            acknowledge: { [refusal = refusal("sender-key-ack-unknown")] ids in
                guard ids == [PushAuthVectorCorpus.macSenderKeyID] else { throw refusal }
                return try JSONSerialization.data(withJSONObject: ["sealWith": ids[0]])
            })
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.acknowledged(
            keyIDs: [PushAuthVectorCorpus.macSenderKeyID], sealWith: PushAuthVectorCorpus.macSenderKeyID)])
        #expect(await core.readCount == 2)
        #expect(try storedIDs() == [PushAuthVectorCorpus.macSenderKeyID])
    }

    /// A second refusal ends the run: no third read, no backoff loop.
    @Test func aSecondUnknownKeyRefusalStops() async throws {
        let core = SenderKeyCore(
            reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-retiring"))],
            acknowledge: { [refusal = refusal("sender-key-ack-unknown")] _ in throw refusal })
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.acknowledgementFailed(code: PushSenderKeyWire.unknownKeyCode)])
        #expect(await core.readCount == 2, "the run did not read exactly twice")
        #expect(await core.acknowledged.count == 2)
    }

    /// Any other refusal, such as the simulator profile not being served the
    /// acknowledgement, is not retried.
    @Test func anotherRefusalIsNotRetried() async throws {
        let core = SenderKeyCore(
            reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))],
            acknowledge: { _ in throw ManagementCallError(message: "not granted", code: "unauthorized") })
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.acknowledgementFailed(code: "unauthorized")])
        #expect(await core.readCount == 1)
        #expect(await core.acknowledged.count == 1)
    }

    /// A key to seal with that the phone didn't acknowledge is logged and
    /// changes nothing.
    @Test func aSealWithOutsideTheAcknowledgementIsOnlyLogged() async throws {
        let core = SenderKeyCore(
            reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))],
            acknowledge: { _ in try PushAuthVectorCorpus.reply("sender-key-ack") })
        let outcomes = await PushSenderKeySync(store: store).sync(computerID: computer, client: core)
        #expect(outcomes == [.acknowledged(
            keyIDs: [PushAuthVectorCorpus.macSenderKeyID], sealWith: PushAuthVectorCorpus.imposterKeyID)])
        #expect(await core.readCount == 1)
        #expect(await core.acknowledged.count == 1)
        #expect(try storedIDs() == [PushAuthVectorCorpus.macSenderKeyID])
    }

    @Test func aRetiredPairingCannotDisplaceTheRepairedComputersQueuedSync() async throws {
        let store = store
        let computer = computer
        let old = try FedManagementClient(computer: PairedComputer(peerPublicKeyHex: computer, name: "Desk"),
            account: FedSettings(), dialOverride: { throw FedFailure.disconnected })
        let prior = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        let fresh = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        let sync = PushSenderKeySync(store: store)
        await prior.holdNextRead()
        let run = Task { await sync.sync(computerID: computer, client: prior) }
        await prior.waitForRead()
        try store.retain(only: [])
        try store.retain(only: [computer])
        await sync.sync(computerID: computer, client: fresh)
        await sync.sync(computerID: computer, client: old)
        await prior.releaseRead()
        _ = await run.value

        #expect(await fresh.readCount == 1)
        #expect(await fresh.acknowledged == [[PushAuthVectorCorpus.macSenderKeyID]])
        #expect(try storedIDs() == [PushAuthVectorCorpus.macSenderKeyID])
    }

    /// Requests that arrive while a computer's run is going fold into exactly
    /// one more run.
    @Test func requestsDuringARunGiveExactlyOneMoreRun() async throws {
        let core = SenderKeyCore(reads: [.success(try PushAuthVectorCorpus.reply("sender-keys-current"))])
        await core.holdNextRead()
        let sync = PushSenderKeySync(store: store)
        let computer = computer
        let first = Task { await sync.sync(computerID: computer, client: core) }
        await core.waitForRead()
        for _ in 0..<3 {
            let folded = await sync.sync(computerID: computer, client: core)
            #expect(folded.isEmpty, "a request during a run ran a sync of its own")
        }
        await core.releaseRead()
        let outcomes = await first.value
        #expect(outcomes.count == 2, "three requests during a run gave \(outcomes.count - 1) more runs")
        #expect(await core.readCount == 2)
        // With the run over, the next request runs at once.
        #expect(await sync.sync(computerID: computer, client: core).count == 1)
    }
}

/// Each new session a computer's client installs announces itself once, which
/// is what runs the sync; a session already installed doesn't.
@Suite(.serialized, .isolatedSenderKeys)
struct SessionInstalledEventTests {
    /// Dials hand out a fresh unconnected session each; a dial can be held
    /// open until released.
    private actor Dialer {
        private(set) var dialCount = 0
        private var held: CheckedContinuation<Void, Never>?
        private var holding = false

        func hold() { holding = true }

        func release() {
            holding = false
            held?.resume()
            held = nil
        }

        func dial() async throws -> SubcFedClient {
            dialCount += 1
            if holding { await withCheckedContinuation { held = $0 } }
            return try DisconnectDuringDialTests.makeSession()
        }
    }

    private func manager(_ dialer: Dialer) throws -> FedManagementClient {
        try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: "", name: "home-mac"), account: FedSettings(),
            dialOverride: { try await dialer.dial() })
    }

    /// Ends the stream and counts what it had yielded.
    private func events(of manager: FedManagementClient) async -> Int {
        await manager.endSessionEventsForTesting()
        var count = 0
        for await _ in manager.sessionsInstalled { count += 1 }
        return count
    }

    @Test func eachInstalledSessionYieldsOneEvent() async throws {
        let dialer = Dialer()
        let manager = try manager(dialer)
        let first = try await manager.ensureClientForTesting()
        // An unconnected session can't serve a call, so the next call dials
        // and installs another.
        let second = try await manager.ensureClientForTesting()
        #expect(first !== second)
        #expect(await dialer.dialCount == 2)
        #expect(await events(of: manager) == 2)
    }

    /// Callers sharing one dial all receive its session, which was installed
    /// once and announced once.
    @Test func callersSharingOneDialYieldOneEvent() async throws {
        let dialer = Dialer()
        await dialer.hold()
        let manager = try manager(dialer)
        let one = Task { try await manager.ensureClientForTesting() }
        let two = Task { try await manager.ensureClientForTesting() }
        let deadline = ContinuousClock.now + .seconds(30)
        while await manager.dialWaitsForTesting < 2, ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(await manager.dialWaitsForTesting == 2, "the second caller never joined the dial")
        await dialer.release()
        let sessions = (try await one.value, try await two.value)
        #expect(sessions.0 === sessions.1)
        #expect(await dialer.dialCount == 1)
        #expect(await events(of: manager) == 1, "a session already installed was announced again")
    }

    /// The app follows every live computer client's events, runs the sync
    /// through that computer's own client, and ends the listeners when the
    /// transport is replaced.
    @Test func theAppListensToEveryLiveClientsSessions() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/AppEnvironment.swift"),
            encoding: .utf8)
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(text.contains("environment.followSenderKeys(of: transport.computers)"),
                "the launch transport's clients are not followed")
        #expect(text.contains("link = transport.link followSenderKeys(of: transport.computers)"),
                "a replaced transport's clients are not followed")
        #expect(text.contains("for listener in senderKeyListeners { listener.cancel() }"),
                "the previous transport's listeners are not ended")
        #expect(text.contains("loginModel.onSealingKeyReplaced = { [weak environment] in environment?.sealingKeyWasReplaced() }"),
                "nobody tells the computers the phone's new sealing key once it was replaced")
        #expect(text.contains("senderKeyListeners.append(Task { await sync.syncAll(computers) })"))
        #expect(text.contains("ConfigConsentKeyRegistry.shared.followSessions(computerID: computerID, client: client) { await sync.sync(computerID: computerID, client: client) }"))
        let registry = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Elicitations/ConfigConsentKey.swift"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(registry.contains("for await _ in client.sessionsInstalled {"))
        #expect(registry.contains("group.addTask { await onInstall() }"))
    }
}
