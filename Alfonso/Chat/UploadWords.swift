import Foundation

extension ChatUploadRefusal {
    var errorDescription: String? {
        errorDescription(computerName: nil)
    }

    func errorDescription(computerName: String?) -> String? {

        switch code {
        case "upload_expired", "upload_unknown": return String(localized: .Chat.uploadGone)
        case "upload_too_large": return String(localized: .Chat.uploadRefusedSize(computer: computerName))
        case "disk_floor": return String(localized: .Chat.uploadNoSpace(computer: computerName))
        case "checksum_mismatch", "chunk_mismatch": return String(localized: .Chat.uploadNotIntact)
        case "offset_gap": return String(localized: .Chat.uploadPartMissing)
        case "destination_unsafe" where cause == "not_permitted":
            return String(localized: .Chat.uploadNotPermitted(computer: computerName))
        case "destination_unsafe" where cause == "project_folder_changed":
            return String(localized: .Chat.uploadFolderChanged)
        case "destination_unsafe" where isFolderMissing:
            return String(localized: .Chat.uploadFolderGone(computer: computerName))
        case "destination_unsafe": return String(localized: .Chat.uploadNotSafe(computer: computerName))
        case "session_on_other_machine": return String(localized: .Chat.uploadChatElsewhere)
        case "upload_not_yours": return String(localized: .Chat.uploadNotYours(computer: computerName))
        case "session_unknown": return String(localized: .Chat.uploadNoChat(computer: computerName))
        default: return String(localized: .Chat.uploadNotTaken(computer: computerName))
        }
    }
}

extension AttachmentUploadProgress {
    var accessibilityValue: String { String(localized: .Chat.uploadPercent(percent: Int((fraction * 100).rounded()))) }
    var byteLabel: String {
        String(localized: .Chat.uploadBytes(
            sent: String(format: "%.1f", Double(acknowledgedBytes) / 1_000_000),
            total: String(format: "%.1f", Double(totalBytes) / 1_000_000)))
    }
}
