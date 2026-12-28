import Foundation

extension AppStores {
    @MainActor var unknownRoomShares: UnknownRoomShares { mainStore { UnknownRoomShares(file: places.unknownRoomShares) } }

    @MainActor var shareTargets: ShareTargetsPublisher {
        mainStore {
            ShareTargetsPublisher(
                root: ShareFolder.folder(in: groupFolder), caller: FedManagementClient.shareCaller(of: self))
        }
    }
}
