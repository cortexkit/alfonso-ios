import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// The relay-construction backoff: a FAILED dial is retried at most once per
/// window, but a SUCCESS must clear the recorded failure so a session that
/// connected and then dropped reconnects immediately. Each relay attempt mints
/// a single-use grant naming a relay pipe where the computer and the phone meet, so
/// retrying in a tight loop keeps abandoning a pipe the computer is on its way to. These tests exercise
/// the backoff decision that `FedManagementClient.readPeerMirror` checks before
/// it reads the mirror.
struct RelayBackoffTests {
    /// The production retry window. Asserted against literally so a duration
    /// change is caught here rather than silently weakening the backoff.
    private let window: UInt64 = 30_000_000_000
    /// A realistic non-zero monotonic base time. `RelayBackoff` uses 0 as its
    /// "no attempt yet" sentinel (DispatchTime uptime nanoseconds are never 0 in
    /// production), so the tests start the clock well clear of it.
    private let base: UInt64 = 1_000_000_000

    /// Runs one construction against the backoff: attempts the relay rung when the
    /// decision allows, stamps the attempt, and records the outcome. Returns
    /// whether the rung was attempted, so a test can COUNT attempts across a
    /// sequence rather than only inspecting the final error text — asserting "no
    /// error" would pass against the broken code, which skips the rung silently.
    private func runConstruction(
        _ backoff: inout FedManagementClient.RelayBackoff,
        now: UInt64,
        succeeds: Bool
    ) -> Bool {
        guard backoff.shouldAttempt(nowNanos: now, windowNanos: window) else { return false }
        backoff.recordAttempt(at: now)
        if succeeds {
            backoff.recordSuccess()
        } else {
            backoff.recordFailure("relay dial failed")
        }
        return true
    }

    /// The load-bearing case. A failure, then (once that failure's window ages
    /// out) a success, then a third construction still inside the window measured
    /// from the SUCCESS. The success supersedes the recorded failure, so the third
    /// construction attempts the relay rung instead of serving the stale reason.
    /// Against the defect — a success that left the failure recorded — the third
    /// construction is skipped and the final expectation fails.
    @Test func aSuccessSupersedesARecordedFailureInsideTheWindow() {
        var backoff = FedManagementClient.RelayBackoff()
        var attempts = 0

        // 1. A relay construction fails.
        if runConstruction(&backoff, now: base, succeeds: false) { attempts += 1 }
        #expect(attempts == 1, "the first construction attempts the relay rung")

        // 2. Once the failure's window ages out, a construction succeeds and
        //    clears the recorded failure.
        if runConstruction(&backoff, now: base + window + 1, succeeds: true) { attempts += 1 }
        #expect(attempts == 2, "a construction past the failure window attempts the rung")

        // 3. That session drops and the next call rebuilds, still inside the
        //    window measured from the success. It must NOT be skipped.
        if runConstruction(&backoff, now: base + window + 5, succeeds: false) { attempts += 1 }
        #expect(attempts == 3, "a construction after a success is not skipped inside the window")
    }

    /// The backoff the fix must NOT disable: two failures in a row inside the
    /// window skip the second, and the rung is attempted again only once the
    /// window ages out.
    @Test func aRecentFailureInsideTheWindowStillSkips() {
        var backoff = FedManagementClient.RelayBackoff()
        var attempts = 0

        if runConstruction(&backoff, now: base, succeeds: false) { attempts += 1 }
        if runConstruction(&backoff, now: base + 5, succeeds: false) { attempts += 1 }
        #expect(attempts == 1, "a second failure inside the window is skipped")

        if runConstruction(&backoff, now: base + window + 1, succeeds: false) { attempts += 1 }
        #expect(attempts == 2, "the rung is attempted again once the window ages out")
    }

