import Foundation
import SignedKit
import SubcFed

/// A paired connection as the folder page sees it. Looking at its offers never starts a connection.
protocol FolderConnection: AnyObject, ManagementCatalogSource {
    nonisolated func presenceSessionSerial() -> UInt64?
    func folderSession() async -> FolderRules.Session?
    func reach() async
}

extension FedManagementClient: FolderConnection {
    func folderSession() async -> FolderRules.Session? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        func offers(_ operation: FedOperation) -> Bool {
            let method = operation.rawValue
            let module = Self.moduleSource(for: method).moduleID
            return (try? catalog.lookupOperation(moduleID: module, method: method))?.confirm == false
        }
        return .init(number: serial, lists: offers(.userScopeInventory), approvesProjects: offers(.projectApproveRootConfirmed),
                     approvesWorkspaces: offers(.workspaceApproveRootConfirmed))
    }
}
