import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// How a change ended, as the shared rules are told.
struct CallEndTests {
    private func tracked(_ error: any Error, effect: String? = "effect") -> ManagementTrackedCallError {
        .init(effect: effect, underlying: error)
    }

    @Test func aServicesRefusalGoesToTheRulesAsItCame() {
        let detail = FedJSONValue.object(["cause": .string("needs_folder")])
        #expect(CallEnd(tracked(FedFailure.moduleError(code: "session_restoring", message: "not yet", detail: detail)))
            == .refused(code: "session_restoring", detail: detail, message: "not yet"))
        #expect(CallEnd(ManagementCallError(message: "busy", code: "store_busy")) == .refused(code: "store_busy", detail: nil, message: "busy"))
    }

    @Test(arguments: [
        ("session_lost_before_write", nil, CallEnd.NotRun.noConnection),
        ("fed_target_unavailable", nil, .notReady),
        ("fed_target_unavailable", "declared_not_ready", .notReady),
        ("fed_target_unavailable", "restoring", .restoring),
        ("fed_not_exposed", nil, .notOffered),
        ("fed_unknown_module", nil, .notOffered),
        ("fed_payload_too_large", nil, .tooLarge),
        ("a_word_of_a_later_version", nil, .notReady),
    ] as [(String, String?, CallEnd.NotRun)])
    func whatTheComputerDidNotHandOnDidNotRun(_ code: String, _ hostReason: String?, _ why: CallEnd.NotRun) {
        let detail = hostReason.map { FedJSONValue.object(["host_refusal": .string("module_warming"), "host_reason": .string($0)]) }
        #expect(CallEnd(tracked(FedFailure.mutationNotSent(code: code, detail: detail))) == .didNotRun(why))
    }

    @Test func aFailureBeforeTheCallLeftSaysWhy() {
        for (failure, why) in [(FedFailure.disconnected, CallEnd.NotRun.noConnection), (.allCandidatesFailed([]), .noConnection),
                               (.fedBodyTooLarge, .tooLarge), (.catalogTargetUnavailable, .notReady), (.admissionQueueFull, .notReady),
                               (.fedEffectsUnsupported, .notOffered)] {
            #expect(CallEnd(tracked(UndispatchedCallError(failure), effect: nil)) == .didNotRun(why), "\(failure)")
        }
        #expect(CallEnd(UndispatchedCallError(SessionRoutePending())) == .didNotRun(.notReady))
        #expect(CallEnd(UndispatchedCallError(HandshakePacingError(nanosUntilNextToken: 1))) == .didNotRun(.noConnection))
    }

    /// The computer's own word about a change that it may have handed on settles nothing. Taken for the service's refusal, it would end a
    /// message that may have arrived.
    @Test func aWordOfTheConnectionAloneSettlesNothing() {
        for failure in [FedFailure.moduleError(code: "fed_deadline"), .moduleError(code: "fed_dispatch_ambiguous"),
                        .moduleError(code: "fed_word_of_a_later_version"), .indeterminateMutation, .callTimedOut, .disconnected] {
            #expect(CallEnd(tracked(failure)) == .unknown, "\(failure)")
        }
    }

    @Test func anAnswerThatDidNotFitMeansThatItRan() {
        #expect(CallEnd(tracked(FedFailure.moduleError(code: "fed_body_too_large"))) == .leftOut)
    }
}
