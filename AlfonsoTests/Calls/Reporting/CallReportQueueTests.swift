import Foundation
import SubcFed
import Testing
@testable import Alfonso

// MARK: - Support

/// A clock a test moves by hand. Scheduled callbacks run in deadline order,
/// synchronously, while the test advances it.
@MainActor
final class ManualReportClock: CallReportClock {
    private struct Entry {
        let id: Int
        let at: ContinuousClock.Instant
        let action: @MainActor () -> Void
        let timer: CallReportTimer
    }

    private(set) var now = ContinuousClock.now
    private var entries: [Entry] = []
    private var nextID = 0

    func schedule(at deadline: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void) -> CallReportTimer {
        let timer = CallReportTimer()
        nextID += 1
        entries.append(Entry(id: nextID, at: deadline, action: action, timer: timer))
        return timer
    }

    func advance(by duration: Duration) {
        let target = now + duration
        while true {
            entries.removeAll { $0.timer.isCancelled }
            let due = entries.filter { $0.at <= target }
            guard let next = due.min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) else { break }
            entries.removeAll { $0.id == next.id }
            now = max(now, next.at)
            next.action()
        }
        now = target
    }
}

/// Stands in for the computer. It records every send and read-back and
/// answers from the closures a test sets; in manual mode sends wait until the
/// test completes them.
@MainActor
final class ReportComputerFake {
    let callID: String
    private(set) var sent: [CallReportRequest] = []
    private(set) var lookups: [String] = []
    var answer: (CallReportRequest) -> CallReportOutcome
    var lookupAnswer: (CallReportRequest, String) -> CallReportOutcome = { _, _ in .unknown }
    var manual = false
    private var waitingSends: [CheckedContinuation<CallReportOutcome, Never>] = []

    init(callID: String) {
        self.callID = callID
        answer = { ReportComputerFake.acknowledging($0, callID: callID) }
    }

    var transport: CallReportTransport {
        CallReportTransport(
            send: { [self] request in
                sent.append(request)
                if manual { return await withCheckedContinuation { waitingSends.append($0) } }
                return answer(request)
            },
            settle: { [self] request, effect, _ in
                lookups.append(effect)
                return lookupAnswer(request, effect)
            })
    }

    var waitingSendCount: Int { waitingSends.count }

    func completeNext(_ outcome: CallReportOutcome) {
        waitingSends.removeFirst().resume(returning: outcome)
    }

    var reportSends: [CallReportRequest] { sent.filter { $0.kind != .final } }
    var finalSends: [CallReportRequest] { sent.filter { $0.kind == .final } }

