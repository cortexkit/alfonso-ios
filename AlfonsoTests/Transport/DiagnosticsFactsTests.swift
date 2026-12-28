import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct DiagnosticsFactsTests {
    @Test func statusVocabularyIsClosed() {
        #expect(DiagnosticsStatus.allCases.map(\.title) == [
            "Checking", "Not checked", "Couldn't check", "Refused", "Not answering", "Unpaired", "Not recorded", "Not paired",
        ])
    }

    @Test func entryRenderAndForegroundOnlyReadLocalFactsForEachComputer() async {
        let answering = Computer()
        let silent = Computer(reply: .silent)
        let fixture = Fixture(computers: [answering, silent])
        await answering.install(path: .lanDirect, serial: 1, startedAt: .distantPast)
        await fixture.store.refresh()
        await fixture.store.observeConnections()
        #expect(fixture.row(0).liveConnection == .path(.lanDirect, localNetworkUnavailable: false))
        #expect(fixture.row(1).liveConnection == .status(.notAnswering))
        #expect(fixture.row(0).timings?.lastDialTrace != .notRecorded)
        #expect(fixture.row(1).timings?.lastDialTrace == .notRecorded)
        #expect(fixture.row(1).timings?.slowCalls.isEmpty == true)
        #expect(fixture.row(1).checkStatus == .notChecked)

        await fixture.store.refresh()
        #expect(await answering.calls.isEmpty)
        #expect(await silent.calls.isEmpty)
        #expect(await answering.catalogReads == 0)
        #expect(await silent.catalogReads == 0)

        await fixture.store.checkConnection(for: fixture.key(0))
        await fixture.store.checkConnection(for: fixture.key(1))
        #expect(await answering.calls == ["fleet.status"])
        #expect(await silent.calls == ["fleet.status"])
        #expect(fixture.row(0).lastAttempt?.outcome == .answered)
        #expect(fixture.row(1).checkStatus == .couldntCheck)
        #expect(fixture.row(1).liveConnection == .status(.notAnswering))
    }

    @Test func disconnectionWithoutComputersEvidenceDoesNotMeanNotAnswering() async {
        let fixture = Fixture(computers: [Computer()])
        await fixture.store.refresh()
        #expect(fixture.row(0).liveConnection == .status(.notChecked))
        #expect(fixture.row(0).connectionSnapshot == .disconnected)
        fixture.bound = []
        #expect(fixture.store.rows.isEmpty)
        #expect(fixture.store.pairingStatus == .notPaired)
    }

    @Test func refusesOnlyWhenThereIsARefusalAndRequiresAUsableAnswer() async {
        let computer = Computer(reply: .refusal)
        let fixture = Fixture(computers: [computer])
        await fixture.store.checkConnection(for: fixture.key(0))
        #expect(fixture.row(0).checkStatus == .refused)
        await computer.setReply(.malformed)
        await fixture.store.checkConnection(for: fixture.key(0))
        #expect(fixture.row(0).checkStatus == .couldntCheck)
        #expect(await computer.calls == ["fleet.status", "fleet.status"])
    }

    @Test func accountReplacementDropsTheReplyEvenIfTheComputerAndClientAreTheSame() async {
        let computer = Computer(reply: .held)
        let fixture = Fixture(computers: [computer])
        let key = fixture.key(0)
        let call = Task { await fixture.store.checkConnection(for: key) }
        await computer.waitForHeldCall()
        #expect(fixture.row(0).checkStatus == .checking)
        fixture.account = UUID()
        #expect(fixture.row(0).checkStatus == .notChecked)
        await computer.finishHeldCall()
        await call.value
        #expect(fixture.row(0).lastAttempt == nil)
    }

    @Test func clientReplacementClearsOnlyThatComputersAttempt() async {
        let fixture = Fixture(computers: [Computer(), Computer()])
        await fixture.store.checkConnection(for: fixture.key(0))
        await fixture.store.checkConnection(for: fixture.key(1))
        fixture.bound[0] = Computer()
        await fixture.store.refresh()
        #expect(fixture.row(0).lastAttempt == nil)
        #expect(fixture.row(1).lastAttempt?.outcome == .answered)
    }

    @Test func directThenRelayKeepsOnlyAPastAttemptAtTheOriginalTime() async {
        let computer = Computer()
        let fixture = Fixture(computers: [computer])
        await computer.install(path: .wanDirect, serial: 1, startedAt: .distantPast)
        await fixture.store.refresh()
        #expect(fixture.row(0).canCheckDirectConnection)
        await fixture.store.checkConnection(for: fixture.key(0), kind: .directConnection)
        #expect(fixture.row(0).lastAttempt?.isCurrentDirectConnection == true)
        let time = fixture.row(0).lastAttempt?.time

        await computer.install(path: .relay, serial: 2, startedAt: .now)
        await fixture.store.refresh()
        #expect(fixture.row(0).liveConnection == .path(.relay, localNetworkUnavailable: false))
        #expect(!fixture.row(0).canCheckDirectConnection)
        #expect(fixture.row(0).lastAttempt?.outcome == .answered)
        #expect(fixture.row(0).lastAttempt?.kind == .directConnection)
        #expect(fixture.row(0).lastAttempt?.isCurrentDirectConnection == false)
        #expect(fixture.row(0).lastAttempt?.time == time)
        await fixture.store.checkConnection(for: fixture.key(0), kind: .directConnection)
        #expect(await computer.calls == ["fleet.status"])
    }

    @Test func firstObservationOfAnSDKReplacementWithUnknownPathInterruptsTheCheck() async {
        let computer = Computer(reply: .held)
        let fixture = Fixture(computers: [computer])
        await computer.install(path: .wanDirect, serial: 1, startedAt: .distantPast)
        await fixture.store.refresh()
        let key = fixture.key(0)
        let call = Task { await fixture.store.checkConnection(for: key, kind: .directConnection) }
        await computer.waitForHeldCall()
        await computer.replaceReadySessionWithUnknownPath()
        await fixture.store.refresh()
        #expect(fixture.row(0).liveConnection == .status(.notChecked))
        #expect(fixture.row(0).connectionSnapshot?.connectedVia == nil)
        #expect(fixture.row(0).checkStatus == .couldntCheck)
        await computer.finishHeldCall()
        await call.value

        await fixture.store.refresh()
        #expect(fixture.row(0).checkStatus == .couldntCheck)
        #expect(!fixture.row(0).canCheckDirectConnection)
        await fixture.store.checkConnection(for: key, kind: .directConnection)
        #expect(await computer.calls == ["fleet.status"])
    }

    @Test func aRedialDuringTheReadCannotReturnADirectResultEvenWithoutARefreshEvent() async {
        let computer = Computer(reply: .held)
        let fixture = Fixture(computers: [computer])
        await computer.install(path: .lanDirect, serial: 1, startedAt: .distantPast)
        await fixture.store.refresh()
        let key = fixture.key(0)
        let call = Task { await fixture.store.checkConnection(for: key, kind: .directConnection) }
        await computer.waitForHeldCall()
        await computer.install(path: .relay, serial: 2, startedAt: .now)
        await computer.finishHeldCall()
        await call.value
        #expect(fixture.row(0).checkStatus == .couldntCheck)
        #expect(fixture.row(0).lastAttempt?.isCurrentDirectConnection == false)
        #expect(fixture.row(0).liveConnection == .path(.relay, localNetworkUnavailable: false))
    }

    @Test func cancellationIgnoresTheLateAnswer() async {
        let computer = Computer(reply: .held)
        let fixture = Fixture(computers: [computer])
        let key = fixture.key(0)
        let call = Task { await fixture.store.checkConnection(for: key) }
        await computer.waitForHeldCall()
        call.cancel()
        await computer.finishHeldCall()
        await call.value
        #expect(fixture.row(0).checkStatus == .couldntCheck)
    }

    @Test func missingMeasurementsAndEmptyHistoriesAreDifferentFromRecordedZero() {
        let empty = DiagnosticsLocalFacts.messageSnapshot(send: nil, interval: nil, refusals: [])
        #expect(empty.timeToAppearMilliseconds == .notRecorded)
        #expect(empty.sendHistoryBytes == .notRecorded)
        #expect(empty.refreshInterval == .notRecorded)
        #expect(empty.attachmentRefusals.isEmpty)

        let diagnostics = SendBubbleDiagnostics()
        diagnostics.begin(id: "private-message-id")
        diagnostics.bubbleBecameVisible(id: "private-message-id", milliseconds: 18)
        diagnostics.recordStoreSize(id: "private-message-id", bytes: 0)
        let at = Date(timeIntervalSince1970: 42)
        let facts = DiagnosticsLocalFacts.messageSnapshot(send: diagnostics.latest, interval: .seconds(5), refusals: [
            .init(at: at, reason: "too-large", mime: "image/jpeg", acceptedTypes: []),
            .init(at: at, reason: "too-large", mime: "image/png", acceptedTypes: ["private-type"]),
            .init(at: at, reason: "wrong-type", mime: "private-file-name", acceptedTypes: []),
            .init(at: at, reason: "error at private-address", mime: "private-file-name", acceptedTypes: []),
        ])
        #expect(facts.timeToAppearMilliseconds == .recorded(18))
        #expect(facts.sendHistoryBytes == .recorded(0))
        #expect(facts.refreshInterval == .recorded(.seconds(5)))
        #expect(facts.attachmentRefusals == [
            .init(kind: .photo, reason: .tooLarge, count: 2),
            .init(kind: .file, reason: .other, count: 1),
            .init(kind: .file, reason: .wrongType, count: 1),
        ])
        #expect(!String(reflecting: facts).contains("private-"))
        #expect(DiagnosticsApprovalReadiness(.unknown) == .status(.notChecked))
        #expect(DiagnosticsApprovalReadiness(.setupNeeded) == .setupNeeded)
        #expect(DiagnosticsApprovalReadiness(.setupNeeded).title == "Not set up yet")
        #expect(DiagnosticsApprovalReadiness(.successorRequired) == .successorRequired)
        let approval = DiagnosticsApprovalReadiness(.ready(phoneKeyID: "private-key"))
        #expect(approval == .ready)
        #expect(!String(reflecting: approval).contains("private-key"))
    }

    /// Diagnostics says why, in words, so that a repeat isn't taken for a notification that was lost.
    @Test func everyReasonANotificationWasNotShownHasASentence() {
        let stages = [PushExtensionStage.replay, PushExtensionStage.unknownSenderKey, PushExtensionStage.missingSecret,
                      PushExtensionStage.decryptFailed, PushExtensionStage.unsupportedVersion, PushExtensionStage.unsignedRefused,
                      PushExtensionStage.machineIDMismatch, PushExtensionStage.noAskID, PushExtensionStage.replayUnavailable]
        let reasons = stages.map { PushFailureHistory.Entry(stage: $0).reason }
        #expect(Set(reasons).count == stages.count, "two different faults read the same")
        #expect(reasons[0] == "It came again, or after a newer one about the same thing.")
        #expect(PushFailureHistory.Entry(stage: PushExtensionStage.replay, timedOut: true).reason == "Opening it took too long.")
        for (stage, reason) in zip(stages, reasons) { #expect(!reason.contains(stage), "a code in front of a person: \(stage)") }
    }

    @Test func notificationPermissionRegistrationAndHistoriesAreIndependent() {
        let at = Date(timeIntervalSince1970: 42)
        let unreadable = PushFailureHistory.Entry(time: at, stage: "private-error", kind: "private-kind",
            senderKeyID: Data(repeating: 0xab, count: 8))
        let wakes: [PushWakeLog.Entry] = [
            .init(at: at, outcome: .removed, askID: "private-ask", removed: 2, stage: "private-stage"),
            .init(at: at, outcome: .noMatch, askID: "private-ask", removed: 0),
            .init(at: at, outcome: .liveEvent, askID: nil, removed: 0),
        ]
        let registered = DiagnosticsLocalFacts.notificationSnapshot(permission: .allowed,
            registration: .registered(tokenPrefix: "private-token", byteCount: 32), currentlyListed: [],
            unreadable: [unreadable], wakes: wakes)
        #expect(registered.registration == .registered)
        #expect(registered.registrationTime == .notRecorded)
        #expect(registered.listedCount == 0)
        #expect(registered.currentlyListed.isEmpty)
        #expect(registered.unreadable == .entries([.init(time: at, reason: "Opening it ended early.")]))
        #expect(registered.unreadableCount == 1)
        #expect(registered.withdrawn == [.init(time: at, count: 2)])
        #expect(registered.withdrawnCount == 2)
        #expect(!String(reflecting: registered).contains("private-"))
        #expect(!String(reflecting: registered).contains("abababab"))

        let denied = DiagnosticsLocalFacts.notificationSnapshot(permission: .notAllowed, registration: .denied,
            currentlyListed: [at], unreadable: nil, wakes: [])
        #expect(denied.permission == .notAllowed)
        #expect(denied.registration == .status(.notChecked))
        #expect(denied.currentlyListed == [at])
        #expect(denied.unreadable == .unavailable)
        #expect(denied.unreadableCount == nil)
        let failed = DiagnosticsLocalFacts.notificationSnapshot(permission: nil, registration: .failed("private-error"),
            currentlyListed: [], unreadable: [], wakes: [])
        #expect(failed.registration == .status(.couldntCheck))
        #expect(failed.unreadable == .entries([]))
        #expect(failed.unreadableCount == 0)
        #expect(DiagnosticsNotificationFacts.Registration(.notDetermined) == .status(.notChecked))
        #expect(DiagnosticsNotificationFacts.Registration(nil) == .status(.notChecked))
    }

    @Test func dialTimingDoesNotCarryStringsFromTheTraceOrSlowCalls() {
        let at = Date(timeIntervalSince1970: 43)
        let trace = DialTrace(startedAt: at,
            phases: [.init(name: "local discovery", milliseconds: 20, failure: nil),
                     .init(name: "private-address", milliseconds: 5, failure: "private-error")],
            outcome: "private-error", attemptedCandidates: [.init(candidateID: "private-id", lastStage: "private-stage")],
            winningCandidate: "private-key", counters: [("private-name", 2)], wasSuspended: true)
        let facts = DiagnosticsConnectionTimings(trace: trace, slowCalls: [
            .init(method: "private-name", milliseconds: 2_500, finishedAt: at),
            .init(method: "fleet.status", milliseconds: 1_900, finishedAt: at),
        ], setup: nil, read: nil, change: nil)
        guard case let .recorded(dial) = facts.lastDialTrace else {
            Issue.record("Expected the recorded dial"); return
        }
        #expect(dial.startedAt == at)
        #expect(dial.wasSuspended)
        #expect(dial.phases == [.init(kind: .localDiscovery, milliseconds: 20, failed: false),
                                 .init(kind: .other, milliseconds: 5, failed: true)])
        #expect(facts.slowCalls.map(\.operation) == [nil, .fleetStatus])
        #expect(facts.lastRead == .notRecorded)
        #expect(facts.lastChange == .notRecorded)
        #expect(!String(reflecting: facts).contains("private-"))
    }
}

