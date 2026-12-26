import Foundation

/// A list and its child routes share one visit, even if Home is rebuilt underneath them.
@MainActor final class CatalogVisit: Hashable {
    let accountID: String
    let model: CatalogSessionModel
    weak var list: CatalogListPage?

    init(accountID: String, model: CatalogSessionModel) {
        self.accountID = accountID
        self.model = model
    }

    nonisolated static func == (lhs: CatalogVisit, rhs: CatalogVisit) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