    static func acknowledging(_ request: CallReportRequest, callID: String) -> CallReportOutcome {
        switch request.kind {
        case let .report(seq): .reply(Data(#"{"acked_seq":\#(seq)}"#.utf8))
        case .final: .reply(Data(#"{"call_id":"\#(callID)","status":"ended"}"#.utf8))
        }
    }
}

/// What one report in a request carried, read back from its parameters.
struct SentReport: Equatable {
    let seq: UInt64
    let lines: [String]
    let speakers: [String]
    let usageCount: Int
    let said: [String]
    let hasCallID: Bool
}

@MainActor
final class ReportHarness {
    static let callID = "synthetic-report-call"

    let clock = ManualReportClock()
    let budget: CallPayloadBudget
    let computer = ReportComputerFake(callID: ReportHarness.callID)
    let queue: CallReportQueue
    private(set) var ends: [CallReportQueue.End] = []
    private(set) var incompletes: [CallReportQueue.IncompleteReason] = []
    private var nextOrdinal: UInt64 = 1

    init(budget: CallPayloadBudget = CallPayloadBudget()) throws {
        self.budget = budget
        queue = try CallReportQueue(callID: Self.callID, budget: budget, clock: clock, transport: computer.transport)
        queue.onEnd = { [unowned self] in ends.append($0) }
        queue.onLocallyIncomplete = { [unowned self] in incompletes.append($0) }
    }

    /// Lets every attempt the queue started finish. Only for answers that
    /// complete without the test's help.
    func flush() async {
        for _ in 0..<1_000 {
            let running = queue.runningTasksForTesting
            if running.isEmpty {
                await Task.yield()
                if queue.runningTasksForTesting.isEmpty { return }
                continue
            }
            for task in running { await task.value }
        }
    }

    /// Lets queued main-actor work start without waiting for it to finish.
    func yield() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func advance(_ seconds: Double) async {
        clock.advance(by: .milliseconds(Int64((seconds * 1000).rounded())))
        await flush()
    }

    func reserve(_ bytes: Int = 0) throws -> CallPayloadReservation {
        try budget.reserve(.bytes(bytes), for: .decodedEvents)
    }

    @discardableResult
    func usage(_ tokens: UInt64 = 1, padding: Int = 0) throws -> CallReportQueue.Admission {
        try queue.admitUsage(Self.usageEvent(tokens, padding: padding), reservation: reserve())
    }

    static func usageEvent(_ tokens: UInt64, padding: Int = 0) -> GeminiUsageEvent {
        GeminiUsageEvent(object: [
            "event_type": .string("usage_update"),
            "usage": .object(["total_input_tokens": .integer(tokens), "note": .string(String(repeating: "x", count: padding))]),
        ])
    }

    /// A finished line as the assembler resolves it. `start` defaults to the
    /// next delivery ordinal.
    func line(_ text: String, speaker: GeminiCallWire.TranscriptLine.Speaker = .person,
              start: UInt64? = nil) throws -> GeminiTranscriptResolution {
        let ordinal = start ?? nextOrdinal
        nextOrdinal = max(nextOrdinal, ordinal + 1)
        let id = try #require(GeminiTranscriptID("synthetic-transcript-\(ordinal)"))
        return .line(GeminiTranscriptLine(
            startOrdinal: ordinal, speaker: speaker, text: text,
            chunks: GeminiTranscriptAssembler.chunks(of: text, transcriptID: id, speaker: speaker),
            reservation: try reserve(text.utf8.count)))
    }

    @discardableResult
    func finish(_ text: String, speaker: GeminiCallWire.TranscriptLine.Speaker = .person, start: UInt64? = nil,
                open: [GeminiTranscriptAssembler.OpenLine] = []) throws -> CallReportQueue.Admission {
        queue.applyTranscript([try line(text, speaker: speaker, start: start)], openLines: open)
    }

    func reports(in request: CallReportRequest) throws -> [SentReport] {
        let params = try FedJSONObject.snapshot(request.params)
        switch request.kind {
        case .report:
            return [try Self.report(params)]
        case .final:
            guard case let .object(final)? = params["final"], case let .array(entries)? = final["reports"] else {
                Issue.record("final without reports")
                return []
            }
            return try entries.map { entry in
                guard case let .object(object) = entry else { throw CallsStrictReply.malformed }
                return try Self.report(object)
            }
        }
    }

    func sentReports() throws -> [SentReport] {
        try computer.reportSends.flatMap(reports(in:))
    }

    private static func report(_ object: FedJSONObject) throws -> SentReport {
        guard case let .integer(seq)? = object["seq"], case let .array(transcript)? = object["transcript"],
              case let .array(usage)? = object["usage"], case let .array(said)? = object["said"] else {
            throw CallsStrictReply.malformed
        }
        var lines: [String] = []
        var speakers: [String] = []
        for entry in transcript {
            guard case let .object(line) = entry, case let .string(text)? = line["text"],
                  case let .string(speaker)? = line["speaker"] else { throw CallsStrictReply.malformed }
            lines.append(text)
            speakers.append(speaker)
        }
        return SentReport(seq: seq, lines: lines, speakers: speakers, usageCount: usage.count,
                          said: said.compactMap { if case let .string(id) = $0 { id } else { nil } },
                          hasCallID: object["call_id"] != nil)
    }
}

private func encoded(_ request: CallReportRequest) throws -> Data {
    try FedJSONObject.snapshot(request.params).jsonData()
}

// MARK: - Batching

@MainActor
struct CallReportQueueTests {
    @Test func aBatchFreezesExactlyTenSecondsAfterItsFirstItem() async throws {
        let harness = try ReportHarness()
        try harness.usage(1)
        await harness.advance(5)
        try harness.usage(2)
        await harness.advance(4.999)
        #expect(harness.computer.sent.isEmpty)

        await harness.advance(0.001)
        let sent = try harness.sentReports()
        #expect(sent.map(\.seq) == [1])
        #expect(sent.first?.usageCount == 2)

        // Nothing pending: no empty batch ever freezes.
        await harness.advance(60)
        #expect(harness.computer.sent.count == 1)
    }

    @Test func anEmptyBatchNeverFreezes() async throws {
        let harness = try ReportHarness()
        #expect(harness.queue.freezeForHandOff(cut: 10) == nil)
        await harness.advance(30)
        #expect(harness.computer.sent.isEmpty)
        #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)
    }

    @Test func twoHundredFiftyFiveLinesAndATwoChunkUtteranceForceAFreeze() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        for index in 0..<255 { try harness.finish("line \(index)", speaker: .voice) }
        #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)

        // 16385 bytes split at a scalar boundary: two chunks, admitted together.
        let long = String(repeating: "é", count: 8192) + "a"
        try harness.finish(long, speaker: .voice)
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1])

        await harness.advance(10)
        harness.queue.resume()
        await harness.flush()
        let sent = try harness.sentReports()
        #expect(sent.map(\.seq) == [1, 2])
        #expect(sent[0].lines.count == 255)
        #expect(sent[1].lines.count == 2)
        #expect(sent[1].lines.joined() == long)
    }

    @Test func the65thUsageEventForcesAFreeze() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        for tokens in 1...64 { try harness.usage(UInt64(tokens)) }
        #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)
        try harness.usage(65)
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1])
        harness.queue.resume()
        await harness.flush()
        #expect(try harness.sentReports().first?.usageCount == 64)
    }

    @Test(arguments: [0, 1])
    func theEncodedReportLimitIsInclusive(over: Int) async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        for tokens in 1...50 { try harness.usage(UInt64(tokens), padding: 5_000) }
        let before = try #require(harness.queue.pendingPredictedBytesForTesting)
        let emptyEvent = try FedJSONValue.object(ReportHarness.usageEvent(99).object).jsonData().count
        // One comma joins the next event to the ones already pending.
        let padding = GeminiCallWire.reportByteLimit - before - 1 - emptyEvent + over
        try harness.usage(99, padding: padding)

        if over == 0 {
            #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)
            #expect(harness.queue.pendingPredictedBytesForTesting == GeminiCallWire.reportByteLimit)
            await harness.advance(10)
            harness.queue.resume()
            await harness.flush()
            // Measured on the real parameter encoder, call_id included.
            #expect(harness.computer.sent.first?.encodedBytes == GeminiCallWire.reportByteLimit)
            #expect(try harness.sentReports().first?.usageCount == 51)
        } else {
            #expect(harness.queue.unacknowledgedSeqsForTesting == [1])
            harness.queue.resume()
            await harness.flush()
            #expect(try harness.sentReports().first?.usageCount == 50)
        }
    }

    @Test func thePredictedSizeMatchesTheRealEncoderForEscapesAndMultibyteText() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        let awkward = "quote \" slash / backslash \\ newline \n tab \t control \u{0001} é 😀 ﬁ"
        try harness.queue.admitUsage(GeminiUsageEvent(object: [
            "event_type": .string("status_update"),
            "usage": .object(["note": .string(awkward), "fraction": .number(0.5), "flag": .boolean(false),
                              "zero": .integer(0), "nested": .array([.null, .object(["k": .string(awkward)])])]),
        ]), reservation: harness.reserve())
        try harness.finish(awkward, speaker: .person)
        try harness.finish(String(repeating: "😀", count: 4_097), speaker: .voice)
        try harness.queue.admitSaid("say-1", reservation: harness.reserve())
        let predicted = try #require(harness.queue.pendingPredictedBytesForTesting)

        await harness.advance(10)
        let frozen = try #require(harness.queue.unacknowledgedSeqsForTesting.first)
        #expect(frozen == 1)
        harness.queue.resume()
        await harness.flush()
        let request = try #require(harness.computer.sent.first)
        #expect(request.encodedBytes == predicted)
        #expect(try encoded(request).count == predicted)
    }

    @Test func anUtteranceThatCannotFitAnEmptyReportEndsLocallyIncompleteWithoutEviction() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        try harness.usage(1)
        await harness.advance(10)
        // Seventeen full chunks are more than one report can carry.
        let result = try harness.finish(String(repeating: "a", count: 16_384 * 17), speaker: .person)
        #expect(result == .locallyIncomplete(.unitDoesNotFit))
        #expect(harness.incompletes == [.unitDoesNotFit])
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1])
        #expect(try harness.usage(2) == .notAccepting)

        harness.queue.resume()
        await harness.flush()
        #expect(try harness.sentReports().map(\.seq) == [1])
    }

    // MARK: Start order

    @Test func aFinishedPersonLineWaitsForAnEarlierOpenLine() async throws {
        let harness = try ReportHarness()
        let openA = GeminiTranscriptAssembler.OpenLine(startOrdinal: 1, mayBePerson: true)
        try harness.finish("B", start: 2, open: [openA])
        #expect(harness.queue.waitingLineCountForTesting == 1)
        await harness.advance(10)
        #expect(harness.computer.sent.isEmpty)

        try harness.finish("A", start: 1)
        await harness.advance(10)
        #expect(try harness.sentReports().map(\.lines) == [["A", "B"]])
    }

    @Test func aDamagedEarlierLineReleasesTheLaterOne() async throws {
        let harness = try ReportHarness()
        let openA = GeminiTranscriptAssembler.OpenLine(startOrdinal: 1, mayBePerson: true)
        try harness.finish("B", start: 2, open: [openA])
        harness.queue.applyTranscript([.damaged(startOrdinal: 1, taintsHandOffs: true)], openLines: [])
        await harness.advance(10)
        #expect(try harness.sentReports().map(\.lines) == [["B"]])
    }

    @Test func anOpenModelLineDoesNotHoldBackAPersonLine() async throws {
        let harness = try ReportHarness()
        let model = GeminiTranscriptAssembler.OpenLine(startOrdinal: 1, mayBePerson: false)
        try harness.finish("B", start: 2, open: [model])
        #expect(harness.queue.waitingLineCountForTesting == 0)
        await harness.advance(10)
        #expect(try harness.sentReports().map(\.lines) == [["B"]])
    }

    @Test func theCallEndingReleasesLinesStillWaiting() async throws {
        let harness = try ReportHarness()
        let openA = GeminiTranscriptAssembler.OpenLine(startOrdinal: 1, mayBePerson: true)
        try harness.finish("B", start: 2, open: [openA])
        harness.queue.beginFinal()
        await harness.flush()
        let final = try #require(harness.computer.finalSends.first)
        #expect(try harness.reports(in: final).map(\.lines) == [["B"]])
    }

    @Test func voiceLinesUsageAndSaidIDsDoNotWaitForAnOpenPersonLine() async throws {
        let harness = try ReportHarness()
        let openA = GeminiTranscriptAssembler.OpenLine(startOrdinal: 1, mayBePerson: true)
        try harness.finish("reply", speaker: .voice, start: 2, open: [openA])
        try harness.usage()
        try harness.queue.admitSaid("say-1", reservation: harness.reserve())
        await harness.advance(10)
        let sent = try harness.sentReports()
        #expect(sent.map(\.lines) == [["reply"]])
        #expect(sent.first?.usageCount == 1)
        #expect(sent.first?.said == ["say-1"])
    }
}

