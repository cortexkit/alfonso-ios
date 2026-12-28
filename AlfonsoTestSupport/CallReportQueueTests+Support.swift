import Foundation
import SubcFed
import Testing
@testable import Alfonso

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
