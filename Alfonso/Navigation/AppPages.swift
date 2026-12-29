import Foundation

/// The pages and rows that need something besides an ordinary read from a
/// computer: an account, the phone itself, or a service that not every
/// computer has. Whoever makes the environment says what there is, and a page
/// leaves out the row that would lead nowhere.
struct AppPages: Equatable, Sendable {
    /// What the menu lists.
    var menu: Set<MenuDrawerViewController.Destination>
    /// The account this phone is signed in to, and what hangs on it: this
    /// phone and other devices, the vault's backup, pairing another computer,
    /// a project's Catalog page, folder approvals and rules for email.
    var account: Bool
    /// This phone's permissions, storage and diagnostics.
    var phone: Bool
    /// What the person tells their Fonsos about themselves.
    var personalization: Bool
    /// The list of what a computer lets this phone do.
    var phoneOperations: Bool

    static let all = AppPages(menu: Set(MenuDrawerViewController.Destination.allCases), account: true, phone: true,
                              personalization: true, phoneOperations: true)

    /// Without an account, and with only the pages whose first read is one of
    /// `operations`. The Catalog isn't among them: it comes from the internet.
    static func served(by operations: Set<String>) -> AppPages {
        func serves(_ operation: FedOperation) -> Bool { operations.contains(operation.rawValue) }
        var menu: Set<MenuDrawerViewController.Destination> = [.alfonsos, .computers, .settings]
        for (page, read) in [(.rooms, .roomsListForUser), (.flows, .flowOverview), (.signIns, .connectorsList),
                             (.quotas, .usageGet), (.budgets, .spendLimitsStatus), (.permissions, .permissionsListAll),
                            ] as [(MenuDrawerViewController.Destination, FedOperation)] where serves(read) {
            menu.insert(page)
        }
        return AppPages(menu: menu, account: false, phone: false, personalization: serves(.userGet),
                        phoneOperations: serves(.ownDeclaredOperationsRead))
    }
}