    /// A failure recorded WITHOUT a stamped attempt (no WAN material: the pin or
    /// token guards fail before any attempt) must not start the window. Otherwise
    /// a config absence would suppress the rung on a later, fully-provisioned
    /// construction.
    @Test func aFailureWithoutAnAttemptDoesNotStartTheWindow() {
        var backoff = FedManagementClient.RelayBackoff()
        backoff.recordFailure("no device token — enroll first")
        #expect(backoff.shouldAttempt(nowNanos: base + 5, windowNanos: window),
                "a recorded failure with no stamped attempt must not suppress the rung")
    }

    /// A deliberate teardown (settings change, network hop) resets the window so
    /// the next construction attempts immediately, even right after a failure.
    @Test func aTeardownResetsTheWindow() {
        var backoff = FedManagementClient.RelayBackoff()
        _ = runConstruction(&backoff, now: base, succeeds: false)
        #expect(backoff.shouldAttempt(nowNanos: base + 5, windowNanos: window) == false,
                "a recent failure suppresses the rung before the teardown")
        backoff.reset()
        #expect(backoff.shouldAttempt(nowNanos: base + 5, windowNanos: window),
                "after a teardown the rung is attempted immediately")
    }
}


@MainActor struct RelayRetryWaitTests {
    enum Wake: CaseIterable, Sendable { case deadline, path, foreground }

    @Test func aSuppressedRendezvousOpenAlsoParksReads() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07", mirrorFails: true)
        await fixture.probe()
        await fixture.client.foregroundDidReturn()
        await fixture.probe()
        #expect(fixture.mirrorReads == 1, "the previous failed open still suppresses rendezvous")
        #expect(await fixture.client.dialWaitsForTesting == 2)

