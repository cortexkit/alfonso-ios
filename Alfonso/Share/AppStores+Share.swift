import Foundation

extension AppStores {

    @MainActor var shareTargets: ShareTargetsPublisher {
        mainStore {
            ShareTargetsPublisher(
                root: ShareFolder.folder(in: groupFolder), caller: FedManagementClient.shareCaller(of: self))
        }
    }
}
