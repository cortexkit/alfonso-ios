import Foundation

enum DiagnosticsStatus: String, CaseIterable, Equatable, Sendable {
    case checking = "Checking"
    case notChecked = "Not checked"
    case couldntCheck = "Couldn't check"
    case refused = "Refused"
    case notAnswering = "Not answering"
    case unpaired
    case notRecorded = "Not recorded"
    case notPaired = "Not paired"

    /// The words for a computer that ended the pairing are the ones every page uses.
    var title: String { self == .unpaired ? EndedPairingWords.state : rawValue }
}

enum DiagnosticsMeasurement<Value: Equatable & Sendable>: Equatable, Sendable {
    case recorded(Value)
    case notRecorded

    init(_ value: Value?) { self = value.map(Self.recorded) ?? .notRecorded }
}

enum DiagnosticsHistory<Entry: Equatable & Sendable>: Equatable, Sendable {
    case entries([Entry])
    case unavailable
}
