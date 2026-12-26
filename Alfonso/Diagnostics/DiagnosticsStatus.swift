import Foundation

enum DiagnosticsStatus: String, CaseIterable, Equatable, Sendable {
    case checking = "Checking"
    case notChecked = "Not checked"
    case couldntCheck = "Couldn't check"
    case refused = "Refused"
    case notAnswering = "Not answering"
    case notRecorded = "Not recorded"
    case notPaired = "Not paired"

    var title: String { rawValue }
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
