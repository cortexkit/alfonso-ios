import AVFoundation
import Photos
import UIKit

/// The poster is stored with the message; playback uses the Photos asset, not
/// another long-lived copy of the movie in the transcript cache.
struct ChatLibraryVideo: Codable, Equatable, Sendable {
    let assetIdentifier: String?
    let duration: Int?
    let pixelWidth: CGFloat?
    let pixelHeight: CGFloat?

    var durationLabel: String? { Self.formatDuration(seconds: duration) }

    static func formatDuration(seconds: Int?) -> String? {
        guard let seconds, seconds >= 0 else { return nil }
        let minutes = seconds / 60
        let remainder = seconds % 60
        let paddedSeconds = remainder < 10 ? "0\(remainder)" : "\(remainder)"
        guard minutes >= 60 else { return "\(minutes):\(paddedSeconds)" }
        let minute = minutes % 60
        let paddedMinutes = minute < 10 ? "0\(minute)" : "\(minute)"
        return "\(minutes / 60):\(paddedMinutes):\(paddedSeconds)"
    }

    static func finishedSeconds(_ length: Double) -> Int? {
        guard length.isFinite, length >= 0, length < Double(Int.max) else { return nil }
        return Int(length)
    }
    var posterSize: CGSize {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return CGSize(width: 16, height: 9)
        }
        return CGSize(width: pixelWidth, height: pixelHeight)
    }

    var asset: PHAsset? {
        guard let assetIdentifier else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil).firstObject
    }

    @MainActor
    func playableAsset() async -> AVAsset? {
        guard let asset else { return nil }
        return await Self.playback(of: asset)?.asset
    }

    /// Photos calls the result handler on its own queue. A closure written
    /// inside main-actor code belongs to the main actor, and Swift stops the
    /// app when such a closure runs on another queue, so the request is made
    /// from this nonisolated function, as the photo requests are.
    nonisolated static func playback(of asset: PHAsset,
                                     manager: PHImageManager = .default()) async -> PlaybackAsset? {
        let options = PHVideoRequestOptions()
        options.version = .current
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            manager.requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                continuation.resume(returning: video.map(PlaybackAsset.init))
            }
        }
    }

    // Photos supplies this read-only playback asset on its callback queue.
    // The callback hands it to the main actor without ever using it itself.
    struct PlaybackAsset: @unchecked Sendable { let asset: AVAsset }

    static func poster(at url: URL, assetIdentifier: String?) async -> (video: Self, image: Data?) {
        let asset = AVURLAsset(url: url)
        let length = try? await asset.load(.duration).seconds
        let duration = length.flatMap(finishedSeconds)
        var size: CGSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let upright = natural.applying(transform)
            if upright.width.isFinite, upright.height.isFinite {
                size = CGSize(width: abs(upright.width), height: abs(upright.height))
            }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let frame = try? await generator.image(at: .zero).image
        let poster = frame.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.82) }
        return (Self(assetIdentifier: assetIdentifier, duration: duration, pixelWidth: size?.width, pixelHeight: size?.height), poster)
    }
}
