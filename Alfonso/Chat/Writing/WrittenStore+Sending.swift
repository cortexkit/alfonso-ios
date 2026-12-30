import CryptoKit
import Foundation
import SignedKit

/// What sending needs of the files in the store's folder.
extension WrittenStore {
    /// Nil when the file is gone or shorter than it was.
    func bytes(of name: String, from offset: UInt64, count: Int) async -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url(for: name)) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: offset)) != nil, let bytes = try? file.read(upToCount: count), bytes.count == count else {
            // Reading at the very end gives nothing rather than no bytes.
            return count == 0 ? Data() : nil
        }
        return bytes
    }

    /// Puts new bytes into the folder, each under a name of its own. No row has them yet; without one, the sweep takes them away again.
    func keepBytes(of files: [NewFile]) async -> [(file: NewFile, name: String)]? {
        await onWriter {
            self.result {
                _ = try self.open()
                return try files.map { file in
                    let name = try self.saveBytes(file)
                    return (NewFile(id: file.id, bytes: .stored(name), name: file.name, mime: file.mime, size: file.size, sha256: file.sha256,
                                    longSide: file.longSide, about: file.about), name)
                }
            }
        }.kept
    }

    /// A photo made smaller under another name in the folder. The old one stays until a row names the new one, and if that never happens,
    /// the sweep at a later start takes the new one away. Nil when it can't be made as small as that.
    func keepSmaller(_ photo: SendingRules.File, maxBytes: Int?, maxSide: Int?) async -> SendingRules.File? {
        guard let old = await bytes(of: photo.storedAs, from: 0, count: Int(photo.size)),
              let new = try? PromptImageEncoder.encode(old, maxBytes: maxBytes, maxDimension: maxSide) else { return nil }
        let isNew = new != old
        let file = NewFile(id: photo.id, bytes: isNew ? .data(new) : .stored(photo.storedAs),
                           name: isNew ? AttachmentPreparer.jpegName(from: photo.name) : photo.name, mime: isNew ? "image/jpeg" : photo.mime,
                           size: new.count, sha256: SHA256.hash(data: new).map { String(format: "%02x", $0) }.joined())
        let longSide = PromptImageEncoder.longSide(of: new).map(UInt64.init)
        guard let name = await onWriter({ self.result { _ = try self.open(); return try self.saveBytes(file) } }).kept else { return nil }
        return .init(id: photo.id, storedAs: name, name: file.name, mime: file.mime, size: UInt64(file.size), sha256: file.sha256, longSide: longSide)
    }
}

private extension Stored {
    var kept: Value? { if case let .value(value) = self { value } else { nil } }
}