        let read = Task { await fixture.poll() }
        defer { read.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 1 })
        #expect(await fixture.client.dialWaitsForTesting == 2, "a suppressed mirror must not be re-probed on each read")
    }

    @Test func aDeferredRelayParksReadsAfterPacingOrDirectFallback() async throws {
        for paceDirect in [true, false] {
            let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
            await fixture.enterWaitWindow()
            await fixture.client.foregroundDidReturn()
            fixture.enablePublicRoute()
            if paceDirect { fixture.spendHandshakeBudget() }
            await fixture.probe()
            #expect(await fixture.client.lastDialPaced == paceDirect)
            #expect(fixture.connects == (paceDirect ? 1 : 2), "only the unpaced direct route should reach transport")

            let read = Task { await fixture.poll() }
            defer { read.cancel() }
            try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 1 })
            #expect(await fixture.client.dialWaitsForTesting == 2)
        }
    }

    @Test func readsAndPollsWaitForTheRelayRetry() async throws {
        for wake in Wake.allCases { try await checkWait(wake) }
    }

    private func checkWait(_ wake: Wake) async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
        await fixture.enterWaitWindow()

        let screen = Task { await fixture.probe() }
        let poll = Task { await fixture.poll() }
        defer { screen.cancel(); poll.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 2 })
        #expect(fixture.mirrorReads == 1, "the failed relay dial must pace the next read")

        screen.cancel()
        _ = await screen.value
        #expect(await fixture.client.relayRetryWaiterCountForTesting == 1)
        #expect(fixture.mirrorReads == 1, "cancelled callers must leave without dialing")

        switch wake {
        case .deadline:
            try #require(await WatchTestSupport.eventually { await fixture.sleeper.waiting })
            #expect(await fixture.sleeper.durations == [.seconds(30)])
            fixture.clock.advance(seconds: 30)
            await fixture.sleeper.release()
        case .path:
            await fixture.client.networkPathDidChange()
        case .foreground:
            await fixture.client.foregroundDidReturn()
        }
        try #require(await WatchTestSupport.eventually { fixture.mirrorReads == 2 })
        await poll.value
        #expect(await fixture.client.relayRetryWaiterCountForTesting == 0)
        #expect(fixture.grants == (wake == .foreground ? 1 : 2))
    }

    @Test func onlyReadsWaitAndOnlyForTheirOwnComputer() async throws {
        let vm = try RelayRetryFixture("Test VM", keyByte: "07")
        let home = try RelayRetryFixture("home-mac", keyByte: "08")
        await vm.enterWaitWindow()
        let blocked = Task { await vm.poll() }
        defer { blocked.cancel() }
        try #require(await WatchTestSupport.eventually { await vm.client.relayRetryWaiterCountForTesting == 1 })

        let homeRead = Task { await home.poll() }
        defer { homeRead.cancel() }
        try #require(await WatchTestSupport.eventually { home.mirrorReads == 1 })
        await homeRead.value
        #expect(home.grants == 1)
        #expect(vm.mirrorReads == 1)

        var finished = false
        let mutation = Task {
            _ = try? await vm.client.callTracked(method: FedOperation.consentAnswer.rawValue, params: [:])
            finished = true
        }
        defer { mutation.cancel() }
        try #require(await WatchTestSupport.eventually { finished })
        #expect(vm.mirrorReads == 2)
        #expect(await vm.client.relayRetryWaiterCountForTesting == 1)

        await vm.client.retryConnection()
        await blocked.value
        #expect(await vm.client.relayRetryWaiterCountForTesting == 0)
        #expect(vm.mirrorReads == 3, "one manual retry should dial just once")
        #expect(vm.grants == 1, "neither bypass may renew the relay grant")
    }

    @Test func cancellingTheLastQueuedReadAlsoCancelsItsRelayTimer() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
        await fixture.enterSuppressedWindow()
        let queuedRead = Task { await fixture.poll() }
        defer { queuedRead.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.sleeper.waiting })
        queuedRead.cancel()
        await queuedRead.value
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 0 })
        try #require(await WatchTestSupport.eventually { await !fixture.sleeper.waiting })
        await fixture.client.foregroundDidReturn()
        #expect(fixture.mirrorReads == 2)
    }

    @Test func aReadDoesNotJoinAMutationsSlowDial() async throws {
        let mirror = ReadTestSleeper()
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07", holdNextMirror: mirror)
        await fixture.enterWaitWindow()
        let mutation = Task { _ = try? await fixture.client.callTracked(method: FedOperation.roomsPost.rawValue, params: [:]) }
        defer { mutation.cancel(); Task { await mirror.release() } }
        try #require(await WatchTestSupport.eventually { await mirror.waiting })
        let read = Task { await fixture.probe() }
        defer { read.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 1 })
        read.cancel()
        await read.value
        #expect(await mirror.waiting, "cancelling the read must not wait for the mutation's dial")
        #expect(await fixture.client.relayRetryWaiterCountForTesting == 0)
        await mirror.release()
        await mutation.value
    }

    @Test func anInstalledSessionInvalidatesAnOlderPendingDeadline() async throws {
        let mirror = ReadTestSleeper()
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07", holdNextMirror: mirror)
        await fixture.enterWaitWindow()
        await fixture.client.foregroundDidReturn()
        let oldDial = Task { await fixture.probe() }
        defer { oldDial.cancel(); Task { await mirror.release() } }
        try #require(await WatchTestSupport.eventually { await mirror.waiting })

        let installed = try await SealedDispatchPeer().session()
        #expect(await fixture.client.installClientForTesting(installed))
        await installed.disconnect()
        await mirror.release()
        try #require(await WatchTestSupport.eventually { fixture.mirrorReads == 3 })
        await oldDial.value
        #expect(fixture.grants == 1)
    }

    @Test func homeTryAgainDialsEvenWithFleetAlreadyParked() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
        await fixture.enterSuppressedWindow()
        let home = HomeShellLiveCoordinator(client: fixture.client, fleetCache: nil)
        let poll = Task { await home.pollOnce() }
        defer { poll.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting >= 1 })
        home.retryNow()
        try #require(await WatchTestSupport.eventually { fixture.mirrorReads == 3 })
        #expect(await poll.value == false)
        #expect(fixture.grants == 1)
    }

    @Test func homeForegroundWakesAParkedFleetRead() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
        await fixture.enterWaitWindow()
        let home = HomeShellLiveCoordinator(client: fixture.client, fleetCache: nil)
        let poll = Task { await home.pollOnce() }
        defer { poll.cancel(); home.setSceneState(.background) }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting >= 1 })
        home.setSceneState(.foregroundInactive)
        try #require(await WatchTestSupport.eventually { fixture.mirrorReads == 2 })
        #expect(fixture.grants == 1)
    }

    @Test func aPlainQueryOutsideTheQueueVocabularyStillWaits() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
        await fixture.enterSuppressedWindow()
        let read = Task { _ = try? await fixture.client.call(method: "fixture.unclassified", params: [:]) }
        defer { read.cancel() }
        try #require(await WatchTestSupport.eventually { await fixture.client.relayRetryWaiterCountForTesting == 1 })
        #expect(fixture.mirrorReads == 2)
    }

    @Test func nonTrackedMutationEntryPointsDialWithoutWaiting() async throws {
        typealias Attempt = @MainActor (FedManagementClient) async -> Void
        let attempts: [(String, Attempt)] = [
            ("upload limit", { _ = try? await $0.uploadPayloadLimit() }),
            ("routed upload limit", { _ = try? await $0.uploadPayloadLimit(module: ModuleRoutedClient.sessionReaderModule) }),
            ("voice limit", { _ = try? await $0.voiceAppendPayloadLimit() }),
            ("read-back", { _ = try? await $0.settledOutcome(ofEffect: "fixture", method: FedOperation.roomsPost.rawValue, timeout: .seconds(1)) }),
            ("upload", { _ = try? await $0.uploadCall(method: FedOperation.uploadBegin.rawValue, params: [:], payload: nil) }),
            ("voice append", { _ = try? await $0.voiceAppend(params: [:], payload: Data([0])) }),
            ("voice append recovery", { _ = try? await $0.voiceCall(FedOperation.mediaUploadStatus.rawValue, params: [:]) }),
            ("attachment recovery", { _ = try? await $0.call(method: FedOperation.attachmentStatus.rawValue, params: [:]) }),
            ("plain mutation", { _ = try? await $0.call(method: FedOperation.roomsPost.rawValue, params: [:]) }),
            ("operator confirmation", { _ = try? await $0.authorize(action: .manageComputer,
                method: FedOperation.operatorFileStatus.rawValue, params: [:], scope: OperatorAuthorizationScope()) }),
        ]
        for (label, attempt) in attempts {
            let fixture = try RelayRetryFixture("Test VM", keyByte: "07")
            await fixture.enterSuppressedWindow()
            var finished = false
            let action = Task { await attempt(fixture.client); finished = true }
            defer { action.cancel() }
            #expect(await WatchTestSupport.eventually { finished }, "\(label) waited for the relay")
            #expect(fixture.mirrorReads == 3, "\(label) did not try one immediate dial")
            #expect(fixture.grants == 1, "\(label) tried another relay grant")
        }
    }

    /// Replays a phone that went to the background mid-dial on mobile data:
    /// the relay was minted, the app was frozen for three minutes during the
    /// handshake, and on thaw the transport reported its expired deadline.
    /// That timeout measured the suspension, so it must not start the relay
    /// backoff, and the next read dials and mints at once. The awake case is
    /// the control: the same failure without a suspension still parks reads.
    @Test func aRelayDialThatSpansASuspensionSetsNoBackoff() async throws {
        for suspended in [true, false] {
            let awake = ManualClock()
            let ticks = ReadTestSleeper()
            let handshake = ReadTestSleeper()
            let fixture = try RelayRetryFixture(
                "Test VM", keyByte: "0a", holdFirstConnect: handshake,
                awakeClock: AwakeWatch.Clock(nowNanos: { awake.now }, sleep: { try await ticks.sleep($0) }))
            let firstDial = Task { await fixture.probe() }
            try #require(await WatchTestSupport.eventually { await handshake.waiting })
            #expect(fixture.grants == 1)
            // Frozen for about three minutes: no tick runs while the test clock jumps 184 seconds.
            if suspended { awake.advance(seconds: 184) }
            await handshake.release()
            await firstDial.value

            let nextRead = Task { await fixture.probe() }
            defer { nextRead.cancel() }
            if suspended {
                let minted = await WatchTestSupport.eventually { fixture.grants == 2 }
                #expect(minted, "a dial cut off by a suspension started the relay backoff")
                // A parked read never finishes on its own, so wait only for one that dialled.
                if minted {
                    await nextRead.value
                    #expect(await fixture.client.relayRetryWaiterCountForTesting == 0)
                }
            } else {
                try #require(await WatchTestSupport.eventually {
                    await fixture.client.relayRetryWaiterCountForTesting == 1
                })
                #expect(fixture.grants == 1, "an awake relay failure must still start the backoff")
            }
        }
    }

    /// Replays the redial loop: during a relay backoff the share sheet's
    /// directory listener, the real one the app runs, reads its facts
    /// without starting a dial. Its read used to dial at once, and each
    /// dial's mirror read announced new facts, so it dialled again every few
    /// hundred milliseconds until the backoff ended.
    @Test func shareFactsNeverDialDuringARelayBackoff() async throws {
        let fixture = try RelayRetryFixture("Test VM", keyByte: "0b", lanRows: ["10.20.30.40:7841"])
        let id = fixture.computer.id
        PeerAddressCache().forget(peerPublicKeyHex: fixture.computer.peerPublicKeyHex)
        defer { PeerAddressCache().forget(peerPublicKeyHex: fixture.computer.peerPublicKeyHex) }
        await fixture.enterWaitWindow() // Also learns the LAN row, which announces new share facts.
        #expect(await fixture.client.dialWaitsForTesting == 1)

        let environment = AppEnvironment(
            managementClient: fixture.client, transportDescription: "share facts",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: LiveLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true),
            computerClients: [.init(computer: fixture.computer, client: fixture.client)])
        let publisher = ShareDirectoryPublisher(update: { _ in })
        environment.useShareDirectoryForTesting(publisher)
        environment.followShareFacts(of: environment.computerClients)
        defer { environment.followShareFacts(of: []) }

        try #require(await WatchTestSupport.eventually { publisher.published?[id]?.lan.isEmpty == false })
        #expect(fixture.mirrorReads == 1, "the share facts listener started a dial")
        #expect(await fixture.client.dialWaitsForTesting == 1)
        #expect(publisher.published?[id]?.payloadDeclarations == [])
    }
}

