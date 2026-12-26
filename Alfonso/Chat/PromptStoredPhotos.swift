import Foundation

/// Fills in this phone's own copies of photos it sent. A stored user message is
/// matched to its sent record by the `clientMessageId` the computer stored,
/// which after a folder fallback is the resend's id, and each file by its index
/// in that message. This runs before rows are measured; a file with no copy on
/// this phone stays a file chip. The same match hands a stored text-only turn
/// the other files its record carried (`carrySentFiles`).
enum PromptStoredPhotos {
    static func messages(_ messages: [AgentTranscriptMessage], session: String,
                         photos: SentPhotoStore = .shared, sent: SentMessageStore = .shared) async -> [AgentTranscriptMessage] {
        guard messages.contains(where: { $0.isOwnMessage && $0.clientMessageID != nil }) else { return messages }
        let records = await sent.messages(forSession: session)
        var result = messages
        for position in result.indices {
            guard result[position].isOwnMessage, let id = result[position].clientMessageID else { continue }
            let record = records.first { ($0.clientMessageID ?? $0.id) == id }
            // Files that went to the project folder come back as text only.
            // Naming them here, before the row is measured, keeps a reopened
            // chat's row the same height as the one drawn before it closed.
            if let record { result[position].carrySentFiles(from: record) }
            for index in result[position].files.indices {
                let file = result[position].files[index]
                let local = record.flatMap { $0.attachments.indices.contains(index) ? $0.attachments[index] : nil }
                guard file.mime == nil || file.mime?.hasPrefix("image/") == true || local?.mime.hasPrefix("image/") == true else { continue }
                let key = SentPhotoKey(message: record?.id ?? id, index: index)
                if let bytes = local?.thumbnail {
                    result[position].files[index].thumbnail = bytes
                    result[position].files[index].localPhotoKey = key
                } else if let thumbnail = await photos.thumbnail(message: id, index: index, maxPixelSize: 480) {
                    result[position].files[index].thumbnail = thumbnail.bytes
                    result[position].files[index].thumbnailWidth = thumbnail.width
                    result[position].files[index].thumbnailHeight = thumbnail.height
                    result[position].files[index].localPhotoKey = SentPhotoKey(message: id, index: index)
                }
            }
        }
        return result
    }
}
