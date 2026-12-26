import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// How a share leaves the share session for the app (only with proof it
/// never ran, once per share id), how the share sheet settles each share
/// within its time limit, and the 30-day rule.
@Suite(.serialized)
struct ShareHandOffTests {
    static let own = Data(repeating: 2, count: 32)
    static let computerA = Data(repeating: 0xA1, count: 32)
    static let computerB = Data(repeating: 0xB2, count: 32)
    static var computerAID: String { HexEncoding.encode(computerA) }
    static var computerBID: String { HexEncoding.encode(computerB) }

    static func mark(_ shareID: String) -> FedShareMark {
        FedShareMark(destinationKey: computerA, ownKey: own, requestBytes: Data(shareID.utf8), epoch: "epoch")
    }

    /// Records an attempt the way SubcFed's share client does: a claim, the
    /// mark written before any byte, then the answer under that claim.
    @discardableResult
    static func attempt(_ shareID: String, ledger: FedShareLedger, answer: FedShareOutcome) throws -> UInt64 {
        let claim = try ledger.claim(shareID)
        try ledger.markIfAbsent(shareID, mark: mark(shareID))
        try ledger.record(answer, shareID: shareID, claim: claim)
        return claim
    }

    static let neverRan = FedShareOutcome(.refused, kind: "error", code: "fed_busy", neverRan: true)

    // MARK: Moving to the app

    @Test func aShareMovesToTheAppOnlyWithProofItNeverRan() throws {
        let root = ShareCallTests.folder("share-move")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)

        // Never claimed or marked: no byte of it was ever written.
        let unwritten = ShareCallTests.agentShare()
        #expect(try ShareHandOff.moveToInbox(unwritten, claim: nil, ledger: ledger, root: root))
        #expect(try ledger.entry(shareID: unwritten.id)?.moved == true)

        // Marked, and the computer said it may have run it.
        let unknown = ShareCallTests.agentShare()
        let unknownClaim = try Self.attempt(unknown.id, ledger: ledger, answer: FedShareOutcome(.unknown))
        #expect(try !ShareHandOff.moveToInbox(unknown, claim: unknownClaim, ledger: ledger, root: root))

        // Marked, and refused with never_ran on its newest claim.
        let refused = ShareCallTests.agentShare()
        let refusedClaim = try Self.attempt(refused.id, ledger: ledger, answer: Self.neverRan)
        #expect(try ShareHandOff.moveToInbox(refused, claim: refusedClaim, ledger: ledger, root: root))

        // The same refusal, but without the claim it was answered under.
        let unclaimed = ShareCallTests.agentShare()
        try Self.attempt(unclaimed.id, ledger: ledger, answer: Self.neverRan)
        #expect(try !ShareHandOff.moveToInbox(unclaimed, claim: nil, ledger: ledger, root: root))

        // A refusal on a claim a later attempt superseded proves nothing now.
        let superseded = ShareCallTests.agentShare()
        let oldClaim = try Self.attempt(superseded.id, ledger: ledger, answer: Self.neverRan)
        _ = try ledger.claim(superseded.id)
        #expect(try !ShareHandOff.moveToInbox(superseded, claim: oldClaim, ledger: ledger, root: root))

