import Foundation

enum DiagnosticsStatus: CaseIterable, Equatable, Sendable {
    case checking, notChecked, couldntCheck, refused, notAnswering, unpaired, notRecorded, notPaired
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
