import Foundation

package enum DiagnosticsStatus: CaseIterable, Equatable, Sendable {
    case checking, notChecked, couldntCheck, refused, notAnswering, unpaired, notRecorded, notPaired
}

package enum DiagnosticsMeasurement<Value: Equatable & Sendable>: Equatable, Sendable {
    case recorded(Value)
    case notRecorded

    package init(_ value: Value?) { self = value.map(Self.recorded) ?? .notRecorded }
}

package enum DiagnosticsHistory<Entry: Equatable & Sendable>: Equatable, Sendable {
    case entries([Entry])
    case unavailable
}
