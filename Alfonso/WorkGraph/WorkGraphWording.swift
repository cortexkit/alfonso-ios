import Foundation

/// What the page says when prefrontal wouldn't serve a run's graph. The codes stand beside the graph's own
/// types in `WorkGraph.swift`; the sentences stay apart from what the computer sends.
extension WorkGraphRefusal {
    var sentence: String {
        sentence(computerName: nil)
    }

    func sentence(computerName: String?) -> String {
        switch self {
        case .operatorCarrierRequired: String(localized: .WorkGraph.runNotThisPhone(computer: computerName))
        case .workNotFound: String(localized: .WorkGraph.runHasNoRecord(computer: computerName))
        case .invalidRequest: String(localized: .WorkGraph.runNotUnderstood(computer: computerName))
        }
    }
}
