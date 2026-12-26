import Foundation
import Network
import SubcFed
import SubcFedTestSupport
import Synchronization
import Testing
@testable import Alfonso

struct GeminiCallGateTests {
    enum CatalogChange: CaseIterable, Sendable {
        case removedReport, restoredReport, identical
    }

    @Test(arguments: CatalogChange.allCases, [FedOperation.realtimeToken, .realtimeToolCall])
    func queuedWorkKeepsItsStampBeforeTheAppRevalidates(change: CatalogChange, method: FedOperation) async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        let submissions = Mutex(0)
        let vetoes = Mutex(0)
        let failure = try await GeminiTrackedPreparation.$submissionForTesting.withValue({
            client, target, method, params, stamp, check in
            submissions.withLock { $0 += 1 }
            #expect(stamp == proof.stamp)
            if change != .identical { try await fixture.publish(generation: 2, catalog: .missingReport) }
            if change != .removedReport {
                try await fixture.publish(generation: change == .identical ? 2 : 3, catalog: .full)
            }
            // The call owner hasn't processed any catalog notifications. The app
            // predicate would still allow this write if the SDK used it first.
            #expect(check?() == true)
            return try await GeminiTrackedPreparation.submitToSDK(client, target, method, params, stamp, {
                vetoes.withLock { $0 += 1 }
                return check?() == true
            })
        }) {
            try await trackedFailure { try await fixture.call(method, proof: proof, gate: gate) }
        }
        #expect(failure.underlying.provedNotSent)
        #expect(failure.underlying.unwrappingUndispatched is FedCatalogChanged)
        #expect(failure.effect == nil)
        #expect(submissions.withLock { $0 } == 1)
        #expect(vetoes.withLock { $0 } == 0)
        #expect(await fixture.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)