// MARK: - Sending

enum ReportKeptOutcome: String, CaseIterable, CustomTestStringConvertible {
    case wrongAck, boolAck, fractionalAck, missingAck, malformedReply, notSent, indeterminate, transient, lostWithoutEffect

    var testDescription: String { rawValue }

    var outcome: CallReportOutcome {
        switch self {
        case .wrongAck: .reply(Data(#"{"acked_seq":2}"#.utf8))
        case .boolAck: .reply(Data(#"{"acked_seq":true}"#.utf8))
        case .fractionalAck: .reply(Data(#"{"acked_seq":1.5}"#.utf8))
        case .missingAck: .reply(Data("{}".utf8))
        case .malformedReply: .malformedReply
        case .notSent: .notSent
        case .indeterminate: .indeterminate
        case .transient: .refused(.transient)
        case .lostWithoutEffect: .lost(effect: nil)
        }
    }
}

extension CallReportQueueTests {
    @Test(arguments: ReportKeptOutcome.allCases)
    func anUnacknowledgedReportIsResentIdenticallyOncePerTick(_ kept: ReportKeptOutcome) async throws {
        let harness = try ReportHarness()
        harness.computer.answer = { _ in kept.outcome }
        try harness.usage()
        try harness.usage(2)
        await harness.advance(10)
        #expect(harness.computer.sent.count == 1)
        // A later batch waits behind the head.
        await harness.advance(5)
        try harness.usage(3)
        await harness.advance(4.999)
        #expect(harness.computer.sent.count == 1)
        await harness.advance(0.001)
        #expect(harness.computer.sent.count == 2)
        await harness.advance(10)
        #expect(harness.computer.sent.count == 3)
        #expect(harness.computer.lookups.isEmpty)

        let bytes = try harness.computer.sent.map(encoded)
        #expect(Set(bytes).count == 1)
        #expect(harness.computer.sent.allSatisfy { $0.kind == .report(seq: 1) })

        // Once the computer acknowledges seq 1, seq 2 goes next.
        harness.computer.answer = { ReportComputerFake.acknowledging($0, callID: ReportHarness.callID) }
        await harness.advance(10)
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1), .report(seq: 1), .report(seq: 1),
                                                       .report(seq: 1), .report(seq: 2)])
        #expect(harness.queue.acknowledgedThrough == 2)
    }

    @Test func aPersistentlyUnknownLostReplyIsReadBackThenResentEachTick() async throws {
        let harness = try ReportHarness()
        var sends = 0
        harness.computer.answer = { _ in
            sends += 1
            return .lost(effect: "effect-\(sends)")
        }
        try harness.usage()
        await harness.advance(10)
        #expect(harness.computer.sent.count == 1)
        #expect(harness.computer.lookups.isEmpty)

        await harness.advance(10)
        #expect(harness.computer.lookups == ["effect-1"])
        #expect(harness.computer.sent.count == 2)
        await harness.advance(10)
        #expect(harness.computer.lookups == ["effect-1", "effect-2"])
        #expect(harness.computer.sent.count == 3)
        #expect(Set(try harness.computer.sent.map(encoded)).count == 1)

        // A read-back that finds the exact acknowledgement removes the report
        // without another send.
        harness.computer.lookupAnswer = { request, _ in
            ReportComputerFake.acknowledging(request, callID: ReportHarness.callID)
        }
        await harness.advance(10)
        #expect(harness.computer.lookups.count == 3)
        #expect(harness.computer.sent.count == 3)
        #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)
    }

    @Test func onlyOneSendOfTheHeadIsInFlight() async throws {
        let harness = try ReportHarness()
        harness.computer.manual = true
        try harness.usage()
        harness.clock.advance(by: .seconds(10))
        await harness.yield()
        try harness.usage(2)
        harness.clock.advance(by: .seconds(30))
        await harness.yield()
        #expect(harness.computer.sent.count == 1)
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1, 2])

        harness.computer.completeNext(ReportComputerFake.acknowledging(harness.computer.sent[0], callID: ReportHarness.callID))
        await harness.yield()
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1), .report(seq: 2)])
        harness.computer.completeNext(.notSent)
        await harness.yield()
    }

    @Test(arguments: [GeminiCallWire.Refusal.RefusalClass.permanent, nil, .unknown("unlisted")])
    func aPermanentlyRefusedFirstReportEndsWithoutFinalAndFailsAWaitingHandOff(
        _ refusalClass: GeminiCallWire.Refusal.RefusalClass?
    ) async throws {
        let harness = try ReportHarness()
        harness.computer.manual = true
        try harness.finish("Please prepare the release.", start: 1)
        let hold = harness.queue.holdPersonLines(after: 2)
        let highWater = try #require(harness.queue.freezeForHandOff(cut: 2))
        #expect(highWater == 1)
        await harness.yield()
        try harness.usage()
        harness.clock.advance(by: .seconds(10))
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1, 2])

        // The hand-off dispatches only if the report holding its line is
        // acknowledged in time.
        let deadline = harness.clock.now + .seconds(15)
        let handOff = Task { @MainActor in
            await harness.queue.awaitAcknowledged(throughSeq: highWater, deadline: deadline)
        }
        await harness.yield()

        harness.computer.completeNext(.refused(refusalClass))
        // It fails at once, well before its 15 s deadline: zero dispatches.
        #expect(await handOff.value == false)
        #expect(harness.clock.now < deadline)
        #expect(harness.ends == [.reportRefused])

        harness.queue.releaseHold(hold)
        harness.queue.beginFinal()
        await harness.advance(60)
        #expect(harness.computer.reportSends.map(\.kind) == [.report(seq: 1)])
        #expect(harness.computer.finalSends.isEmpty)
        #expect(harness.queue.finalForTesting == nil)
    }

    @Test func pausedQueuesSendNothingUntilResumed() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        try harness.usage()
        await harness.advance(60)
        #expect(harness.computer.sent.isEmpty)
        harness.queue.resume()
        await harness.flush()
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1)])
    }

    @Test func nothingIsSentAtOrAfterTheCutoff() async throws {
        let harness = try ReportHarness()
        harness.computer.answer = { _ in .notSent }
        harness.queue.setCutoff(harness.clock.now + .seconds(25))
        try harness.usage()
        await harness.advance(10)
        await harness.advance(10)
        #expect(harness.computer.sent.count == 2)
        await harness.advance(5)
        #expect(harness.ends == [.cutoff])
        await harness.advance(60)
        harness.queue.resume()
        await harness.flush()
        #expect(harness.computer.sent.count == 2)
    }

    @Test func closingAndAnEndedComputerVetoEveryLaterWrite() async throws {
        for veto in ["close", "computerEnded"] {
            let harness = try ReportHarness()
            harness.queue.pause()
            try harness.usage()
            await harness.advance(10)
            let waiter = Task { @MainActor in
                await harness.queue.awaitAcknowledged(throughSeq: 1, deadline: harness.clock.now + .seconds(15))
            }
            await harness.yield()
            if veto == "close" { harness.queue.close() } else { harness.queue.computerEnded() }
            #expect(await waiter.value == false)
            harness.queue.resume()
            harness.queue.beginFinal()
            await harness.advance(60)
            #expect(harness.computer.sent.isEmpty)
            #expect(harness.ends == [veto == "close" ? .closed : .computerEnded])
        }
    }

    @Test func overflowingTheBudgetEndsLocallyIncompleteWithoutEvictingAcceptedReports() async throws {
        let budget = CallPayloadBudget(limit: CallPayloadAmount(bytes: 4_000, batches: 3, ledgerEntries: 16))
        let harness = try ReportHarness(budget: budget)
        harness.queue.pause()
        try harness.usage(1)
        await harness.advance(10)
        try harness.usage(2)
        await harness.advance(10)
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1, 2])

        var results: [CallReportQueue.Admission] = []
        for tokens in 3...40 { results.append(try harness.usage(UInt64(tokens), padding: 100)) }
        #expect(results.contains(.locallyIncomplete(.budgetOverflow)))
        #expect(harness.incompletes == [.budgetOverflow])
        #expect(harness.queue.unacknowledgedSeqsForTesting == [1, 2])

        // Accepted reports still drain, and the final carries only them.
        harness.queue.beginFinal()
        harness.queue.resume()
        await harness.flush()
        let final = try #require(harness.computer.finalSends.first)
        let finalSeqs = try harness.reports(in: final).map(\.seq)
        #expect(finalSeqs.first == 1)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test func unacknowledgedBatchesAreCappedAtTheBudgetsThousandTwentyFour() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        for tokens in 1...1_023 {
            try harness.usage(UInt64(tokens))
            harness.clock.advance(by: .seconds(10))
        }
        #expect(harness.queue.unacknowledgedSeqsForTesting.count == 1_023)
        // The pending report counts as the 1024th batch.
        #expect(try harness.usage(1_024) == .accepted)
        #expect(try harness.usage(1_025) == .accepted)
        harness.clock.advance(by: .seconds(10))
        #expect(harness.queue.unacknowledgedSeqsForTesting.count == 1_024)
        #expect(try harness.usage(1_026) == .locallyIncomplete(.budgetOverflow))
        #expect(harness.queue.unacknowledgedSeqsForTesting.count == 1_024)
    }
}