private struct RelayRetryFixture: Sendable {
    private final class Counts: Sendable {
        let mirror = Mutex(0)
        let grants = Mutex(0)
        let connects = Mutex(0)
        let publicRoute = Mutex(false)
    }

    let client: FedManagementClient
    let computer: PairedComputer
    private let counts: Counts
    let clock: ManualClock
    let sleeper: ReadTestSleeper
    private let handshakePacer: HandshakePacer
    private let key: String

    var mirrorReads: Int { counts.mirror.withLock { $0 } }
    var grants: Int { counts.grants.withLock { $0 } }
    var connects: Int { counts.connects.withLock { $0 } }

    init(_ name: String, keyByte: String, mirrorFails: Bool = false, holdNextMirror: ReadTestSleeper? = nil,
         lanRows: [String] = [], holdFirstConnect: ReadTestSleeper? = nil,
         awakeClock: AwakeWatch.Clock? = nil) throws {
        let counts = Counts()
        let clock = ManualClock()
        let sleeper = ReadTestSleeper()
        let key = String(repeating: keyByte, count: 32)
        let pacer = HandshakePacer(now: { clock.now })
        let computer = PairedComputer(peerPublicKeyHex: key, name: name)
        self.counts = counts
        self.clock = clock
        self.sleeper = sleeper
        self.handshakePacer = pacer
        self.key = key
        self.computer = computer
        client = try FedManagementClient(
            computer: computer,
            account: FedSettings(), handshakePacer: pacer, dialSeams: .init(
                learnedAddresses: { [] }, observedNetwork: { FedObservedNetworkSnapshot(subnets: []) },
                firstToAnswer: { addresses in counts.publicRoute.withLock { $0 } ? addresses.first : nil },
                connect: { profile, _ in
                    let attempt = counts.connects.withLock { count in count += 1; return count }
                    if attempt == 1 { try await holdFirstConnect?.sleep(.seconds(1)) }
                    throw FedFailure.allCandidatesFailed(profile.candidates.map { candidate in
                        CandidateFailure(candidateID: candidate.candidateID, stage: .carrierConnect,
                                         reason: .timedOut(.carrierConnect))
                    })
                }, browseLocalNetwork: { _ in [] }, pathIdentity: { "test-cellular" },
                mirrorCandidates: {
                    let attempt = counts.mirror.withLock { count in count += 1; return count }
                    if mirrorFails { throw ManagementCallError(message: "scripted rendezvous open failure") }
                    if attempt == 2 { try await holdNextMirror?.sleep(.seconds(1)) }
                    let lan = lanRows.map {
                        RdvCandidate(kind: .lan, provenance: .selfReported, addr: $0, generation: "1",
                                     observedAtMs: "1700000000000", expiresAtMs: "1700000600000")
                    }
                    return lan + (counts.publicRoute.withLock { $0 } ? [.publicRow("8.8.8.8:7841")] : [])
                },
                mintRelayGrant: { counts.grants.withLock { $0 += 1 }; return try WANDialHarness.relayCandidate() },
                relayBackoffNowNanos: { clock.now }, relayRetrySleep: { try await sleeper.sleep($0) },
                awakeClock: awakeClock))
    }