@MainActor
private final class Fixture {
    var account = UUID()
    var bound: [Computer]
    let computers = ComputersModel()
    lazy var store = DiagnosticsComputerStore(computers: computers, sources: { [unowned self] in
        .init(account: account, computers: bound.enumerated().map { $0.element.source(key: key($0.offset)) })
    }, now: { Date(timeIntervalSince1970: 1_000) })

    init(computers: [Computer]) {
        bound = computers
        self.computers.update(ComputerStatus.statuses(
            computers: bound.indices.map { (key: key($0), name: "Fixture \($0)") },
            polled: true, unreachable: [1], lastAnswered: [:], holders: [:]))
    }

    func key(_ index: Int) -> String { "paired-computer-\(index)" }
    func row(_ index: Int) -> DiagnosticsComputerFacts { store.rows[index] }
}

private actor Computer: ManagementClient {
    enum Reply { case answer, silent, refusal, malformed, held }
    private final class Transport: Sendable { }

    private var reply: Reply
    private(set) var calls: [String] = []
    private(set) var catalogReads = 0
    private var held: CheckedContinuation<Data, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    private var transport = Transport()
    private var serial: UInt64 = 0
    private var readyID = ""
    private var snapshot = ComputerConnectionSnapshot.disconnected
    private var trace: DialTrace?

    init(reply: Reply = .answer) { self.reply = reply }

    nonisolated func source(key: String) -> DiagnosticsComputerSource {
        DiagnosticsComputerSource(key: key, name: nil, identity: ObjectIdentifier(self), read: { await self.read() },
            changes: { AsyncStream { $0.yield(); $0.finish() } },
            check: { await DiagnosticsComputerSource.checkConnection(on: self) })
    }

    func install(path: FedManagementClient.ConnectionPath, serial: UInt64, startedAt: Date) {
        transport = Transport()
        self.serial = serial
        readyID = UUID().uuidString
        snapshot = .init(isReady: true, connectedVia: path)
        trace = DialTrace(startedAt: startedAt, phases: [], outcome: "", attemptedCandidates: [],
            winningCandidate: nil, counters: [], wasSuspended: false)
    }

    func replaceReadySessionWithUnknownPath() {
        readyID = UUID().uuidString
        snapshot = .init(isReady: true)
    }

    private func read() -> DiagnosticsComputerReading {
        .init(snapshot: snapshot, readySession: snapshot.isReady ? .init(serial: serial,
            transport: ObjectIdentifier(transport), readyID: readyID) : nil, timings: .init(
                trace: trace, slowCalls: [], setup: nil, read: nil, change: nil))
    }

    func setReply(_ reply: Reply) { self.reply = reply }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(method)
        #expect(params.isEmpty)
        switch reply {
        case .answer: return Self.answer
        case .silent: throw URLError(.timedOut)
        case .refusal: throw FedFailure.moduleError(code: "not_granted", message: "private-error")
        case .malformed: return Data("{}".utf8)
        case .held:
            return await withCheckedContinuation { continuation in
                held = continuation
                waiting?.resume()
                waiting = nil
            }
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        catalogReads += 1
        return true
    }

    func waitForHeldCall() async {
        if held != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func finishHeldCall() {
        held?.resume(returning: Self.answer)
        held = nil
    }

    private static let answer = Data(#"{"agents":[]}"#.utf8)
}