        #expect(Set(ShareInboxItem.loadAll(from: root).map(\.id)) == [unwritten.id, refused.id],
                "a share that may have run reached the app's inbox")
    }

    @Test func movingTheSameShareTwiceLeavesOneInboxShare() throws {
        let root = ShareCallTests.folder("share-move-twice")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let item = ShareCallTests.roomShare()
        #expect(try ShareHandOff.moveToInbox(item, claim: nil, ledger: ledger, root: root))
        #expect(try ShareHandOff.moveToInbox(item, claim: nil, ledger: ledger, root: root))
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [item.id])
        // A moved share can never travel as a share again.
        #expect(throws: (any Error).self) { try ledger.claim(item.id) }
    }

    // MARK: The 30-day rule

    @Test func aShareOlderThanThirtyDaysCanOnlyBeUnknown() async throws {
        let root = ShareCallTests.folder("share-expired")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let old = ShareCallTests.agentShare(FedShareCodec.mintShareID(now: Date().addingTimeInterval(-31 * 86_400)))
        // No ledger entry at all: its mark may have been pruned, so absence
        // proves nothing.
        #expect(try !ShareHandOff.moveToInbox(old, claim: nil, ledger: ledger, root: root))
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)

        let sender = ShareSender(
            root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root),
            session: { _, _ in [] })
        let pending = try sender.record([old], caller: ShareCallTests.caller)
        #expect(sender.settle(pending[0], answer: ShareCallAnswer(
            shareID: old.id, claim: nil, outcome: FedShareOutcome(.outbox))) == .mayHaveArrived)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(SharePending.loadAll(from: root).map(\.state) == [.mayHaveArrived])

        // One a day younger than the limit still moves.
        let recent = ShareCallTests.agentShare(FedShareCodec.mintShareID(now: Date().addingTimeInterval(-29 * 86_400)))
        #expect(try ShareHandOff.moveToInbox(recent, claim: nil, ledger: ledger, root: root))
    }

    // MARK: Sending

    @Test func aRoomShareSavedWithThePreviousModuleSendsToPrefrontal() async throws {
        let root = ShareCallTests.folder("saved-room-share")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let directory = try await Self.directory(at: root)
        let item = ShareCallTests.roomShare(computer: Self.computerAID)
        let sessions = Sessions(answers: [:], ledger: ledger, root: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: directory, session: sessions.session)
        let oldModule = try HistoricalPrefrontalSample.moduleID()
        try #require(oldModule != "prefrontal")
        let original = SharePending.Request(module: oldModule, body: try ShareCall.body(for: item, caller: ShareCallTests.caller))
        try SharePending(item: item, request: original, state: .sending).save(to: root)

        let reloaded = SharePending.loadAll(from: root)
        #expect(reloaded.map(\.request) == [original])
        #expect(await sender.send(reloaded) == [item.id: .sent])
        #expect(sessions.calls.count == 1)
        let sent = try #require(sessions.calls.first?.requests.first)
        #expect(sent.module == "prefrontal")
        #expect(sent.body == original.body)
        #expect(sent.shareID == item.id)
        #expect(SharePending.loadAll(from: root).isEmpty)
    }

    /// A directory snapshot for both computers, saying whether each serves
    /// share sessions as the test needs.
    static func directory(at root: URL, advertised: Bool = true) async throws -> FedShareDirectory {
        let store = FedMemoryStateStore()
        _ = try await store.open(localPublicKey: own)
        let directory = FedShareDirectory(directoryURL: root)
        try await directory.update(
            computers: [
                FedShareComputer(
                    publicKey: computerA,
                    lanCandidates: [try FedLANDirectCandidate(candidateID: "lan", host: "192.168.1.2", port: 9)],
                    advertisedShareV1: advertised),
                FedShareComputer(publicKey: computerB, advertisedShareV1: advertised),
            ],
            ownPublicKey: own, stateStore: store)
        return directory
    }

    /// Stands in for one computer's share session, recording each call and
    /// answering each share as scripted, through the ledger as SubcFed does.
    final class Sessions: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(computer: Data, requests: [FedShareRequest], recorded: [SharePending])] = []
        let answers: [String: FedShareOutcome]
        let ledger: FedShareLedger
        let root: URL

        init(answers: [String: FedShareOutcome], ledger: FedShareLedger, root: URL) {
            self.answers = answers
            self.ledger = ledger
            self.root = root
        }

        func session(_ requests: [FedShareRequest], _ entry: FedShareDirectoryEntry) async throws -> [ShareCallAnswer] {
            // What the share sheet had recorded when the session began.
            let recorded = SharePending.loadAll(from: root)
            lock.withLock { calls.append((entry.publicKey, requests, recorded)) }
            return try requests.map { request in
                let outcome = answers[request.shareID] ?? FedShareOutcome(.sent, kind: "response")
                let claim = try ShareHandOffTests.attempt(request.shareID, ledger: ledger, answer: outcome)
                return ShareCallAnswer(shareID: request.shareID, claim: claim, outcome: outcome)
            }
        }
    }

    @Test func aModuleRefusalKeepsTheShareWithoutReportingDelivery() async throws {
        let root = ShareCallTests.folder("share-refusal")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let directory = try await Self.directory(at: root)
        let item = ShareCallTests.agentShare(computer: Self.computerAID)
        let refusal = FedShareOutcome(.sent, kind: "error", code: "invalid_request")
        let sessions = Sessions(answers: [item.id: refusal], ledger: ledger, root: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: directory, session: sessions.session)
        let results = await sender.send(try sender.record([item], caller: ShareCallTests.caller))

        #expect(results[item.id] != .sent)
        #expect(SharePending.loadAll(from: root).first(where: { $0.id == item.id })?.item.text == item.text)
        #expect(ShareInboxItem.loadAll(from: root).isEmpty)
        #expect(sessions.calls.count == 1)
    }

    @Test func eachComputersSharesGoInOneSessionAndSettleByTheirOutcome() async throws {
        let root = ShareCallTests.folder("share-send")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let directory = try await Self.directory(at: root)
        let sent = ShareCallTests.agentShare(computer: Self.computerAID)
        let refused = ShareCallTests.roomShare(computer: Self.computerAID)
        let unknown = ShareCallTests.agentShare(computer: Self.computerBID)
        let sessions = Sessions(
            answers: [refused.id: Self.neverRan, unknown.id: FedShareOutcome(.unknown)], ledger: ledger, root: root)
        let sender = ShareSender(root: root, ledger: ledger, directory: directory, session: sessions.session)

        let pending = try sender.record([sent, refused, unknown], caller: ShareCallTests.caller)
        let results = await sender.send(pending)

        #expect(results == [sent.id: .sent, refused.id: .willSend, unknown.id: .mayHaveArrived])
        #expect(sessions.calls.count == 2, "a computer's shares took more than one session")
        let toA = try #require(sessions.calls.first { $0.computer == Self.computerA })
        #expect(toA.requests.map(\.shareID) == [sent.id, refused.id])
        for call in sessions.calls {
            for request in call.requests {
                let record = try #require(call.recorded.first { $0.id == request.shareID },
                                          "a share was sent before its record was written")
                #expect(record.request == SharePending.Request(module: request.module, body: request.body))
            }
        }
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [refused.id])
        #expect(SharePending.loadAll(from: root).map(\.id) == [unknown.id])
        #expect(SharePending.loadAll(from: root).map(\.state) == [.mayHaveArrived])
    }

    /// A computer that doesn't serve share sessions gets no connection, and
    /// SubcFed's own client answers that nothing was written, so every share
    /// goes to the app.
    @Test func aComputerWithoutShareSessionsHasItsSharesHandedToTheApp() async throws {
        let root = ShareCallTests.folder("share-unsupported")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let directory = try await Self.directory(at: root, advertised: false)
        let keys = try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 9, count: 32))
        let client = FedShareClient(keyStore: keys, ledger: ledger, helloPolicy: try FedHelloPolicy(deviceName: "Phone"))
        let sender = ShareSender(
            root: root, ledger: ledger, directory: directory,
            session: { try await client.send($0, to: $1).calls.map(ShareCallAnswer.init) })
        let items = [ShareCallTests.agentShare(computer: Self.computerAID), ShareCallTests.roomShare(computer: Self.computerAID)]
        let results = await sender.send(try sender.record(items, caller: ShareCallTests.caller))
        #expect(Set(results.values) == [.willSend])
        #expect(ShareInboxItem.loadAll(from: root).count == 2)
        #expect(SharePending.loadAll(from: root).isEmpty)
    }

    /// The share sheet never hangs: when the session outruns the time limit,
    /// the page gets its results, a share already marked may have arrived,
    /// and one never written goes to the app.
    @Test func aSessionPastTheTimeLimitLeavesOnlyUnwrittenSharesForTheApp() async throws {
        let root = ShareCallTests.folder("share-timeout")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let directory = try await Self.directory(at: root)
        let written = ShareCallTests.agentShare(computer: Self.computerAID)
        let unwritten = ShareCallTests.agentShare(computer: Self.computerAID)
        var sender = ShareSender(root: root, ledger: ledger, directory: directory, session: { requests, _ in
            let claim = try ledger.claim(requests[0].shareID)
            try ledger.markIfAbsent(requests[0].shareID, mark: ShareHandOffTests.mark(requests[0].shareID))
            _ = claim
            // A session that ignores cancellation and never answers in time.
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return []
        })
        sender.timeLimit = .milliseconds(300)
        let started = ContinuousClock.now
        let results = await sender.send(try sender.record([written, unwritten], caller: ShareCallTests.caller))
        #expect(ContinuousClock.now - started < .seconds(3), "the share sheet waited for the session")
        #expect(results == [written.id: .mayHaveArrived, unwritten.id: .willSend])
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [unwritten.id])
    }

    /// Without the app's caller identity no share-session call can match the
    /// app's own, so the share goes to the app unsent.
    @Test func aShareWithoutTheCallerIdentityGoesToTheApp() async throws {
        let root = ShareCallTests.folder("share-no-caller")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let sessions = Sessions(answers: [:], ledger: ledger, root: root)
        let sender = ShareSender(
            root: root, ledger: ledger, directory: try await Self.directory(at: root), session: sessions.session)
        let item = ShareCallTests.agentShare(computer: Self.computerAID)
        let pending = try sender.record([item], caller: nil)
        #expect(pending[0].request == nil)
        #expect(await sender.send(pending) == [item.id: .willSend])
        #expect(sessions.calls.isEmpty)
    }

    /// A share another process already moved (the app taking an abandoned
    /// record) is the app's, whatever the session answered.
    @Test func aShareMovedMeanwhileIsTheAppsToSend() throws {
        let root = ShareCallTests.folder("share-moved-meanwhile")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let sender = ShareSender(
            root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root), session: { _, _ in [] })
        let item = ShareCallTests.agentShare()
        let pending = try sender.record([item], caller: ShareCallTests.caller)
        #expect(try ShareHandOff.moveToInbox(item, claim: nil, ledger: ledger, root: root))
        #expect(sender.settle(pending[0], answer: ShareCallAnswer(
            shareID: item.id, claim: nil, outcome: FedShareOutcome(.discarded))) == .willSend)
        #expect(SharePending.loadAll(from: root).isEmpty)
    }
}

