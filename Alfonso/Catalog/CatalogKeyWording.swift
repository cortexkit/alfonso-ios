import Foundation

extension CatalogKeyClient.Refusal {
    func sentence(computerName: String?) -> String {
        switch self {
        case .exists: String(localized: .Catalog.keyRefusedExists(computer: computerName))
        case .connectionHasKey: String(localized: .Catalog.keyRefusedConnection)
        case .conflict: String(localized: .Catalog.keyRefusedConflict)
        case .setupOnComputer, .notReady: String(localized: .Catalog.keyFinishSetup(computer: computerName))
        case .invalid, .other: String(localized: .Catalog.keyRefusedOther)
        }
    }
}