        if change == .removedReport {
            #expect(await fixture.client.proveGeminiCatalog() == nil)
            try await fixture.publish(generation: 3, catalog: .full)
        }
        let fresh = try #require(await fixture.client.proveGeminiCatalog())
        #expect(fresh.serial == proof.serial)
        #expect(fresh.stamp != proof.stamp)
        #expect(gate.updateProof(fresh, installedSerial: fresh.serial))
        #expect(!gate.updateProof(fresh, installedSerial: fresh.serial))
        let reply = try await fixture.call(.realtimeCallReport, proof: fresh, gate: gate)
        #expect(try GeminiCallWire.reportAck(reply.body, expectedSeq: 1) == 1)
        #expect(await fixture.peer.requests.map(\.method) == [FedOperation.realtimeCallReport.rawValue])
        await fixture.client.disconnect()
    }

    @Test(arguments: [GeminiGateFixture.Catalog.missingReport, .confirmationRequired, .misclassifiedToken])
    func noPartialProof(catalog: GeminiGateFixture.Catalog) async throws {
        let fixture = try await GeminiGateFixture.connected(catalog: catalog)
        #expect(await fixture.client.proveGeminiCatalog() == nil)
        let serial = try #require(fixture.client.presenceSessionSerial())
        // A recheck of the method itself rejects a query advertised as a mutation.
        if catalog == .misclassifiedToken {
            let snapshot = try await fixture.session.appliedCatalog()
            let failure = try await trackedFailure {
                try await fixture.client.callTracked(method: FedOperation.realtimeToken.rawValue,
                    installedSerial: serial, requireCatalog: snapshot.stamp, dispatchAllowed: { true }) {
                        Issue.record("params built for a misclassified token")
                        return [:]
                    }
            }
            #expect(failure.underlying.provedNotSent)
            #expect(failure.effect == nil)
        }
        #expect(await fixture.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)
        await fixture.client.disconnect()
    }

    @Test func preparationSuspensionCannotMoveToolToTheReplacementSession() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let replacement = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        let check = gate.dispatchCheck(for: proof, on: fixture.client)
        await fixture.client.setBeforeTrackedSendForTesting { old in
            await old.disconnect()
            #expect(await fixture.client.installClientForTesting(replacement.session))
        }
        let failure = try await trackedFailure {
            try await fixture.client.callTracked(method: FedOperation.realtimeToolCall.rawValue,
                installedSerial: proof.serial, requireCatalog: proof.stamp, dispatchAllowed: check) {
                    Issue.record("params built after installed session changed")
                    return [:]
                }
        }
        #expect(failure.underlying.provedNotSent)
        #expect(fixture.client.computerID == replacement.client.computerID)
        let fresh = try #require(await fixture.client.proveGeminiCatalog())
        #expect(fresh.serial != proof.serial)
        #expect(!gate.updateProof(proof, installedSerial: fresh.serial))
        #expect(!check())
        #expect(await fixture.peer.requests.isEmpty)
        #expect(await replacement.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)
        await fixture.client.disconnect()
        await replacement.client.disconnect()
    }

    @Test func anInstalledReportRequiringConfirmationIsNotSent() async throws {
        let fixture = try await GeminiGateFixture.connected(catalog: .reportConfirmationRequired)
        let method = FedOperation.realtimeCallReport.rawValue
        let serial = try #require(fixture.client.presenceSessionSerial())
        let snapshot = try await fixture.session.appliedCatalog()
        let entry = try snapshot.lookupOperation(moduleID: VoiceWire.mediaModule, method: method)
        try #require(entry.confirm)

        // Use the current stamp directly so proof rejection does not short-circuit the dispatch check.
        let failure = try await trackedFailure {
            try await fixture.client.callTracked(method: method, installedSerial: serial,
                requireCatalog: snapshot.stamp, dispatchAllowed: { true }) {
                    Issue.record("Built report params before enforcing confirmation")
                    throw ManagementDispatchVeto()
                }
        }
        #expect(failure.underlying.unwrappingUndispatched as? OperatorAuthorizationError == .required)
        #expect(failure.underlying.provedNotSent)
        #expect(failure.effect == nil)
        #expect(await fixture.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)
        await fixture.client.disconnect()
    }

    @Test func lastParamsBuildIsAfterPreparationAndTheQueryIsNotTrackedAsAMutation() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        let now = Mutex<UInt64>(0)
        await fixture.client.setBeforeTrackedSendForTesting { _ in now.withLock { $0 = 5_321 } }
        let reply = try await fixture.client.callTracked(method: FedOperation.realtimeToolCall.rawValue,
            installedSerial: proof.serial, requireCatalog: proof.stamp,
            dispatchAllowed: gate.dispatchCheck(for: proof, on: fixture.client)) {
                try GeminiCallWire.toolCallParams(callID: "test-call", toolCallID: "tool-1", name: "ask",
                                                  arguments: FedJSONObject([:]), elapsedMs: now.withLock { $0 })
            }
        #expect(reply.effect != nil)
        let tool = try #require(await fixture.peer.requests.first)
        #expect(tool.params["elapsed_ms"] == .integer(5_321))
        #expect(tool.params.keys.count == 5)
        #expect(try await fixture.call(.realtimeToken, proof: proof, gate: gate).effect == nil)
        #expect(try await fixture.call(.realtimeToken, proof: proof, gate: gate).effect == nil)
        #expect(await fixture.client.proveGeminiCatalog() == proof)
        #expect(await fixture.peer.requests.map(\.method) == ["realtime.tool_call", "realtime.token", "realtime.token"])
        #expect(fixture.dials.count == 0)
        await fixture.client.disconnect()
    }

    @Test func changeDuringPreparationDoesNotBuildParamsOrUseTheNewStamp() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        await fixture.client.setBeforeTrackedSendForTesting { _ in
            do { try await fixture.publish(generation: 2, catalog: .missingReport) }
            catch { Issue.record(error) }
        }
        let failure = try await trackedFailure {
            try await fixture.client.callTracked(method: FedOperation.realtimeToken.rawValue,
                installedSerial: proof.serial, requireCatalog: proof.stamp, dispatchAllowed: { true }) {
                    Issue.record("params built with stale preparation")
                    return [:]
                }
        }
        #expect(failure.underlying.provedNotSent)
        #expect(failure.effect == nil)
        #expect(await fixture.client.proveGeminiCatalog() == nil)
        #expect(await fixture.peer.requests.isEmpty)

        // An existing caller doesn't carry the Gemini proof. It can still use
        // an operation the computer retains, even when Gemini can't start.
        await fixture.client.setBeforeTrackedSendForTesting { _ in }
        let reply = try await fixture.client.callTracked(method: FedOperation.realtimeToolCall.rawValue,
                                                         params: ["call_id": "ordinary"])
        #expect(reply.effect != nil)
        #expect(await fixture.peer.requests.map(\.method) == ["realtime.tool_call"])
        await fixture.client.disconnect()
    }

    @Test func catalogChangeDoesNotRewriteAnAlreadyTransmittedMutation() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        await fixture.peer.setBeforeReply { try await fixture.publish(generation: 2, catalog: .missingReport) }
        let reply = try await fixture.call(.realtimeToolCall, proof: proof, gate: gate)
        #expect(reply.effect != nil)
        #expect(try GeminiCallWire.toolResult(reply.body).text == "Synthetic result")
        #expect(await fixture.client.proveGeminiCatalog() == nil)
        #expect(await fixture.peer.requests.map(\.method) == ["realtime.tool_call"])
        await fixture.client.disconnect()
    }

    enum Revocation: CaseIterable, Sendable { case hangUp, deadline, pairing, account }

    @Test(arguments: Revocation.allCases)
    func lateMutationVetoDoesNotDependOnTheOwnersObservation(revocation: Revocation) async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        let key = try #require(fixture.client.computerID)
        let failure = try await GeminiTrackedPreparation.$submissionForTesting.withValue({
            client, target, method, params, stamp, check in
            #expect(check?() == true)
            switch revocation {
            case .hangUp: gate.close()
            case .deadline: gate.updateDeadline(.now)
            case .pairing:
                try fixture.store.retain(only: [])
                let newLifetime = fixture.store.pairingLifetime(forComputer: key)
                #expect(newLifetime.generation != proof.pairingGeneration)
                #expect(newLifetime.isCurrent)
                #expect(!fixture.client.isCurrentPairingGeneration(proof.pairingGeneration))
            case .account:
                let deletion = fixture.client.accountDeletionGate
                deletion.reportDeleted(accountID: nil, generation: try deletion.activeGeneration())
            }
            return try await GeminiTrackedPreparation.submitToSDK(client, target, method, params, stamp, check)
        }) {
            try await trackedFailure { try await fixture.call(.realtimeToolCall, proof: proof, gate: gate) }
        }
        #expect(failure.underlying.provedNotSent)
        #expect(failure.underlying.unwrappingUndispatched is ManagementDispatchVeto)
        #expect(await fixture.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)
        if revocation == .hangUp {
            let effect = try #require(failure.effect)
            let settled = await fixture.client.installedSettledMutation(effect: effect,
                method: FedOperation.realtimeToolCall.rawValue, timeout: .seconds(1), installedSerial: proof.serial)
            guard case .notSent = settled else { Issue.record("a first-write veto must settle not sent"); return }
        }
        await fixture.client.disconnect()
    }

    @Test func retainedMalformedReplyIsIndeterminateAndDoesNotDial() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        await fixture.peer.setReply(Data(#"{"result":{"status":"ended","call_id":"test-call"},"surplus":true}"#.utf8))
        let failure = try await trackedFailure { try await fixture.call(.realtimeCallEnded, proof: proof, gate: gate) }
        #expect(!failure.underlying.provedNotSent)
        #expect((failure.underlying as? ManagementCallError)?.malformedReply == true)
        let effect = try #require(failure.effect)
        let settled = await fixture.client.installedSettledMutation(effect: effect,
            method: FedOperation.realtimeCallEnded.rawValue, timeout: .seconds(1), installedSerial: proof.serial)
        guard case .indeterminate(let error) = settled else { Issue.record("expected retained malformed reply"); return }
        #expect((error as? ManagementCallError)?.malformedReply == true)
        #expect(fixture.dials.count == 0)
        #expect(await fixture.peer.requests.map(\.method) == ["realtime.call_ended"])
        await fixture.client.disconnect()
    }

    @Test func lostToolReplyCannotDialToReadBackTheEffect() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        await fixture.peer.loseNextReply()
        // SubcFed holds a possibly delivered mutation whose reply was lost
        // until one session replacement recovers it, within a bound timed on
        // the session's clock; the call fails only once that bound passes.
        let failure = try await fixture.runningTheRecoveryClock {
            try await trackedFailure { try await fixture.call(.realtimeToolCall, proof: proof, gate: gate) }
        }
        #expect(!failure.underlying.provedNotSent)
        let effect = try #require(failure.effect)
        let settled = await fixture.client.installedSettledMutation(effect: effect,
            method: FedOperation.realtimeToolCall.rawValue, timeout: .seconds(1), installedSerial: proof.serial)
        guard case .unknown = settled else { Issue.record("a closed session cannot read back"); return }
        #expect(fixture.dials.count == 0)
        #expect(await fixture.peer.requests.map(\.method) == ["realtime.tool_call"])
        await fixture.client.disconnect()
    }

    @Test func replacesProofBeforeReadingAReportEffectOnAnIndependentlyInstalledSession() async throws {
        let effects = FedMemoryStateStore()
        let fixture = try await GeminiGateFixture.connected(effects: effects)
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        let sent = try await fixture.call(.realtimeCallReport, proof: proof, gate: gate)
        let effect = try #require(sent.effect)

        let replacement = try await GeminiGateFixture.connected(effects: effects)
        try #require(await fixture.client.installClientForTesting(replacement.session))
        let wrongSerial = await fixture.client.installedSettledMutation(effect: effect,
            method: FedOperation.realtimeCallReport.rawValue, timeout: .seconds(1), installedSerial: proof.serial)
        guard case .unknown = wrongSerial else { Issue.record("a stale serial cannot read back"); return }
        let fresh = try #require(await fixture.client.proveGeminiCatalog())
        let settled = await fixture.client.installedSettledMutation(effect: effect,
            method: FedOperation.realtimeCallReport.rawValue, timeout: .seconds(1), installedSerial: fresh.serial)
        guard case let .reply(body) = settled else { Issue.record("expected retained response"); return }
        #expect(try GeminiCallWire.reportAck(body, expectedSeq: 1) == 1)
        #expect(await replacement.peer.requests.isEmpty)
        #expect(fixture.dials.count == 0)
        await fixture.session.disconnect()
        await fixture.client.disconnect()
        await replacement.client.disconnect()
    }

    @Test func staleWatchOpenIsCancelledInsteadOfBeingPublished() async throws {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let gate = fixture.gate(proof)
        await fixture.peer.setBeforeReply { try await fixture.publish(generation: 2, catalog: .full) }
        let params = try GeminiCallWire.watchParams(callID: "test-call")
        do {
            let watch = try await fixture.client.openGeminiWatch(params: params, installedSerial: proof.serial,
                requireCatalog: proof.stamp, dispatchAllowed: gate.dispatchCheck(for: proof, on: fixture.client))
            await watch.cancel()
            Issue.record("published a watch opened under a stale catalog")
        } catch let end as ManagementWatchEnd {
            #expect(end.reason == ManagementWatchEnd.sessionLost)
        }
        #expect(await fixture.peer.watchOpens == 1)
        // Local cancellation returns before the transport necessarily writes the unsubscribe.
        try await readTestProgress("The stale watch was never unsubscribed") { await fixture.peer.watchCancels > 0 }
        #expect(await fixture.peer.watchCancels == 1)
        #expect(fixture.dials.count == 0)
        await fixture.client.disconnect()
    }

    /// A computer without Gemini's own operations can carry a GPT-Live call
    /// and no Gemini one.
    @Test func gptLiveProvesOnlyTheOperationsItUses() async throws {
        let fixture = try await GeminiGateFixture.connected(catalog: .gptLiveOnly)
        #expect(await fixture.client.proveGeminiCatalog() == nil)
        let proof = try #require(await fixture.client.proveGPTLiveCatalog(for: .start))
        #expect(await fixture.client.proveGPTLiveCatalog(for: .end) == proof)
        let gate = fixture.gate(proof)
        let params = RealtimeWire.callParams(callID: "test-call")
        await #expect(throws: ManagementWatchEnd.self) {
            _ = try await fixture.client.openGeminiWatch(
                params: params, installedSerial: proof.serial, requireCatalog: proof.stamp,
                dispatchAllowed: gate.dispatchCheck(for: proof, on: fixture.client))
        }
        #expect(await fixture.peer.watchOpens == 0)
        let watch = try await fixture.client.openGPTLiveWatch(
            params: params, installedSerial: proof.serial, requireCatalog: proof.stamp,
            dispatchAllowed: gate.dispatchCheck(for: proof, on: fixture.client))
        #expect(await fixture.peer.watchOpens == 1)
        await watch.cancel()
        _ = try await fixture.call(.realtimeCallEnded, proof: proof, gate: gate)
        #expect(await fixture.peer.requests.map(\.method) == [FedOperation.realtimeCallEnded.rawValue])

        // The proof stands only for the catalog it was made from.
        try await fixture.publish(generation: 2, catalog: .gptLiveOnly)
        let stale = try await trackedFailure { try await fixture.call(.realtimeCallEnded, proof: proof, gate: gate) }
        #expect(stale.underlying.provedNotSent)
        #expect(await fixture.peer.requests.count == 1)
        await fixture.client.disconnect()
    }

    @Test func endingAGPTLiveCallNeedsOnlyItsEndOperation() async throws {
        let fixture = try await GeminiGateFixture.connected(catalog: .gptLiveEndOnly)
        #expect(await fixture.client.proveGPTLiveCatalog(for: .start) == nil)
        let proof = try #require(await fixture.client.proveGPTLiveCatalog(for: .end))
        let gate = fixture.gate(proof)
        let token = try await trackedFailure { try await fixture.call(.realtimeToken, proof: proof, gate: gate) }
        #expect(token.underlying.provedNotSent)
        _ = try await fixture.call(.realtimeCallEnded, proof: proof, gate: gate)
        #expect(await fixture.peer.requests.map(\.method) == [FedOperation.realtimeCallEnded.rawValue])
        await fixture.client.disconnect()

        let endless = try await GeminiGateFixture.connected(catalog: .gptLiveWithoutEnd)
        #expect(await endless.client.proveGPTLiveCatalog(for: .start) == nil)
        #expect(await endless.client.proveGPTLiveCatalog(for: .end) == nil)
        await endless.client.disconnect()
    }

    @Test func productionCarriesGPTLiveOnThePairedClientWithoutStartingACall() async throws {
        let fixture = try await GeminiGateFixture.connected()
        #expect(GPTLiveCallCapabilityFactory.production(for: fixture.client) as? FedManagementClient === fixture.client)
        #expect(await fixture.peer.requests.isEmpty)
        await fixture.client.disconnect()
    }

    @Test func productionFactoryUsesThePairedClientWithoutStartingACall() async throws {
        let fixture = try await GeminiGateFixture.connected()
        #expect(GeminiCallCapabilityFactory.production(for: fixture.client) as? FedManagementClient === fixture.client)
        #expect(await fixture.client.proveGeminiCatalog() != nil)
        #expect(await fixture.peer.requests.isEmpty)
        await fixture.client.disconnect()
    }

    @Test func pairingInvalidationIsOneShotAndDoesNotAffectOtherComputers() async throws {
        let store = PushSenderKeyStore(service: "gemini-lifetime-\(UUID())", accessGroup: nil)
        let first = store.pairingLifetime(forComputer: "07")
        let other = store.pairingLifetime(forComputer: "08")
        let observation = first.invalidations()
        let cancelled = first.invalidations()
        let observer = Task {
            var iterator = cancelled.makeAsyncIterator()
            return await iterator.next() != nil
        }
        observer.cancel()
        #expect(await !observer.value)

        try store.retain(only: ["08"])
        #expect(!first.isCurrent)
        #expect(other.isCurrent)
        #expect(store.pairingGeneration(forComputer: "08") == other.generation)
        #expect(!store.isCurrentPairingGeneration(first.generation, forComputer: "07"))
        var earlier = observation.makeAsyncIterator()
        var later = first.invalidations().makeAsyncIterator()
        #expect(await earlier.next() != nil)
        #expect(await earlier.next() == nil)
        #expect(await later.next() != nil)
        #expect(await later.next() == nil)

        let new = store.pairingLifetime(forComputer: "07")
        #expect(new.generation != first.generation)
        #expect(new.isCurrent && !first.isCurrent)
        try store.retain(only: [])
    }
}

