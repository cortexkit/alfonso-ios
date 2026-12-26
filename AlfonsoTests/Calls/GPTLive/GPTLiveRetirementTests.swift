import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

/// Runs `work` on another thread while the main thread does nothing but wait.
/// False if it did not finish, which is what work that needs the main thread
/// would do.
@MainActor
func finishesWhileTheMainThreadWaits(_ work: @escaping @Sendable () -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        work()
        done.signal()
    }
    return done.wait(timeout: .now() + 10) == .success
}

private final class EventLog: Sendable {
    private let entries = Synchronization.Mutex<[String]>([])
    var all: [String] { entries.withLock { $0 } }
    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
}

/// Each way the pairing or account a call started under can end.
enum CallAuthorityEnding: CaseIterable, Sendable {
    case pairingRemoved, accountDeleted, signedOut

    @MainActor
    func work(on rig: GPTLiveRig) throws -> @Sendable () -> Void {
        let store = rig.harness.fixture.store
        let gate = rig.harness.fixture.client.accountDeletionGate
        let generation = try gate.activeGeneration()
        return switch self {
        case .pairingRemoved: { try? store.retain(only: []) }
        case .accountDeleted: { gate.reportDeleted(accountID: nil, generation: generation) }
        case .signedOut: { gate.finishSigningOut() }
        }
    }
}

// MARK: - The call

/// The main actor is busy from before the pairing or account ends until after
/// the first checks, so nothing here can have been delivered to it.
@MainActor
@Suite(.serialized)
struct GPTLiveRetirementTests {
    @Test(arguments: CallAuthorityEnding.allCases)
    func theMicrophoneStopsBeforeTheCallHearsOfIt(_ ending: CallAuthorityEnding) async throws {
        let rig = try await GPTLiveRig.make()
        let peer = try await rig.live()
        #expect(peer.track.isEnabled)
        let end = try ending.work(on: rig)
        #expect(finishesWhileTheMainThreadWaits(end))
        #expect(!peer.track.isEnabled)
        #expect(rig.session.phase == .live, "the call itself has not been told yet")
        try #require(await realtimeEventually { rig.session.phase == .ended })
        #expect(peer.closed && rig.ends.isEmpty)
        await rig.tearDown()
    }

    /// Audio that CallKit resumes in that gap stays off.
    @Test(arguments: CallAuthorityEnding.allCases)
    func resumingBeforeTheCallHearsOfItSendsNothing(_ ending: CallAuthorityEnding) async throws {
        let rig = try await GPTLiveRig.make()
        let peer = try await rig.live()
        rig.session.suspendAudio()
        let before = peer.track.changes.count
        let end = try ending.work(on: rig)
        #expect(finishesWhileTheMainThreadWaits(end))
        peer.setAudioEnabled(true)
        #expect(!peer.track.isEnabled, "not even the peer itself can turn it back on")
        rig.session.markAudioStarted()
        #expect(rig.session.phase == .ended)
        #expect(!peer.track.changes.dropFirst(before).contains(true))
        await rig.tearDown()
    }

    /// The pairing ends while the computer's answer is awaited, before there
    /// is any sound to stop.
    @Test func aCallRetiredBeforeItConnectsNeverSends() async throws {
        let rig = try await GPTLiveRig.make()
        rig.configurePeer = { $0.holdsAnswer = true }
        let peer = try await rig.answered()
        let end = try CallAuthorityEnding.pairingRemoved.work(on: rig)
        #expect(finishesWhileTheMainThreadWaits(end))
        peer.setAudioEnabled(true)
        #expect(!peer.track.changes.contains(true))
        peer.finishApplying()
        try #require(await realtimeEventually { rig.session.phase == .failed })
        await rig.tearDown()
    }
}

// MARK: - The microphone

@MainActor
struct GPTLiveMicrophoneTests {
    /// Turning sound on is held half way through while another thread
    /// retires the microphone. The retirement waits and has the last word.
    @Test func aRetirementDuringATurnOnLeavesTheTrackOff() {
        let track = FakeOutgoingTrack()
        let microphone = GPTLiveMicrophone()
        microphone.attach(track)
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        track.holdChanges { enabled in
            guard enabled else { return }
            entered.signal()
            proceed.wait()
        }
        let turnedOn = DispatchSemaphore(value: 0)
        let retired = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            microphone.setEnabled(true)
            turnedOn.signal()
        }
        entered.wait()
        Thread.detachNewThread {
            microphone.retire()
            retired.signal()
        }
        #expect(retired.wait(timeout: .now() + 0.05) == .timedOut)
        proceed.signal()
        turnedOn.wait()
        retired.wait()
        #expect(track.changes == [false, true, false] && !microphone.isSending)
        microphone.setEnabled(true)
        #expect(track.changes.last == false)
    }

    @Test func aTrackThatComesAfterTheRetirementStaysOff() {
        let microphone = GPTLiveMicrophone()
        microphone.retire()
        let track = FakeOutgoingTrack()
        microphone.attach(track)
        microphone.setEnabled(true)
        #expect(!track.changes.contains(true))
        microphone.detach()
        microphone.setEnabled(true)
        #expect(!microphone.isSending)
    }
}

