import CoreGraphics
import Foundation

/// A conversation draw commits media geometry before insertion. Later reads may
/// fill a tile but may not resize it or turn a file chip into a video tile.
/// Reopening the chat creates a new collection controller and layout cache.
@MainActor
final class TranscriptMediaLayout {
    private enum Frame {
        case image(size: CGSize, crops: Bool)
        case video(TranscriptVideoFacts?)
    }
    private var frames: [String: Frame] = [:]

    func applying(to entries: [AlfonChatEntry]) -> [AlfonChatEntry] {
        entries.map { entry in
            if case .message(let turn, var part) = entry {
                for index in part.media.indices {
                    let item = part.media[index]
                    guard item.kind == "file", let artifact = item.artifact else { continue }
                    let key = "spoken:\(MessageIdentity(turn).stableKey):\(part.partKey):\(index):\(artifact)"
                    if case .video(let firstFacts) = frames[key] {
                        part.media[index].video = firstFacts
                        if firstFacts == nil { part.media[index].thumbnail = nil }
                    } else {
                        frames[key] = .video(item.video)
                    }
                }
                return .message(turn, part)
            }
            guard case .turn(var message) = entry else { return entry }
            for index in message.files.indices {
                let file = message.files[index]
                let key = "\(MessageIdentity(message).stableKey):\(index):\(file.sha256 ?? "")"
                let frame: Frame
                if let held = frames[key] { frame = held }
                else if file.video != nil || VideoPlayerModel.isVideo(mime: file.mime ?? "application/octet-stream", title: file.filename) {
                    frame = .video(file.video)
                    frames[key] = frame
                } else if file.isMediaImage {
                    let localPosition = message.localPhotoKeys.firstIndex { $0.index == index }
                    let inherited = localPosition.flatMap { message.localPreviews.indices.contains($0) ? message.localPreviews[$0] : nil }
                    let ownBytes = file.localPhotoKey != nil ? file.thumbnail : inherited
                    let ownSize = ownBytes.flatMap(OccipitalMedia.imageSize).map { CGSize(width: $0.width, height: $0.height) }
                    let knownSize = ownSize ?? file.declaredPixelSize
                    frame = .image(size: knownSize ?? CGSize(width: 1, height: 1), crops: knownSize == nil)
                    frames[key] = frame
                } else {
                    continue
                }
                switch frame {
                case .image(let size, let crops):
                    message.files[index].mediaLayoutSize = size
                    message.files[index].mediaCropsToFill = crops
                case .video(let firstFacts):
                    message.files[index].video = firstFacts
                    if firstFacts == nil { message.files[index].thumbnail = nil }
                }
            }
            return .turn(message)
        }
    }
}
