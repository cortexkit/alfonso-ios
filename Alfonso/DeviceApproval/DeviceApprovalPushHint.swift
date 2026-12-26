import Foundation
import SubcFed

/// Reads a tapped or delivered notification as a `server_notice_v1` security
/// push, if it is one.
///
/// The push carries exactly a fixed alert, a kind and a notice id (§7) and
/// is sent without `mutable-content`, so the notification extension never
/// sees it. SubcFed's parser accepts only that exact shape and returns only
/// the kind and the notice id. Neither proves anything: the phone fetches and
/// verifies the signed notice before it offers any action
/// (`DeviceApprovalCenter.open(_:)`).
enum DeviceApprovalPushHint {
    static func push(in userInfo: [AnyHashable: Any]) -> DeviceApprovalPush? {
        var object: [String: Any] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String else { return nil }
            object[key] = value
        }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object)
        else { return nil }
        return try? DeviceApprovalPush(json: data)
    }
}