private func trackedFailure(_ body: () async throws -> ManagementTrackedReply) async throws -> ManagementTrackedCallError {
    do { _ = try await body() }
    catch let failure as ManagementTrackedCallError { return failure }
    Issue.record("expected a tracked failure")
    throw ManagementDispatchVeto()
}

/// A synthetic connected SDK provides real opaque catalog stamps to call tests.
/// It uses a byte loopback and in-memory keys and effects, never an external peer.
struct GeminiGateFixture: Sendable {
    enum Catalog: Sendable {
        case full, missingReport, confirmationRequired, reportConfirmationRequired, misclassifiedToken
        /// Only what a GPT-Live call uses, only what ends one, and all but
        /// the end.
        case gptLiveOnly, gptLiveEndOnly, gptLiveWithoutEnd

        var operations: [[String: any Sendable]] {
            let token: [String: any Sendable] = ["name": "realtime.token", "kind": "query"]
            let watch: [String: any Sendable] = ["name": "realtime.watch", "kind": "query", "delivery": "watch"]
            let end: [String: any Sendable] = ["name": "realtime.call_ended", "kind": "mutate"]
            switch self {
            case .gptLiveOnly: return [token, watch, end]
            case .gptLiveEndOnly: return [end]
            case .gptLiveWithoutEnd: return [token, watch]
            default: break
            }
            let tokenKind = self == .misclassifiedToken ? "mutate" : "query"
            var tool: [String: any Sendable] = ["name": "realtime.tool_call", "kind": "mutate"]
            // SubcFed accepts `confirm` only as `true`: an entry carrying any
            // other value, `false` included, is dropped from the catalog. So the
            // mark is added only when confirmation is required, as a computer
            // sends it.
            if self == .confirmationRequired { tool["confirm"] = true }
            var entries: [[String: any Sendable]] = [
                ["name": "realtime.token", "kind": tokenKind],
                ["name": "realtime.watch", "kind": "query", "delivery": "watch"],
                ["name": "realtime.call_started", "kind": "mutate"],
                ["name": "realtime.call_ended", "kind": "mutate"],
                tool,
            ]
            if self != .missingReport {
                var report: [String: any Sendable] = ["name": "realtime.call_report", "kind": "mutate"]
                if self == .reportConfirmationRequired { report["confirm"] = true }
                entries.append(report)
            }
            return entries
        }
    }

