import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Synthetic transcript events only; no identifiers from real vendor sessions.
struct GeminiTranscriptTests {
    static let user = #""user""#
    static let model = #""model""#
    static let null = "null"

    /// A decoder and assembler fed in delivery order, like the call owner.
    struct Call {
        let budget: CallPayloadBudget
        var decoder: GeminiEventDecoder
        var assembler: GeminiTranscriptAssembler
        var resolutions: [GeminiTranscriptResolution] = []
        var overflow: CallPayloadOverflow?
        var nextTool = 0

        init(budget: CallPayloadBudget = CallPayloadBudget(), interactionID: String = "example-gemini-interaction") {
            self.budget = budget
            decoder = GeminiEventDecoder(callID: "example-gemini-call", interactionID: interactionID, budget: budget)
            assembler = GeminiTranscriptAssembler(budget: budget)
        }

        @discardableResult
        mutating func send(_ json: String) throws -> GeminiEvent {
            guard case let .event(event) = decoder.decode(try GeminiRawMessage.capture(Data(json.utf8), budget: budget))
            else { throw CallsStrictReply.malformed }
            let update = assembler.apply(event)
            resolutions += update.resolutions
            overflow = overflow ?? update.overflow
            return event
        }

        private func member(_ name: String, _ json: String?) -> String {
            json.map { #","\#(name)":\#($0)"# } ?? ""
        }

        @discardableResult
        mutating func start(_ id: String, source: String? = nil) throws -> UInt64 {
            try send(#"{"event_type":"output.transcript.start","transcript_id":\#(GeminiTranscriptTests.quoted(id))\#(member("source", source))}"#)
                .ordinal
        }

        mutating func delta(_ id: String, _ text: String, type: String? = #""final""#, source: String? = nil) throws {
            try send(#"{"event_type":"output.transcript.delta","transcript_id":\#(GeminiTranscriptTests.quoted(id)),"text":\#(GeminiTranscriptTests.quoted(text))\#(member("transcription_type", type))\#(member("source", source))}"#)
        }

        mutating func stop(_ id: String, source: String? = nil) throws {
            try send(#"{"event_type":"output.transcript.stop","transcript_id":\#(GeminiTranscriptTests.quoted(id))\#(member("source", source))}"#)
        }

        /// A hand_off function call; its ordinal is the hand-off's cut.
        mutating func handOff() throws -> UInt64 {
            nextTool += 1
            return try send(#"{"event_type":"function_call","call_id":"h\#(nextTool)","name":"hand_off","arguments":{}}"#)
                .ordinal
        }

        mutating func replacePeer() {
            let update = assembler.replacePeer()
            resolutions += update.resolutions
        }

        var lines: [GeminiTranscriptLine] {
            resolutions.compactMap { if case let .line(line) = $0 { line } else { nil } }
        }

        var spoken: [String] { lines.map { "\($0.speaker.rawValue): \($0.text)" } }

        var damaged: [(UInt64, Bool)] {
            resolutions.compactMap { if case let .damaged(ordinal, taints) = $0 { (ordinal, taints) } else { nil } }
        }
    }

    static func quoted(_ text: String) -> String {
        String(decoding: (try? FedJSONValue.string(text).jsonData()) ?? Data(), as: UTF8.self)
    }

    static func lineID(_ id: String, _ chunk: Int) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() + "-\(chunk)"
    }

    // MARK: Attribution

    @Test func aSourceStatedOnlyOnStartIsReported() throws {
        var call = Call()
        let started = try call.start("t1", source: Self.user)
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1")
        #expect(call.spoken == ["person: Book Thursday."])
        #expect(call.lines.first?.startOrdinal == started)
        #expect(call.lines.first?.chunks.map(\.lineID) == [Self.lineID("t1", 0)])
        #expect(call.assembler.taints.isEmpty)
    }

    @Test func aSourceStatedOnlyOnStopIsReported() throws {
        var call = Call()
        try call.start("t1")
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1", source: Self.user)
        #expect(call.spoken == ["person: Book Thursday."])
    }

    @Test func nullOnStopAfterUserOnStartIsReported() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book ", source: Self.null)
        try call.delta("t1", "Thursday.")
        try call.stop("t1", source: Self.null)
        #expect(call.spoken == ["person: Book Thursday."])
    }

    @Test func modelSpeechIsAVoiceLine() throws {
        var call = Call()
        try call.start("m1", source: Self.model)
        try call.delta("m1", "Sure.")
        try call.stop("m1", source: Self.null)
        #expect(call.spoken == ["voice: Sure."])
    }

    @Test func aLineWithNoSourceAnywhereIsPermanentDamage() throws {
        var call = Call()
        let started = try call.start("t1")
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1")
        let cut = try call.handOff()
        #expect(call.lines.isEmpty)
        #expect(call.damaged.map(\.0) == [started])
        #expect(call.damaged.map(\.1) == [true])
        #expect(call.assembler.taintsHandOff(cut: cut))
    }

    @Test func anUnknownSourceStringIsPermanentDamage() throws {
        var call = Call()
        let started = try call.start("t1", source: #""narrator""#)
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1", source: Self.user)
        #expect(call.lines.isEmpty)
        // Resolved once, when the damage happened; later events add nothing.
        #expect(call.damaged.map(\.0) == [started])
        #expect(call.assembler.taintsHandOff(cut: try call.handOff()))
    }

    @Test func aConflictingStopDamagesTheLineAndTaintsTheHandOffWhoseCutIncludesIt() throws {
        var call = Call()
        try call.start("t1", source: Self.model)
        try call.delta("t1", "Book Thursday.")
        let cut = try call.handOff()
        #expect(call.assembler.openLines(startedBefore: cut).count == 1)
        try call.stop("t1", source: Self.user)
        #expect(call.lines.isEmpty)
        #expect(call.assembler.taintsHandOff(cut: cut))
    }

    @Test func aConsistentModelStopAfterAHandOffLeavesItUntainted() throws {
        var call = Call()
        try call.start("t1", source: Self.model)
        try call.delta("t1", "Passing that on.")
        let cut = try call.handOff()
        try call.stop("t1", source: Self.model)
        #expect(call.spoken == ["voice: Passing that on."])
        #expect(!call.assembler.taintsHandOff(cut: cut))
    }

    @Test func interleavedSpeakersStayApart() throws {
        var call = Call()
        let first = try call.start("a", source: Self.user)
        let second = try call.start("b", source: Self.model)
        try call.delta("a", "Hello ")
        try call.delta("b", "Hi ")
        try call.delta("a", "there.")
        try call.delta("b", "back.")
        try call.stop("b")
        #expect(call.assembler.openLines == [.init(startOrdinal: first, mayBePerson: true)])
        try call.stop("a")
        #expect(call.spoken == ["voice: Hi back.", "person: Hello there."])
        #expect(call.lines.map(\.startOrdinal) == [second, first])
    }

    @Test func aRepeatedStopAddsNothing() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Once.")
        try call.stop("t1")
        try call.stop("t1")
        try call.stop("t1", source: Self.user)
        #expect(call.spoken == ["person: Once."])
        #expect(call.resolutions.count == 1)
        #expect(call.assembler.taints.isEmpty)
    }

    @Test func aStopByItselfIsNeverALine() throws {
        var call = Call()
        try call.stop("t1", source: Self.user)
        #expect(call.lines.isEmpty)
        #expect(call.damaged.map(\.1) == [true])
    }

    @Test func onlyFinalDeltasAreReported() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Bo", type: #""interim""#)
        try call.delta("t1", "Book ")
        try call.delta("t1", "Thur", type: #""interim""#)
        try call.delta("t1", "Thursday.")
        try call.stop("t1")
        #expect(call.spoken == ["person: Book Thursday."])
    }

    @Test func interimTextWithoutAnyFinalTextIsIncomplete() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book", type: #""interim""#)
        try call.stop("t1")
        #expect(call.lines.isEmpty)
        #expect(call.damaged.map(\.1) == [true])
    }

    @Test(arguments: [nil, #""partial""#, "5"])
    func aDeltaWithoutAKnownTranscriptionTypeDamagesTheLine(_ type: String?) throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book", type: type)
        try call.stop("t1")
        #expect(call.lines.isEmpty)
        #expect(call.damaged.count == 1)
    }

    @Test func twoIDsWithEqualTextAreTwoLines() throws {
        var call = Call()
        for id in ["t1", "t2"] {
            try call.start(id, source: Self.user)
            try call.delta(id, "Yes.")
            try call.stop(id)
        }
        #expect(call.spoken == ["person: Yes.", "person: Yes."])
        #expect(call.lines.flatMap(\.chunks).map(\.lineID) == [Self.lineID("t1", 0), Self.lineID("t2", 0)])
    }

    @Test func transcriptIDsCompareByTheirUTF8Bytes() throws {
        var call = Call()
        for id in ["caf\u{E9}", "cafe\u{301}"] {
            try call.start(id, source: Self.user)
            try call.delta(id, "Yes.")
            try call.stop(id)
        }
        #expect(call.lines.count == 2)
        #expect(call.lines.flatMap(\.chunks).map(\.lineID)
            == [Self.lineID("caf\u{E9}", 0), Self.lineID("cafe\u{301}", 0)])
    }

    // MARK: Peers, replays and identity

    @Test func anExactReplayOnAReplacementPeerIsSuppressed() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1")
        call.replacePeer()
        let replay = try call.start("t1", source: Self.user)
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1")
        #expect(call.spoken == ["person: Book Thursday."])
        #expect(call.resolutions.last.map(\.startOrdinal) == replay)
        #expect(call.assembler.taints.isEmpty)
    }

