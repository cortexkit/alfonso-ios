import Foundation

enum DiagnosticsStatus: CaseIterable, Equatable, Sendable {
    case checking, notChecked, couldntCheck, refused, notAnswering, unpaired, notRecorded, notPaired

    var title: String {
        switch self {
        case .checking: String(localized: .Diagnostics.statusChecking)
        case .notChecked: String(localized: .Diagnostics.statusNotChecked)
        case .couldntCheck: String(localized: .Diagnostics.statusCouldntCheck)
        case .refused: String(localized: .Diagnostics.statusRefused)
        case .notAnswering: String(localized: .Diagnostics.computerNotAnswering)
        // The words for a computer that ended the pairing are the ones every page uses.
        case .unpaired: EndedPairingWords.state
        case .notRecorded: String(localized: .Diagnostics.statusNotRecorded)
        case .notPaired: String(localized: .Diagnostics.accountNotPaired)
        }
    }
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