    func probe() async { _ = await client.isOperationAvailable(FedOperation.askGet.rawValue) }

    func poll() async {
        await ManagementReadPriority.withBackground {
            _ = try? await client.call(method: FedOperation.agentFleetIdentity.rawValue, params: [:])
        }
    }

    func enterWaitWindow() async {
        await probe() // The relay transport fails and starts the grant backoff.
        #expect(grants == 1)
        #expect(mirrorReads == 1)
    }

    func enterSuppressedWindow() async {
        await enterWaitWindow()
        await client.foregroundDidReturn()
        await probe()
        #expect(mirrorReads == 2)
        #expect(grants == 1)
    }

    func enablePublicRoute() { counts.publicRoute.withLock { $0 = true } }
    func spendHandshakeBudget() { for _ in 0..<12 { _ = handshakePacer.admit(handshakes: 1, macKey: key) } }
}

/// The backoff rules must be INVOKED, not merely correct.
///
/// `RelayBackoff` is pure and fully tested above, but every one of those tests
/// passes against a client that never calls it. The defect this file exists for
/// was exactly that shape: the state was right and the success case was never
/// recorded. Deleting `recordSuccess()`'s call site leaves the rules green.
///
/// The call sites live in a private method on an actor whose construction needs
/// the Keychain, device keys and a reachable peer, so no unit test can drive
/// them. This reads the source instead — the same approach as
/// NavigationRegistrationTests, and for the same reason: the rule lives
/// somewhere a test cannot go.
struct RelayBackoffCallSiteTests {