// MARK: - Hand-off seam

extension CallReportQueueTests {
    @Test func aCutFreezesItsPersonLinesAndReturnsTheHighWaterSeq() async throws {
        let harness = try ReportHarness()
        harness.computer.manual = true
        try harness.finish("A", start: 1)
        _ = harness.queue.holdPersonLines(after: 3)
        try harness.usage()
        #expect(harness.queue.freezeForHandOff(cut: 3) == 1)
        await harness.yield()
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1)])

        // Still in flight and unacknowledged: the same debt.
        #expect(harness.queue.freezeForHandOff(cut: 3) == 1)

        let deadline = harness.clock.now + .seconds(15)
        let waiter = Task { @MainActor in
            await harness.queue.awaitAcknowledged(throughSeq: 1, deadline: deadline)
        }
        await harness.yield()
        harness.computer.completeNext(ReportComputerFake.acknowledging(harness.computer.sent[0], callID: ReportHarness.callID))
        #expect(await waiter.value)
        #expect(await harness.queue.awaitAcknowledged(throughSeq: 1, deadline: deadline))
        #expect(harness.queue.freezeForHandOff(cut: 3) == nil)
    }

    @Test func aCutWithoutPersonLinesHasNoDebtAndFreezesNothing() async throws {
        let harness = try ReportHarness()
        try harness.usage()
        try harness.finish("reply", speaker: .voice, start: 1)
        #expect(harness.queue.freezeForHandOff(cut: 5) == nil)
        #expect(harness.queue.unacknowledgedSeqsForTesting.isEmpty)
    }

    @Test func awaitingAcknowledgementGivesUpAtItsDeadline() async throws {
        let harness = try ReportHarness()
        harness.computer.answer = { _ in .notSent }
        try harness.finish("A", start: 1)
        let highWater = try #require(harness.queue.freezeForHandOff(cut: 2))
        await harness.flush()
        let deadline = harness.clock.now + .seconds(15)
        let waiter = Task { @MainActor in
            await harness.queue.awaitAcknowledged(throughSeq: highWater, deadline: deadline)
        }
        await harness.yield()
        harness.clock.advance(by: .milliseconds(14_999))
        await harness.yield()
        harness.clock.advance(by: .milliseconds(1))
        #expect(await waiter.value == false)
        #expect(harness.queue.end == nil)
    }

    @Test func postCutPersonLinesAreHeldWhileUsageVoiceAndSaidIDsFlow() async throws {
        let harness = try ReportHarness()
        _ = harness.queue.holdPersonLines(after: 5)
        try harness.finish("before", start: 3)
        try harness.finish("after", start: 7)
        try harness.finish("reply", speaker: .voice, start: 8)
        try harness.usage()
        try harness.queue.admitSaid("say-1", reservation: harness.reserve())
        #expect(harness.queue.heldLineCountForTesting == 1)

        await harness.advance(10)
        let sent = try harness.sentReports()
        #expect(sent.map(\.lines) == [["before", "reply"]])
        #expect(sent.first?.usageCount == 1)
        #expect(sent.first?.said == ["say-1"])
        #expect(harness.budget.used(by: .heldPersonLines).bytes > 0)

        harness.queue.beginFinal()
        await harness.flush()
        let final = try #require(harness.computer.finalSends.first)
        #expect(try harness.reports(in: final).map(\.lines) == [["after"]])
        #expect(try harness.reports(in: final).map(\.seq) == [2])
    }

    @Test func eachQueuedHandOffKeepsItsOwnCut() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        let first = harness.queue.holdPersonLines(after: 5)
        let second = harness.queue.holdPersonLines(after: 10)
        try harness.finish("between", start: 7)
        try harness.finish("later", start: 12)
        #expect(harness.queue.heldLineCountForTesting == 2)

        harness.queue.releaseHold(first)
        #expect(harness.queue.heldLineCountForTesting == 1)
        #expect(harness.queue.freezeForHandOff(cut: 10) == 1)

        harness.queue.releaseHold(second)
        #expect(harness.queue.heldLineCountForTesting == 0)
        await harness.advance(10)
        harness.queue.resume()
        await harness.flush()
        #expect(try harness.sentReports().map(\.lines) == [["between"], ["later"]])
    }

    @Test func releasingAnEarlierHoldNeverReleasesALaterOnesLines() async throws {
        let harness = try ReportHarness()
        let first = harness.queue.holdPersonLines(after: 5)
        _ = harness.queue.holdPersonLines(after: 10)
        try harness.finish("later", start: 12)
        harness.queue.releaseHold(first)
        harness.queue.releaseHold(first)
        await harness.advance(10)
        #expect(harness.computer.sent.isEmpty)
        #expect(harness.queue.heldLineCountForTesting == 1)
    }
}