// MARK: - The signals

@MainActor
@Suite(.serialized)
struct RetirementSignalTests {
    private func store() -> PushSenderKeyStore {
        PushSenderKeyStore(service: "gpt-live-retirement-\(UUID())", accessGroup: nil)
    }

    /// The handler reads the store and the pairing, which would hang if either
    /// lock were still held.
    @Test func aRemovedPairingSignalsOnceBeforeTheStoreIsCleaned() throws {
        let store = store()
        let removed = store.pairingLifetime(forComputer: "07")
        let kept = store.pairingLifetime(forComputer: "08")
        let log = EventLog()
        let registrations = [
            removed.onRetirement {
                log.add("current \(removed.isCurrent)")
                _ = store.pairingLifetime(forComputer: "08")
            },
            kept.onRetirement { log.add("kept") },
        ]
        let cancelled = removed.onRetirement { log.add("cancelled") }
        cancelled.cancel()
        try store.retain(only: ["08"]) { log.add("labels") }
        #expect(log.all == ["current false", "labels"])
        try store.retain(only: ["08"])
        #expect(log.all == ["current false", "labels"], "one signal for one pairing")

        let late = removed.onRetirement { log.add("late") }
        #expect(log.all.last == "late", "a retired pairing signals at once")
        let next = store.pairingLifetime(forComputer: "07")
        #expect(next !== removed && next.isCurrent && kept.isCurrent)
        withExtendedLifetime((registrations, late)) {}
        try store.retain(only: [])
        #expect(log.all.last == "kept")
    }

    @Test func aReleasedRegistrationIsCancelled() throws {
        let store = store()
        let log = EventLog()
        let lifetime = store.pairingLifetime(forComputer: "07")
        do { _ = lifetime.onRetirement { log.add("signalled") } }
        try store.retain(only: [])
        #expect(log.all.isEmpty && !lifetime.isCurrent)
    }

