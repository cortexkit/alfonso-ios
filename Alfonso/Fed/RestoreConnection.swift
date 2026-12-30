import Foundation
import SubcFed

/// A paired connection as the pages see it that follow a computer's return and its automations. Looking at its offers never starts a
/// connection.
protocol RestoreConnection: AnyObject, ManagementCatalogSource {
    /// Nil without an open connection.
    func restoreOffers() async -> RestoreOffers?
}

/// Which of these calls the computer has listed for this phone.
struct RestoreOffers: Equatable, Sendable {
    /// Another number is another connection, also with the same offers.
    let session: UInt64
    var reads = false, watches = false, ticks = false
    var reviews = false, choices = false
}

extension FedManagementClient: RestoreConnection {
    func restoreOffers() async -> RestoreOffers? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        func offers(_ operation: FedOperation) -> Bool {
            let method = operation.rawValue
            return (try? catalog.lookupOperation(moduleID: Self.moduleSource(for: method).moduleID, method: method))?.confirm == false
        }
        return .init(session: serial, reads: offers(.restoreRead), watches: offers(.restoreWatch), ticks: offers(.restoreTodoSet),
                     reviews: offers(.flowRestoreStatus), choices: offers(.flowRestoreResume))
    }
}