/// A single executor lane models a device with no spare cooperative worker.
/// A blocked ledger must suspend its caller, leaving that lane free for a probe.
@Suite(.serialized)
struct ShareStoreConcurrencyTests {
    private final class OneLane: TaskExecutor {
        private let queue = DispatchQueue(label: "share-test.executor")

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var values: Set<String> = []

        func set(_ value: String) { lock.withLock { _ = values.insert(value) } }
        func has(_ value: String) -> Bool { lock.withLock { values.contains(value) } }
    }

    private func wait(_ state: State, for value: String, seconds: Double = 2) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !state.has(value), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return state.has(value)
    }

    @Test func aLockedLedgerSuspendsSettlementWithoutOccupyingTheExecutor() async throws {
        let root = ShareCallTests.folder("share-executor")
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = FedShareLedger(directoryURL: root)
        let otherLedger = FedShareLedger(directoryURL: root)
        let item = ShareCallTests.agentShare()
        let sender = ShareSender(
            root: root, ledger: ledger, directory: FedShareDirectory(directoryURL: root),
            session: { _, _ in [] })
        // No request: send proceeds straight to the locked hand-off transaction.
        let pending = try sender.record([item], caller: nil)
        let state = State()
        let release = DispatchSemaphore(value: 0)
        DispatchQueue(label: "share-test.lock-holder").async {
            defer { state.set("released") }
            do {
                try otherLedger.withLedgerLock { _ in
                    state.set("locked")
                    if release.wait(timeout: .now() + 5) == .timedOut { state.set("lock timed out") }
                }
            } catch { state.set("lock failed") }
        }
        defer { release.signal() }
        #expect(await wait(state, for: "locked"), "the second ledger never took the lock")
        let executor = OneLane()
        let sending = Task(executorPreference: executor) {
            state.set("started")
            let results = await sender.send(pending)
            state.set("settled")
            return results
        }
        #expect(await wait(state, for: "started"))
        // Pause briefly to give send time to reach settlement before scheduling
        // unrelated work on the same executor lane.
        try await Task.sleep(for: .milliseconds(100))
        let probe = Task(executorPreference: executor) { state.set("probe") }
        let progressed = await wait(state, for: "probe")
        #expect(progressed, "a ledger lock occupied the executor needed by unrelated async work")
        #expect(!state.has("settled"), "settlement returned before the ledger transaction finished")
        #expect(ShareInboxItem.loadAll(from: root).isEmpty, "an inbox file escaped the locked transaction")
        release.signal()
        #expect(await wait(state, for: "released"))
        #expect(await wait(state, for: "settled"))
        // Only await task values after observing completion, so a regression
        // cannot leave the test waiting forever on an unfinished task.
        if state.has("settled") { #expect(await sending.value == [item.id: .willSend]) }
        if state.has("probe") { await probe.value }
        #expect(!state.has("lock failed"))
        #expect(!state.has("lock timed out"))
        #expect(try ledger.entry(shareID: item.id)?.moved == true)
        #expect(ShareInboxItem.loadAll(from: root).map(\.id) == [item.id])
    }
}