    /// Another writer holds the store for its Keychain work. The signal does
    /// not wait for it, and the cleanup still does.
    @Test func theSignalDoesNotWaitForAnotherWriter() {
        let store = store()
        let lifetime = store.pairingLifetime(forComputer: "07")
        _ = store.pairingLifetime(forComputer: "08")
        let writing = DispatchSemaphore(value: 0)
        let finishWriting = DispatchSemaphore(value: 0)
        let signalled = DispatchSemaphore(value: 0)
        let cleaned = DispatchSemaphore(value: 0)
        let registration = lifetime.onRetirement { signalled.signal() }
        Thread.detachNewThread {
            try? store.recordMachineID("synthetic-machine", forComputer: "08", persistLabel: { _ in
                writing.signal()
                finishWriting.wait()
            })
        }
        writing.wait()
        Thread.detachNewThread {
            try? store.retain(only: ["08"])
            cleaned.signal()
        }
        #expect(signalled.wait(timeout: .now() + 10) == .success)
        // The entry and its row are still there, and the generation is not current.
        let current = EventLog()
        #expect(finishesWhileTheMainThreadWaits {
            current.add("\(store.isCurrentPairingGeneration(lifetime.generation, forComputer: "07"))")
        }, "the check does not wait for the writer either")
        #expect(current.all == ["false"])
        #expect(cleaned.wait(timeout: .now() + 0.05) == .timedOut, "the store is still being written")
        finishWriting.signal()
        #expect(cleaned.wait(timeout: .now() + 10) == .success)
        #expect(!store.isCurrentPairingGeneration(lifetime.generation, forComputer: "07"))
        registration.cancel()
        try? store.retain(only: [])
    }

    /// A handler runs on the removing thread between its first look at the
    /// lifetimes and its turn at the store, so what it does there falls
    /// exactly in that gap.
    @Test func pairingsMadeBeforeTheStoreIsReachedAreRetiredBeforeItIsCleaned() throws {
        let store = store()
        let first = store.pairingLifetime(forComputer: "07")
        try store.recordMachineID("synthetic-machine", forComputer: "07")
        let log = EventLog()
        let registrations = Synchronization.Mutex<[RetirementRegistration]>([])
        let made = Synchronization.Mutex<[PushPairingLifetime]>([])
        /// Whether the first computer's Keychain row is still there.
        let row: @Sendable () -> String = { (try? store.computer("07")) == nil ? "cleaned" : "stored" }
        let register: @Sendable (String, @escaping @Sendable () -> Void) -> Void = { id, handler in
            let lifetime = store.pairingLifetime(forComputer: id)
            made.withLock { $0.append(lifetime) }
            let registration = lifetime.onRetirement(handler)
            registrations.withLock { $0.append(registration) }
        }
        register("07") {
            log.add("07 \(row())")
            // A second gap opens after this one's lifetime is retired.
            register("09") {
                log.add("09 \(row())")
                register("0a") { log.add("0a \(row())") }
            }
            register("08") { log.add("08 \(row())") }
        }
        try store.retain(only: ["08"]) { log.add("labels \(row())") }
        #expect(log.all == ["07 stored", "09 stored", "0a stored", "labels cleaned"])
        let lifetimes = made.withLock { $0 }
        #expect(lifetimes.map(\.isCurrent) == [false, false, true, false], "only the kept computer's goes on")
        #expect(lifetimes[0] === first)
        #expect(store.pairingLifetime(forComputer: "08") === lifetimes[2])
        #expect(store.pairingLifetime(forComputer: "09") !== lifetimes[1])
        try store.retain(only: [])
        #expect(log.all.last == "08 cleaned")
    }

    /// In the same gap the retired pairing is no longer current, a writer of
    /// its generation stores nothing, and asking for the computer's lifetime
    /// gives the retired one rather than a new one the removal would miss.
    @Test func aRetiredPairingIsNotCurrentWhileItsRowWaitsToBeRemoved() throws {
        let store = store()
        let lifetime = store.pairingLifetime(forComputer: "07")
        let generation = lifetime.generation
        try store.recordMachineID("synthetic-machine", forComputer: "07", generation: generation)
        #expect(store.isCurrentPairingGeneration(generation, forComputer: "07"))
        let log = EventLog()
        let registration = lifetime.onRetirement {
            log.add("current \(store.isCurrentPairingGeneration(generation, forComputer: "07"))")
            log.add("same \(store.pairingLifetime(forComputer: "07") === lifetime)")
            do { try store.recordMachineID("late-machine", forComputer: "07", generation: generation) }
            catch { log.add("machine \(error)") }
            do { try store.replaceKeys([], forComputer: "07", generation: generation) }
            catch { log.add("keys \(error)") }
            log.add((try? store.computer("07"))?.machineID ?? "no row")
        }
        try store.retain(only: [])
        #expect(log.all == ["current false", "same true", "machine pairingChanged", "keys pairingChanged", "synthetic-machine"])
        #expect(try store.computer("07") == nil)
        let next = store.pairingLifetime(forComputer: "07")
        #expect(next !== lifetime && store.isCurrentPairingGeneration(next.generation, forComputer: "07"))
        withExtendedLifetime(registration) {}
        try store.retain(only: [])
    }

    private func gate() throws -> AccountDeletionGate {
        AccountDeletionGate(defaults: try #require(UserDefaults(suiteName: "gpt-live-retirement-\(UUID())")))
    }

    /// The handler reads the gate, which would hang if its lock were held.
    @Test func aDeletedAccountSignalsOnceBeforeItsNotification() throws {
        let gate = try gate()
        let log = EventLog()
        let generation = try gate.activeGeneration()
        let observer = NotificationCenter.default.addObserver(
            forName: AccountDeletionGate.didDelete, object: gate, queue: nil) { _ in log.add("notified") }
        defer { NotificationCenter.default.removeObserver(observer) }
        let registration = gate.onRetirement(of: generation) { log.add("deleted \(gate.isDeleted)") }
        let cancelled = gate.onRetirement(of: generation) { log.add("cancelled") }
        cancelled.cancel()
        gate.reportDeleted(accountID: "synthetic-account", generation: generation)
        #expect(log.all == ["deleted true", "notified"])
        gate.reportDeleted(accountID: "synthetic-account", generation: generation)
        gate.finishSigningOut()
        #expect(log.all == ["deleted true", "notified"], "one signal for one generation")
        withExtendedLifetime(registration) {}
    }

    @Test func signingOutSignalsForTheOldGenerationOnly() throws {
        let gate = try gate()
        let log = EventLog()
        let old = try gate.activeGeneration()
        let first = gate.onRetirement(of: old) { log.add("old") }
        gate.finishSigningOut()
        #expect(log.all == ["old"])
        let late = gate.onRetirement(of: old) { log.add("late") }
        #expect(log.all == ["old", "late"], "an ended generation signals at once")
        let current = gate.onRetirement(of: try gate.activeGeneration()) { log.add("new") }
        #expect(log.all == ["old", "late"])
        gate.finishSigningOut()
        #expect(log.all == ["old", "late", "new"])
        withExtendedLifetime((first, late, current)) {}
    }
}
