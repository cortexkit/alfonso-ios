import Foundation

/// A list and its child routes share one visit, even if Home is rebuilt underneath them.
@MainActor final class CatalogVisit: Hashable {
    let accountID: String
    let driver: CatalogDriver
    let directory: CatalogDirectoryModel
    weak var list: CatalogListPage?

    init(accountID: String, driver: CatalogDriver, directory: CatalogDirectoryModel) {
        (self.accountID, self.driver, self.directory) = (accountID, driver, directory)
    }

    nonisolated static func == (lhs: CatalogVisit, rhs: CatalogVisit) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