    @Test func aConflictingReuseOfAFinishedIDTaintsHandOffs() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book Thursday and Friday.")
        try call.stop("t1")
        call.replacePeer()
        let reuse = try call.start("t1", source: Self.user)
        try call.delta("t1", "Book Thursday")
        try call.stop("t1")
        #expect(call.spoken == ["person: Book Thursday and Friday."])
        #expect(call.assembler.taints.first == reuse)
    }

    @Test func peerReplacementDamagesOpenLinesWithoutSplicingTheirContinuation() throws {
        var call = Call()
        let person = try call.start("p", source: Self.user)
        try call.delta("p", "Book ")
        let voice = try call.start("v", source: Self.model)
        try call.delta("v", "Let me ")
        call.replacePeer()
        #expect(call.damaged.map(\.0) == [person, voice])
        #expect(call.damaged.map(\.1) == [true, false])
        #expect(call.assembler.taints.first == person)

        try call.delta("p", "Thursday.")
        try call.stop("p")
        try call.delta("v", "check.")
        try call.stop("v")
        #expect(call.lines.isEmpty)
        #expect(call.resolutions.count == 2)
    }

    @Test func aMismatchedInteractionDamagesOpenPersonLines() throws {
        var call = Call()
        let started = try call.start("t1", source: Self.user)
        try call.delta("t1", "Book ")
        try call.send(#"{"event_type":"output.transcript.delta","interaction_id":"another-interaction","transcript_id":"t1","transcription_type":"final","text":"Thursday."}"#)
        #expect(call.lines.isEmpty)
        #expect(call.damaged.map(\.0) == [started])
        #expect(call.assembler.taints.first == started)
    }

    @Test func anEventWithoutAnIDTaintsUnlessTheModelIsSpeaking() throws {
        var call = Call()
        try call.send(#"{"event_type":"output.transcript.delta","source":"model","transcription_type":"final","text":"x"}"#)
        #expect(call.assembler.taints.isEmpty)
        let unattributed = try call.send(
            #"{"event_type":"output.transcript.delta","transcript_id":5,"transcription_type":"final","text":"x"}"#).ordinal
        #expect(call.assembler.taints.first == unattributed)
        #expect(call.resolutions.isEmpty)
    }

    @Test func aMalformedMemberDamagesTheLine() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.send(#"{"event_type":"output.transcript.delta","transcript_id":"t1","transcription_type":"final","text":7}"#)
        try call.delta("t1", "Thursday.")
        try call.stop("t1")
        #expect(call.lines.isEmpty)
        #expect(call.damaged.count == 1)
    }

    @Test func aDamagedLineAfterACutLeavesThatHandOffAlone() throws {
        var call = Call()
        let first = try call.handOff()
        let damaged = try call.start("t1")
        try call.delta("t1", "Book Thursday.")
        try call.stop("t1")
        let second = try call.handOff()
        #expect(call.assembler.taints.first == damaged)
        #expect(!call.assembler.taintsHandOff(cut: first))
        #expect(call.assembler.taintsHandOff(cut: second))
    }

    // A prior intact line A, an unattributed line B, hand-off 1, a reconnect,
    // an intact line C and hand-off 2: only A and C are reported, and both
    // hand-offs are tainted.
    @Test func damageTaintsEveryLaterHandOffAcrossAReconnect() throws {
        var call = Call()
        try call.start("a", source: Self.user)
        try call.delta("a", "Line A.")
        try call.stop("a")
        try call.start("b")
        try call.delta("b", "Line B.")
        try call.stop("b")
        let first = try call.handOff()
        call.replacePeer()
        try call.start("c", source: Self.user)
        try call.delta("c", "Line C.")
        try call.stop("c")
        let second = try call.handOff()
        #expect(call.spoken == ["person: Line A.", "person: Line C."])
        #expect(call.assembler.taintsHandOff(cut: first))
        #expect(call.assembler.taintsHandOff(cut: second))
    }

    @Test func openLinesReportWhetherTheyMayBeThePerson() throws {
        var call = Call()
        let undecided = try call.start("u")
        let voice = try call.start("v", source: Self.model)
        let person = try call.start("p", source: Self.user)
        let cut = try call.handOff()
        try call.start("later", source: Self.user)
        #expect(call.assembler.openLines(startedBefore: cut) == [
            .init(startOrdinal: undecided, mayBePerson: true),
            .init(startOrdinal: voice, mayBePerson: false),
            .init(startOrdinal: person, mayBePerson: true),
        ])
        let ended = call.assembler.finish()
        #expect(ended.map(\.startOrdinal).count == 4)
        #expect(call.assembler.openLines.isEmpty)
        #expect(call.budget.used(by: .transcriptAssembly) == .zero)
    }

    // MARK: Chunks and budget

    @Test func longTextSplitsLosslesslyAtScalarBoundaries() throws {
        let id = try #require(GeminiTranscriptID("t1"))
        let text = String(repeating: "a", count: 16_383) + "\u{E9}" + String(repeating: "b", count: 16_384)
        let chunks = GeminiTranscriptAssembler.chunks(of: text, transcriptID: id, speaker: .person)
        #expect(chunks.map(\.text.utf8.count) == [16_383, 16_384, 2])
        #expect(chunks.map(\.lineID) == [Self.lineID("t1", 0), Self.lineID("t1", 1), Self.lineID("t1", 2)])
        #expect(Array(chunks.map(\.text).joined().unicodeScalars) == Array(text.unicodeScalars))
        #expect(GeminiTranscriptAssembler.chunks(of: String(repeating: "a", count: 16_384), transcriptID: id,
                                                 speaker: .voice).count == 1)
    }

    @Test func aFinishedLineHoldsOnlyItsTextAndIDInTheBudget() throws {
        var call = Call()
        try call.start("t1", source: Self.user)
        try call.delta("t1", "Book ")
        try call.delta("t1", "Thursday.")
        #expect(call.budget.used(by: .transcriptAssembly) == .bytes(2 + 14))
        try call.stop("t1")
        let line = try #require(call.lines.first)
        #expect(call.budget.amount(of: line.reservation) == .bytes(2 + 14))
        #expect(call.budget.used(by: .transcriptLedger) == CallPayloadAmount(bytes: 64, ledgerEntries: 1))
        #expect(call.budget.used(by: .decodedEvents) == .zero)
    }

    @Test func aLedgerThatCannotGrowOverflowsOnceAndDamagesTheLine() throws {
        let budget = CallPayloadBudget(limit: CallPayloadAmount(bytes: 4096, batches: 0, ledgerEntries: 1))
        var call = Call(budget: budget)
        try call.start("t1", source: Self.user)
        try call.delta("t1", "One.")
        try call.stop("t1")
        try call.start("t2", source: Self.user)
        try call.delta("t2", "Two.")
        try call.stop("t2")
        #expect(call.spoken == ["person: One."])
        #expect(call.overflow == CallPayloadOverflow(isFirst: true))
        #expect(call.damaged.map(\.1) == [true])
        #expect(budget.used(by: .transcriptLedger).ledgerEntries == 1)
    }
}
