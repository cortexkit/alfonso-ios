import Foundation

extension CatalogInstalledSnapshot.Selection {
    var label: String {
        switch self {
        case .selected: String(localized: .Catalog.catSelected)
        case .notSelected: String(localized: .Catalog.catNotSelected)
        case .notReported: String(localized: .Catalog.catSelectionUnknown)
        }
    }
}

extension CatalogInstalledSnapshot.Readiness {
    var label: String {
        switch self {
        case .ready: String(localized: .Catalog.catStateReady)
        case .needsApproval: String(localized: .Catalog.catStateNeedsApproval)
        case .waiting: String(localized: .Catalog.catStateNotReady)
        case .unavailable: String(localized: .Catalog.reachNotAvailable)
        case .unknown: String(localized: .Catalog.catStateUnknown)
        }
    }

    var removalLabel: String? {
        if case .ready(removalPending: true) = self { String(localized: .Catalog.catRemovalPending) }
        else { nil }
    }

    /// What the version waits for, or nil when it doesn't wait for a service.
    var waitingLine: String? {
        guard case .waiting(let services) = self, !services.isEmpty else { return nil }
        let names = services == [CatalogInstalledSnapshot.anotherService] ? nil : services.joined(separator: ", ")
        return String(localized: .Catalog.catWaitingForServices(services: names))
    }
}

extension CatalogInstalledSnapshot {
    /// In the list of what a version waits for, a service this app has no name for.
    static let anotherService = String(localized: .Catalog.catAnotherService)
}
