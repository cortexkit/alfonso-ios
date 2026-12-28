import Foundation

extension AppStores {
    @MainActor var deviceApprovals: DeviceApprovalModel { mainStore { DeviceApprovalModel() } }
    @MainActor func forgetDeviceApprovals() { forgetMainStore(DeviceApprovalModel.self) }

    var deviceApprovalNotices: DeviceApprovalNoticeInbox {
        store { DeviceApprovalNoticeInbox { [weak self] notice in self?.deviceApprovals.apply(notice) } }
    }
}