    final class DialCounter: Sendable {
        private let value = Mutex(0)
        var count: Int { value.withLock { $0 } }
        func record() { value.withLock { $0 += 1 } }
    }

    private final class Finished: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    struct StillWaiting: Error {}

    let client: FedManagementClient
    let session: SubcFedClient
    let peer: GeminiGatePeer
    let store: PushSenderKeyStore
    let dials: DialCounter
    /// The session's clock. It moves only when a test moves it.
    let clock: FedFakeClock

    static func connected(catalog: Catalog = .full, effects: FedMemoryStateStore = FedMemoryStateStore()) async throws -> Self {
        let peer = GeminiGatePeer(catalog: catalog)
        let key = Data(repeating: 7, count: 32)
        let profile = try FedPeerProfile(
            peerIdentity: "gemini-gate-test", responderStaticPublicKey: key,
            enrollmentClass: .human, isVerified: true, dialOwnership: .localOriginOnly,
            candidates: [.lanDirect(try FedLANDirectCandidate(candidateID: "test", host: "192.168.1.10", port: 7700))])
        let network = FedObservedNetworkSnapshot(subnets: [
            try FedObservedPrivateSubnet(ipv4: IPv4Address("192.168.1.0")!, prefixLength: 24),
        ])
        let clock = FedFakeClock()
        let session = SubcFedClient(
            profile: profile, keyStore: try FedMemoryPrivateKeyStore(noisePrivateKey: Data(repeating: 1, count: 32)),
            stateStore: effects, observedNetwork: { network }, clock: clock,
            dialFactory: GeminiGateDialFactory(peer: peer))
        try await session.connect()
        var updates = await session.catalogUpdates().makeAsyncIterator()
        try #require(await updates.next()?.generation == 1)

        let namespace = "gemini-gate-test-\(UUID())"
        let store = PushSenderKeyStore(service: namespace, accessGroup: nil)
        let defaults = try #require(UserDefaults(suiteName: namespace))
        let link = PhoneLink(stateStoreNamespace: namespace, deletionGate: AccountDeletionGate(defaults: defaults))
        let dials = DialCounter()
        let client = try PushSenderKeyStore.$injected.withValue(store) {
            try FedManagementClient(
                computer: PairedComputer(peerPublicKeyHex: HexEncoding.encode(key), name: "Gate test"),
                account: FedSettings(), dialOverride: {
                    dials.record()
                    throw FedFailure.disconnected
                }, link: link)
        }
        try #require(await client.installClientForTesting(session))
        return Self(client: client, session: session, peer: peer, store: store, dials: dials, clock: clock)
    }

