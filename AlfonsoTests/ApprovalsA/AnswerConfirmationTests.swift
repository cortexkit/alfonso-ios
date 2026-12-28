import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Answering must take two taps.
///
/// The options sit close together on a phone, answering is irreversible, and an
/// agent acts on whatever arrives — so a mis-tap sends a decision the user never
/// made. These assert the ANSWER NEVER REACHED THE WIRE, not merely that the
/// flow reported something: an implementation that submits and then reports a
/// confirmation request would pass any weaker check.
@MainActor
struct AnswerConfirmationTests {

    /// A first tap sends nothing.
    @Test func theFirstTapDoesNotSubmit() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)

        #expect(client.persistCalls == 0, """
            the first tap reached the daemon: \(client.persistCalls) answer(s) sent \
            where none should have been
            """)
        #expect(model.isArmed("Ship now", requestID: "ask_1", expectedRevision: 1))
    }

    /// The second tap on the same answer sends it.
    @Test func theSecondTapSubmits() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)
        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)

        #expect(client.persistCalls == 1)
        #expect(client.lastAnswer == "Ship now")
    }

    /// Tapping a DIFFERENT option after arming one arms the new option instead
    /// of sending it. Changing your mind is the common case, and it must not be
    /// the thing that fires an answer.
    @Test func tappingAnotherOptionArmsItRatherThanSending() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)
        _ = await model.submitAnswer("Hold", requestID: "ask_1", expectedRevision: 1)

        #expect(client.persistCalls == 0, "changing option sent an answer")
        #expect(model.isArmed("Hold", requestID: "ask_1", expectedRevision: 1))
        #expect(model.isArmed("Ship now", requestID: "ask_1", expectedRevision: 1) == false)
    }

    /// An answer armed on one ask must not be live on another.
    ///
    /// One engine is shared by every ask detail, so without scoping, arming an
    /// answer on ask A and opening ask B would leave B one tap from sending A's
    /// wording — the exact accident this feature prevents.
    @Test func armingIsScopedToTheAskItWasArmedOn() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)
        _ = await model.submitAnswer("Ship now", requestID: "ask_2", expectedRevision: 1)

        #expect(client.persistCalls == 0, "an answer armed on one ask sent on another")
        #expect(model.isArmed("Ship now", requestID: "ask_2", expectedRevision: 1))
    }

    /// Leaving the screen discards the armed answer.
    @Test func disarmingClearsTheArmedAnswer() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)
        model.disarmAnswer()
        _ = await model.submitAnswer("Ship now", requestID: "ask_1", expectedRevision: 1)

        #expect(client.persistCalls == 0, """
            an answer armed before leaving the screen was still armed on return, \
            so a single tap submitted it
            """)
    }

    /// An empty answer arms nothing, so a stray tap on an empty field cannot
    /// leave the next tap primed to send whitespace.
    @Test func anEmptyAnswerArmsNothing() async {
        let client = CountingAskClient()
        let model = AskListViewModel(client: client)

        _ = await model.submitAnswer("   ", requestID: "ask_1", expectedRevision: 1)

        #expect(model.armedAnswer == nil)
        #expect(client.persistCalls == 0)
    }
}

/// Counts what actually reached the daemon.
@MainActor
private final class CountingAskClient: ManagementClient {
    var persistCalls = 0
    var lastAnswer: String?

    nonisolated func isOperationAvailable(_ method: String) async -> Bool { true }

    nonisolated func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await MainActor.run {
            if method == "ask.persist_answer" {
                persistCalls += 1
                lastAnswer = params["answer"] as? String
                return try JSONSerialization.data(withJSONObject: [
                    "requestId": params["requestID"] ?? "", "status": "recorded",
                ])
            }
            return try JSONSerialization.data(withJSONObject: ["asks": []])
        }
    }
}

/// The optional detail re-read must not put an error on a working screen.
///
/// Opening an ask re-reads that one record for freshness. On a device not
/// granted that read the refusal is identical every time, and the screen is
/// fully correct without it: every field came from the list, and answering is a
/// different operation. Reporting it made a red failure banner permanent on a
/// screen where nothing was wrong.
@MainActor
struct AskDetailReadFailureTests {

    /// A refusal this device can never overcome is not shown.
    @Test func aPermanentlyRefusedDetailReadIsNotReportedAsAFailure() async {
        let client = RefusingDetailClient(permanent: true)
        let model = AskListViewModel(client: client)

        _ = await model.loadDetail(requestID: "ask_1")

        #expect(model.status.message == nil, """
            a refusal the device can never overcome surfaced as a failure: \
            \(model.status.message ?? "")
            """)
    }

    /// A transient failure IS shown, because then the copy on screen really may
    /// be stale and the user should know the app could not check.
    @Test func aTransientDetailReadFailureIsStillReported() async {
        let client = RefusingDetailClient(permanent: false)
        let model = AskListViewModel(client: client)

        _ = await model.loadDetail(requestID: "ask_1")

        #expect(model.status.message != nil,
                "a transient detail-read failure was silently swallowed")
    }
}

/// Refuses the single-ask read, permanently or transiently.
@MainActor
private final class RefusingDetailClient: ManagementClient {
    private let permanent: Bool

    init(permanent: Bool) { self.permanent = permanent }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool { true }

    nonisolated func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let isPermanent = await MainActor.run { self.permanent }
        throw ManagementCallError(message: "refused", isPermanent: isPermanent)
    }
}
