import Foundation

enum PromptPhotoEncoding {
    /// Keep the file description in step with the prompt's JPEG bytes.
    static func encode(_ attachment: MessageAttachment, maxBytes: Int?, maxDimension: Int?) throws -> MessageAttachment {
        let bytes = try PromptImageEncoder.encode(attachment.data, maxBytes: maxBytes, maxDimension: maxDimension)
        guard bytes != attachment.data else { return attachment }
        var result = attachment
        result.data = bytes
        result.mime = "image/jpeg"
        result.filename = AttachmentPreparer.jpegName(from: attachment.filename)
        return result
    }
}
