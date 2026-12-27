import Foundation

// The share sheet's own process compiles this file too, so its target lists the catalog of these sentences.

extension AttachmentRefusal {
    /// A byte count in the unit that keeps it meaningful.
    ///
    /// Whole megabytes read as "0 MB" for anything under a million bytes, which is a
    /// limit no file can satisfy and a sentence no reader can act on.
    static func describe(bytes: Int) -> String {
        bytes >= 1_000_000
            ? String(localized: .Share.sizeMb(count: String(bytes / 1_000_000)))
            : String(localized: .Share.sizeKb(count: String(max(1, bytes / 1_000))))
    }

    var message: String {
        switch self {
        case .notSupported:
            return String(localized: .Share.fileNotReceived)
        case let .wrongType(mime):
            return String(localized: .Share.fileTypeNotRead(type: mime))
        case let .tooLarge(limit):
            return String(localized: .Share.fileTooLargeToSend(limit: Self.describe(bytes: limit)))
        case let .tooMany(limit):
            return String(localized: .Share.filesTooMany(count: limit))
        case let .allowanceFull(message):
            return message
        }
    }
}

enum ShareAttachmentRoomRestriction {
    static func message(hasPhotos: Bool, hasFiles: Bool) -> String? {
        switch (hasPhotos, hasFiles) {
        case (false, false): nil
        case (true, false): String(localized: .Share.shareRoomsPhotos)
        case (false, true): String(localized: .Share.shareRoomsFiles)
        case (true, true): String(localized: .Share.shareRoomsWords)
        }
    }
}

extension ShareSendResult {
    var line: String {
        switch self {
        case .sent: return String(localized: .Share.shareLineSent)
        case .willSend: return String(localized: .Share.shareAppWillSend)
        case .mayHaveArrived: return String(localized: .Share.shareMayHaveArrived)
        case .refused: return String(localized: .Share.shareCouldNotSend)
        case .moduleRefused(let code):
            let reason = switch code {
            case "invalid_request", "invalid_params": String(localized: .Share.shareRefusedDetails)
            case "message_too_long": String(localized: .Share.shareRefusedTooLong)
            case "not_found", "room_not_found", "session_not_found": String(localized: .Share.shareRefusedNoPlace)
            case "forbidden", "unauthorized", "unknown_member": String(localized: .Share.shareRefusedNotAllowed)
            default: String(localized: .Share.shareRefusedOther)
            }
            return "\(String(localized: .Share.shareNotDelivered)) \(reason)"
        }
    }
}