// MARK: - Final

extension CallReportQueueTests {
    @Test func theFinalCarriesEveryUnacknowledgedReportInOrderWithoutCallIDs() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        try harness.finish("A", start: 1)
        await harness.advance(10)
        try harness.usage()
        harness.queue.beginFinal()
        harness.queue.resume()
        await harness.flush()

        #expect(harness.computer.reportSends.isEmpty)
        let final = try #require(harness.computer.finalSends.first)
        let reports = try harness.reports(in: final)
        #expect(reports.map(\.seq) == [1, 2])
        #expect(reports.allSatisfy { !$0.hasCallID })
        #expect(reports.map(\.lines) == [["A"], []])
        #expect(final.encodedBytes == harness.queue.finalPredictedBytesForTesting)
        #expect(try encoded(final).count == final.encodedBytes)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test func anEmptyFinalIsValid() async throws {
        let harness = try ReportHarness()
        harness.queue.beginFinal()
        await harness.flush()
        let final = try #require(harness.computer.finalSends.first)
        #expect(try harness.reports(in: final).isEmpty)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test func theFinalIncludesTheInFlightHeadAndIgnoresItsLateCompletion() async throws {
        let harness = try ReportHarness()
        harness.computer.manual = true
        try harness.usage(1)
        harness.clock.advance(by: .seconds(10))
        await harness.yield()
        try harness.usage(2)
        harness.clock.advance(by: .seconds(10))
        await harness.yield()
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1)])

        harness.queue.beginFinal()
        await harness.yield()
        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1), .final])
        #expect(harness.queue.finalMayHaveLeft)
        let final = try #require(harness.queue.finalForTesting)
        #expect(try harness.reports(in: final).map(\.seq) == [1, 2])

        // The late acknowledgement of seq 1 changes nothing and starts no send.
        harness.computer.completeNext(ReportComputerFake.acknowledging(harness.computer.sent[0], callID: ReportHarness.callID))
        await harness.yield()
        #expect(harness.computer.sent.count == 2)
        #expect(try encoded(#require(harness.queue.finalForTesting)) == encoded(final))

        harness.computer.completeNext(ReportComputerFake.acknowledging(final, callID: ReportHarness.callID))
        await harness.yield()
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
        await harness.advance(60)
        #expect(harness.computer.sent.count == 2)
    }

    static let keptFinalAnswers: [String: CallReportOutcome] = [
        "ackedSeq": .reply(Data(#"{"acked_seq":1}"#.utf8)),
        "otherCall": .reply(Data(#"{"call_id":"another-call","status":"ended"}"#.utf8)),
        "notEnded": .reply(Data(#"{"call_id":"synthetic-report-call","status":"active"}"#.utf8)),
        "malformed": .malformedReply,
        "transient": .refused(.transient),
    ]

    @Test(arguments: ["ackedSeq", "otherCall", "notEnded", "malformed", "transient"])
    func anUnacknowledgedFinalIsResentIdenticallyOncePerTick(_ name: String) async throws {
        let harness = try ReportHarness()
        let kept = try #require(Self.keptFinalAnswers[name])
        harness.computer.answer = { _ in kept }
        try harness.usage()
        harness.queue.beginFinal()
        await harness.flush()
        #expect(harness.computer.finalSends.count == 1)
        await harness.advance(9.999)
        #expect(harness.computer.finalSends.count == 1)
        await harness.advance(0.001)
        #expect(harness.computer.finalSends.count == 2)
        await harness.advance(10)
        #expect(harness.computer.finalSends.count == 3)
        #expect(harness.computer.reportSends.isEmpty)
        #expect(Set(try harness.computer.sent.map(encoded)).count == 1)
        #expect(harness.ends.isEmpty)

        harness.computer.answer = { ReportComputerFake.acknowledging($0, callID: ReportHarness.callID) }
        await harness.advance(10)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
        #expect(harness.computer.finalSends.count == 4)
    }

    @Test func aPersistentlyUnknownFinalIsReadBackThenResentEachTick() async throws {
        let harness = try ReportHarness()
        var sends = 0
        harness.computer.answer = { _ in
            sends += 1
            return .lost(effect: "final-effect-\(sends)")
        }
        harness.queue.beginFinal()
        await harness.flush()
        await harness.advance(10)
        await harness.advance(10)
        #expect(harness.computer.finalSends.count == 3)
        #expect(harness.computer.lookups == ["final-effect-1", "final-effect-2"])

        // Reconciled before any resend: the read-back finds the ended answer.
        harness.computer.lookupAnswer = { request, _ in
            ReportComputerFake.acknowledging(request, callID: ReportHarness.callID)
        }
        await harness.advance(10)
        #expect(harness.computer.finalSends.count == 3)
        #expect(harness.computer.lookups.count == 3)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test(arguments: [GeminiCallWire.Refusal.RefusalClass.permanent, nil, .unknown("unlisted")])
    func aRefusedFinalEndsRetries(_ refusalClass: GeminiCallWire.Refusal.RefusalClass?) async throws {
        let harness = try ReportHarness()
        harness.computer.answer = { _ in .refused(refusalClass) }
        try harness.usage()
        harness.queue.beginFinal()
        await harness.advance(60)
        #expect(harness.computer.finalSends.count == 1)
        #expect(harness.ends == [.finalRefused])
    }

    @Test func theComputersFailureCodeOnTheEndedAnswerIsPassedOn() async throws {
        let harness = try ReportHarness()
        harness.computer.answer = { _ in
            .reply(Data(#"{"call_id":"synthetic-report-call","status":"ended","failure":{"code":"spend_limit_reached"}}"#.utf8))
        }
        harness.queue.beginFinal()
        await harness.flush()
        #expect(harness.ends == [.finalAcknowledged(failureCode: "spend_limit_reached")])
    }

    @Test func moreThanSixtyFourReportsDrainOldestFirstUntilTheFinalFits() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        for tokens in 1...66 {
            try harness.usage(UInt64(tokens))
            harness.clock.advance(by: .seconds(10))
        }
        harness.queue.beginFinal()
        #expect(harness.queue.finalForTesting == nil)
        harness.queue.resume()
        await harness.flush()

        #expect(harness.computer.sent.map(\.kind) == [.report(seq: 1), .report(seq: 2), .final])
        let final = try #require(harness.computer.finalSends.first)
        #expect(try harness.reports(in: final).map(\.seq) == Array(3...66))
    }

    @Test func moreThanAMebibyteOfPostCutUsageDrainsAndAFittingFinalIsSent() async throws {
        let harness = try ReportHarness()
        harness.queue.pause()
        try harness.finish("before the cut", start: 1)
        _ = harness.queue.holdPersonLines(after: 2)
        // Sixty usage events of about 20 KB each: about 1.2 MB, never settled.
        for tokens in 1...60 { try harness.usage(UInt64(tokens), padding: 20_000) }
        harness.queue.beginFinal()
        let outstanding = harness.queue.unacknowledgedSeqsForTesting
        #expect(outstanding.count > 4)
        #expect(harness.queue.finalForTesting == nil)

        harness.queue.resume()
        await harness.flush()
        let ordinary = try harness.sentReports()
        #expect(!ordinary.isEmpty)
        #expect(ordinary.map(\.seq) == Array(1...UInt64(ordinary.count)))
        let final = try #require(harness.computer.finalSends.first)
        #expect(final.encodedBytes <= GeminiCallWire.endByteLimit)
        let finalReports = try harness.reports(in: final)
        let lastSeq = try #require(outstanding.last)
        #expect(finalReports.map(\.seq) == Array(UInt64(ordinary.count + 1)...lastSeq))
        let drainedUsage: Int = ordinary.map(\.usageCount).reduce(0, +)
        let finalUsage: Int = finalReports.map(\.usageCount).reduce(0, +)
        #expect(drainedUsage + finalUsage == 60)
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test func heldLinesThatCannotFitTheFinalEndWithoutAFinalAtTheCutoff() async throws {
        let harness = try ReportHarness()
        _ = harness.queue.holdPersonLines(after: 1)
        for index in 0..<70 {
            try harness.finish(String(repeating: "\(index % 10)", count: 16_000), start: UInt64(10 + index))
        }
        try harness.usage()
        harness.queue.setCutoff(harness.clock.now + .seconds(30))
        harness.queue.beginFinal()
        await harness.flush()
        // The usage report drains; no ordinary report carries a held line.
        #expect(try harness.sentReports().allSatisfy { $0.lines.isEmpty })
        #expect(harness.computer.finalSends.isEmpty)

        await harness.advance(30)
        #expect(harness.ends == [.unresolvedHandOffAtCutoff])
        #expect(harness.computer.finalSends.isEmpty)
    }

    @Test func heldLinesReleasedBeforeTheCutoffDrainAndTheFinalIsSent() async throws {
        let harness = try ReportHarness()
        let hold = harness.queue.holdPersonLines(after: 1)
        for index in 0..<70 {
            try harness.finish(String(repeating: "\(index % 10)", count: 16_000), start: UInt64(10 + index))
        }
        harness.queue.setCutoff(harness.clock.now + .seconds(30))
        harness.queue.beginFinal()
        await harness.flush()
        #expect(harness.computer.sent.isEmpty)

        harness.queue.releaseHold(hold)
        await harness.flush()
        #expect(!harness.computer.reportSends.isEmpty)
        let final = try #require(harness.computer.finalSends.first)
        let lines = try harness.sentReports().flatMap(\.lines) + harness.reports(in: final).flatMap(\.lines)
        #expect(lines.count == 70)
        #expect(lines.map(\.first) == (0..<70).map { Character("\($0 % 10)") })
        #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
    }

    @Test func anUnsentFinalWaitsInMemoryForRestoredConnectivityUntilTheCutoff() async throws {
        for restoreAfter in [20.0, 40.0] {
            let harness = try ReportHarness()
            harness.queue.pause()
            try harness.usage()
            harness.queue.setCutoff(harness.clock.now + .seconds(30))
            harness.queue.beginFinal()
            await harness.advance(restoreAfter)
            harness.queue.resume()
            await harness.flush()
            if restoreAfter < 30 {
                #expect(harness.computer.finalSends.count == 1)
                #expect(harness.ends == [.finalAcknowledged(failureCode: nil)])
            } else {
                #expect(harness.computer.sent.isEmpty)
                #expect(harness.ends == [.cutoff])
            }
        }
    }
}
