import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct ThinkingStateTests {
    @Test func onlyAnIdleTurnStartingSendGetsAShot() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "steer", busy: true))
        #expect(state.phase == .idle)
        #expect(state.presentation == .hidden)
        state.receive(.send(id: "turn", busy: false))
        #expect(state.phase == .sending)
        #expect(state.presentation == .shotAndBud)
        state.receive(.send(id: "second", busy: false))
        #expect(state.messageID == "turn")
    }

    @Test func receiptsAndFirstWordsAreFencedByMessageIdentity() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "turn", busy: false))
        state.receive(.accepted(id: "old", at: 1))
        #expect(state.phase == .sending)
        state.receive(.accepted(id: "turn", at: 2))
        #expect(state.phase == .accepted)
        #expect(state.presentation == .formed)
        state.receive(.firstWords(id: "old"))
        #expect(state.phase == .accepted)
        state.receive(.firstWords(id: "turn"))
        #expect(state.phase == .folding)
        state.receive(.folded(id: "old"))
        #expect(state.phase == .folding)
        state.receive(.folded(id: "turn"))
        #expect(state.phase == .idle)
        #expect(state.messageID == nil)
    }

    @Test func wordsMayBeatTheReceiptAndLateReceiptsCannotReopenTheBubble() {
        var state = ThinkingState()
        state.receive(.send(id: "turn", busy: false))
        state.receive(.firstWords(id: "turn"))
        state.receive(.accepted(id: "turn", at: 5))
        #expect(state.phase == .folding)
        state.receive(.folded(id: "turn"))
        state.receive(.accepted(id: "turn", at: 6))
        #expect(state.phase == .idle)
    }

    @Test func aNewTurnCanInterruptThePreviousFoldWithoutAnOldCompletionClearingIt() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "first", busy: false))
        state.receive(.firstWords(id: "first"))
        state.receive(.send(id: "next", busy: false))
        state.receive(.folded(id: "first"))
        #expect(state.phase == .sending)
        #expect(state.messageID == "next")
        #expect(state.presentation == .shotAndBud)
    }

    @Test func failuresFoldBeforeAndAfterAcceptance() {
        for accepted in [false, true] {
            var state = ThinkingState()
            state.receive(.send(id: "turn", busy: false))
            if accepted { state.receive(.accepted(id: "turn", at: 1)) }
            state.receive(.failed(id: "turn"))
            #expect(state.phase == .folding)
        }
    }

    @Test func timeoutStartsAtAcceptanceNotAtTheTap() {
        var state = ThinkingState()
        state.receive(.send(id: "turn", busy: false))
        state.receive(.timeout(at: 500))
        #expect(state.phase == .sending)
        state.receive(.accepted(id: "turn", at: 501))
        state.receive(.timeout(at: 620.999))
        #expect(state.phase == .accepted)
        state.receive(.timeout(at: 621))
        #expect(state.phase == .folding)
    }

    @Test func leavingStopsTheMotionAndReturningNeverReplaysTheShot() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "turn", busy: false))
        state.receive(.visibility(false))
        #expect(state.presentation == .hidden)
        state.receive(.visibility(true))
        #expect(state.presentation == .formed)
        state.receive(.visibility(false))
        state.receive(.accepted(id: "turn", at: 10))
        state.receive(.visibility(true))
        #expect(state.presentation == .formed)
    }

    /// Scrolling away from the newest message hides the cloud, but the wait
    /// goes on; coming back shows it formed, never the send's shot again. A
    /// run that ends meanwhile still folds.
    @Test func scrollingAwayHidesTheCloudWithoutEndingTheWait() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "turn", busy: false))
        state.receive(.away(true))
        #expect(state.presentation == .hidden)
        state.receive(.accepted(id: "turn", at: 10))
        #expect(state.phase == .accepted)
        state.receive(.away(false))
        #expect(state.presentation == .formed)
        state.receive(.away(true))
        state.receive(.firstWords(id: "turn"))
        #expect(state.phase == .folding)
        state.receive(.folded(id: "turn"))
        state.receive(.away(false))
        #expect(state.presentation == .hidden)
    }

    /// The cloud folds at the reply's first words, whatever the chat's level;
    /// from then on the chat's working line says the Alfonso works.
    @Test func theCloudFoldsAtTheFirstWords() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.send(id: "turn", busy: false))
        state.receive(.accepted(id: "turn", at: 1))
        #expect(state.presentation == .formed)
        state.receive(.firstWords(id: "turn"))
        #expect(state.phase == .folding)
        state.receive(.folded(id: "turn"))
        #expect(state.phase == .idle)
    }

    @Test func reduceMotionUsesOnlyAGlowAndChangingItCannotReplaySend() {
        var state = ThinkingState()
        state.receive(.visibility(true))
        state.receive(.reduceMotion(true))
        state.receive(.send(id: "turn", busy: false))
        #expect(state.presentation == .glow)
        state.receive(.accepted(id: "turn", at: 1))
        #expect(state.presentation == .glow)
        state.receive(.reduceMotion(false))
        #expect(state.presentation == .formed)
        state.receive(.reduceMotion(true))
        state.receive(.firstWords(id: "turn"))
        #expect(state.phase == .folding)
    }
}

struct ThinkingLatencyTests {
    @Test func defaultClampAndConnectionIsolation() {
        var history = ThinkingLatencyHistory()
        #expect(history.expected(connection: "local") == 0.6)
        history.record(0.01, connection: "local")
        history.record(5, connection: "relay")
        #expect(history.expected(connection: "local") == 0.25)
        #expect(history.expected(connection: "relay") == 3)
        #expect(history.expected(connection: "direct") == 0.6)
    }

    @Test func medianUsesBothMiddleValuesAndOnlyTheLastTwentyReceipts() {
        var history = ThinkingLatencyHistory()
        for value in [0.3, 1.1, 0.7] { history.record(value, connection: "local") }
        #expect(history.expected(connection: "local") == 0.7)
        history.record(0.9, connection: "local")
        #expect(abs(history.expected(connection: "local") - 0.8) < 0.0001)
        for _ in 0..<20 { history.record(1.4, connection: "local") }
        #expect(history.samples["local"]?.count == 20)
        #expect(history.expected(connection: "local") == 1.4)
        history.record(.nan, connection: "local")
        history.record(.infinity, connection: "local")
        history.record(-1, connection: "local")
        #expect(history.samples["local"]?.count == 20)
        #expect(history.expected(connection: "local") == 1.4)
    }

    @MainActor @Test func samplesSurviveReopeningAppDefaults() throws {
        let name = "thinking-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ThinkingLatencyStore(defaults: defaults)
        store.record(0.4, connection: "local")
        store.record(1.2, connection: "local")
        let reopened = ThinkingLatencyStore(defaults: defaults)
        #expect(abs(reopened.expected(connection: "local") - 0.8) < 0.0001)
        #expect(reopened.expected(connection: "relay") == 0.6)
    }
}