    /// A successful relay construction must record the success. Without this
    /// call the recorded failure outlives the failure it describes, and the next
    /// construction inside the window skips the only rung that works off WiFi.
    @Test func aSuccessfulConstructionRecordsTheSuccess() throws {
        let source = try clientSource()
        #expect(source.contains("relayBackoff.recordSuccess()"), """
            no call to recordSuccess() — a recorded failure would outlive the \
            failure it describes and suppress the relay rung for a full window
            """)
    }

    /// The guard must consult the backoff rather than reimplement it, and a
    /// teardown must reset it.
    @Test func theGuardAndTeardownUseTheBackoff() throws {
        let source = try clientSource()
        #expect(source.contains("relayBackoff.shouldAttempt("),
                "the relay guard must ask the backoff whether to attempt")
        #expect(source.contains("relayBackoff.recordAttempt("),
                "an attempt that passes the guard must stamp the window")
        #expect(source.contains("relayBackoff.reset()"),
                "a deliberate teardown must reset the backoff")
    }

    /// The scan must be reading the real file. A path that silently resolved to
    /// nothing would leave every check above passing over an empty string — the
    /// failure mode this whole file guards against, one level up.
    @Test func theScanReachesTheClientSource() throws {
        let source = try clientSource()
        #expect(source.count > 5_000, "expected the client source, read \(source.count) characters")
        #expect(source.contains("actor FedManagementClient"))
        #expect(source.contains("private func readPeerMirror"))
    }

    private func clientSource() throws -> String {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift")
        return try String(contentsOf: path, encoding: .utf8)
    }
}
