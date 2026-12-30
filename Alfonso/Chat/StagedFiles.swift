import Foundation

/// The files behind the message field, until a draft or a message has them.
struct StagedFiles: Sendable {
    static var standard: StagedFiles { StagedFiles(directory: AppStores.current.places.written) }

    let directory: URL

    /// The picker grants temporary access. Keep our own bytes before returning
    /// from that grant, and release the file when its last chip goes away.
    func copy(from source: URL) throws -> ChatAttachmentFile {
        let size = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let count = size.fileSize else { throw CocoaError(.fileReadUnknown) }
        guard count <= ChatAttachmentFile.maximumBytes else {
            throw ChatAttachmentFile.Refusal.tooLarge(ChatAttachmentFile.maximumBytes)
        }
        let draft = try ChatAttachmentFile.draftURL(in: directory)
        return try keep(count, at: source.pathExtension.isEmpty ? draft : draft.appendingPathExtension(source.pathExtension)) {
            try FileManager.default.copyItem(at: source, to: $0)
        }
    }

    /// The same attachment with its bytes in a file.
    func keep(_ attachment: MessageAttachment) throws -> MessageAttachment {
        if attachment.file != nil { return attachment }
        let file = try keep(attachment.byteCount, at: ChatAttachmentFile.draftURL(in: directory)) {
            try attachment.data.write(to: $0, options: .atomic)
        }
        return attachment.backed(by: file)
    }

    private func keep(_ count: Int, at url: URL, _ write: (URL) throws -> Void) throws -> ChatAttachmentFile {
        do {
            try ChatAttachmentFile.checkSpace(for: count, in: url.deletingLastPathComponent())
            try write(url)
            return try ChatAttachmentFile.measure(url, removeOnRelease: true)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
