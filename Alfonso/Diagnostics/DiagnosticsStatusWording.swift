import Foundation

extension DiagnosticsStatus {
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
