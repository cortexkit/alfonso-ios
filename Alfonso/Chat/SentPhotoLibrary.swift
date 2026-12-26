import Foundation
import Photos

/// Identifies the version that was sent, not merely the asset's current picture.
struct SentPhotoLibraryReference: Codable, Hashable, Sendable {
    let localIdentifier: String
    let modificationDate: Date?
}

/// Separate lookup and read operations let tests exercise permission changes and
/// edits that happen while an iCloud original is downloading.
protocol SentPhotoLibraryAccess: Sendable {
    func asset(for identifier: String) async -> SentPhotoLibraryReference?
    func imageData(for identifier: String, networkAccessAllowed: Bool) async -> Data?
}

struct SentPhotoLibraryLoader: Sendable {
    let library: any SentPhotoLibraryAccess

    init(library: any SentPhotoLibraryAccess = SystemSentPhotoLibrary()) {
        self.library = library
    }

    func bytes(for reference: SentPhotoLibraryReference, networkAccessAllowed: Bool = true) async -> Data? {
        guard await library.asset(for: reference.localIdentifier) == reference,
              !Task.isCancelled,
              let bytes = await library.imageData(for: reference.localIdentifier, networkAccessAllowed: networkAccessAllowed),
              !Task.isCancelled,
              await library.asset(for: reference.localIdentifier) == reference
        else { return nil }
        return bytes
    }
}

struct SystemSentPhotoLibrary: SentPhotoLibraryAccess {
    private func visibleAsset(_ identifier: String) -> PHAsset? {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject
    }

    func asset(for identifier: String) async -> SentPhotoLibraryReference? {
        visibleAsset(identifier).map {
            SentPhotoLibraryReference(localIdentifier: $0.localIdentifier, modificationDate: $0.modificationDate)
        }
    }

    func imageData(for identifier: String, networkAccessAllowed: Bool) async -> Data? {
        guard let asset = visibleAsset(identifier) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.version = .current
        options.isNetworkAccessAllowed = networkAccessAllowed
        let request = SentPhotoLibraryRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let id = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
                    data, _, _, _ in continuation.resume(returning: data)
                }
                request.install(id)
            }
        } onCancel: {
            request.cancel()
        }
    }
}

private final class SentPhotoLibraryRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var id: PHImageRequestID?
    private var cancelled = false

    func install(_ id: PHImageRequestID) {
        lock.lock()
        self.id = id
        let cancelled = cancelled
        lock.unlock()
        if cancelled { PHImageManager.default().cancelImageRequest(id) }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let id = id
        lock.unlock()
        if let id { PHImageManager.default().cancelImageRequest(id) }
    }
}