    /// Runs `work`, moving the session's clock forward a minute at a time
    /// while SubcFed is recovering a mutation whose reply was lost, so that
    /// recovery's bound, timed on this clock, can pass. The clock stays still
    /// otherwise: moving it earlier would end the live session on its stale
    /// timeout before the call is written. If `work` is still running after
    /// `seconds` of real time, the test fails and stops waiting for it
    /// instead of hanging.
    func runningTheRecoveryClock<T: Sendable>(seconds: Int = 10,
                                              _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let finished = Finished()
        let task = Task {
            defer { finished.set() }
            return try await work()
        }
        let giveUp = ContinuousClock.now + .seconds(seconds)
        while !finished.isSet {
            guard ContinuousClock.now < giveUp else {
                task.cancel()
                Issue.record("still waiting after \(seconds) seconds")
                throw StillWaiting()
            }
            if await session.recovery != nil { clock.advance(byMilliseconds: 60_000) }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try await task.value
    }

    func publish(generation: UInt64, catalog: Catalog) async throws {
        var updates = await session.catalogUpdates().makeAsyncIterator()
        _ = await updates.next()
        try await peer.publish(generation: generation, catalog: catalog)
        try #require(await updates.next()?.generation == generation)
    }

    func gate(_ proof: GeminiCatalogProof) -> GeminiGateState {
        let gate = GeminiGateState(pairingLifetime: client.pairingLifetime, deadline: .now + .seconds(60))
        gate.updateProof(proof, installedSerial: client.presenceSessionSerial())
        return gate
    }

    func call(_ operation: FedOperation, proof: GeminiCatalogProof, gate: GeminiGateState) async throws -> ManagementTrackedReply {
        try await client.callTracked(method: operation.rawValue, installedSerial: proof.serial,
            requireCatalog: proof.stamp, dispatchAllowed: gate.dispatchCheck(for: proof, on: client)) {
                switch operation {
                case .realtimeToken:
                    try GeminiCallWire.tokenParams(agentID: "test-agent", callID: "test-call", decisionID: "test-decision",
                                                   model: "gemini-live-1")
                case .realtimeToolCall:
                    try GeminiCallWire.toolCallParams(callID: "test-call", toolCallID: "test-tool", name: "ask",
                                                      arguments: FedJSONObject([:]), elapsedMs: 1)
                case .realtimeCallReport:
                    try GeminiCallWire.callReportParams(callID: "test-call", report: .init(seq: 1, usage: [], transcript: [], said: ["test-say"]))
                default:
                    try GeminiCallWire.callEndedParams(callID: "test-call")
                }
            }
    }
}

actor GeminiGatePeer: FedSessionByteTransport {
    struct Request: Sendable {
        let method: String
        let params: FedJSONObject
    }

    private let wire = FedLoopbackByteTransport()
    private let features: Set<String> = ["mgmt-v1", "effects-v1", "subscribe-v1"]
    private let catalog: GeminiGateFixture.Catalog
    private var helloAnswered = false
    private var beforeReply: (@Sendable () async throws -> Void)?
    private var replyOverride: Data?
    private var disconnectOnCall = false
    private(set) var requests: [Request] = []
    private(set) var watchOpens = 0
    private(set) var watchCancels = 0

    init(catalog: GeminiGateFixture.Catalog) { self.catalog = catalog }

    func setBeforeReply(_ work: @escaping @Sendable () async throws -> Void) { beforeReply = work }
    func setReply(_ body: Data) { replyOverride = body }
    func loseNextReply() { disconnectOnCall = true }

    func receive() async throws -> Data { try await wire.receive() }
    func close() async { await wire.close() }

    func publish(generation: UInt64, catalog: GeminiGateFixture.Catalog) async throws {
        let frame = FedFrame(type: "catalog", fields: ["generation": .integer(generation)], body:
            try JSONSerialization.data(withJSONObject: ["modules": [
                ["module_id": "colliculus", "management": ["operations": catalog.operations]],
            ]]))
        try await enqueue(frame)
    }

    private func enqueue(_ frame: FedFrame, negotiated: Bool = true) async throws {
        await wire.enqueueInbound(try FedFrameCodec.encode(frame, negotiationComplete: negotiated, negotiatedFeatures: features))
    }

    func send(_ bytes: Data) async throws {
        try await wire.send(bytes)
        let frame = try FedFrameCodec.decode(bytes, negotiationComplete: helloAnswered, negotiatedFeatures: features)
        switch frame.header["type"] {
        case .string("hello"):
            helloAnswered = true
            let hello = FedHelloCodec.buildLocalHello(
                policy: try FedHelloPolicy(features: features.sorted()),
                incarnation: "00000000-0000-4000-8000-0000000000aa",
                ledgerEpoch: "00000000-0000-4000-8000-0000000000bb",
                connectionAttemptID: String(repeating: "f", count: 32))
            var fields = hello.header.dictionary
            fields["max_subscriptions"] = .integer(16)
            try await enqueue(FedFrame(header: FedJSONObject(fields)), negotiated: false)
        case .string("catalog"):
            try await publish(generation: 1, catalog: catalog)
        case .string("call"):
            let body = try FedJSONObject(jsonData: frame.body)
            guard case let .string(method)? = body["method"], case let .object(params)? = body["params"] else {
                throw CallsStrictReply.malformed
            }
            requests.append(Request(method: method, params: params))
            if disconnectOnCall { await wire.close(); return }
            let effect = try #require(frame.header["effect"])
            let standardReply = switch method {
            case "realtime.call_report": #"{"result":{"acked_seq":1}}"#
            case "realtime.tool_call": #"{"result":{"result":"Synthetic result","is_error":false}}"#
            default: #"{"result":{"status":"ended"}}"#
            }
            try await respondAfterHook(FedFrame(type: "call_frame", fields: [
                "effect": effect, "k": .string("response"), "binary": .boolean(false), "last": .boolean(true),
            ], body: replyOverride ?? Data(standardReply.utf8)))
        case .string("subscribe"):
            watchOpens += 1
            let id = try #require(frame.header["id"])
            try await respondAfterHook(FedFrame(type: "open", fields: ["id": id]))
        case .string("unsubscribe"):
            watchCancels += 1
            let id = try #require(frame.header["id"])
            try await enqueue(FedFrame(type: "end", fields: ["id": id, "reason": .string("unsubscribed")]))
        default:
            break
        }
    }

    private func respondAfterHook(_ reply: FedFrame) async throws {
        let hook = beforeReply
        beforeReply = nil
        try await hook?()
        try await enqueue(reply)
    }
}

private struct GeminiGateDialFactory: FedCandidateDialFactory {
    let peer: GeminiGatePeer

    func dial(candidate: FedPeerCandidate, context: FedDialAttemptContext) async throws -> FedDialedSession {
        let transport = try await GreetedTransport(to: peer)
        let engine = FedSessionEngine(deps: .init(
            transport: transport, store: context.stateStore, clock: context.clock,
            localPublicKey: context.localPublicKey, responderStaticPublicKey: context.responderStaticPublicKey,
            helloPolicy: context.helloPolicy, connectionAttemptID: context.attemptID))
        return FedDialedSession(engine: engine, transport: transport)
    }
}
