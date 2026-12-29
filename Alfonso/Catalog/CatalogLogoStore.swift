import CoreGraphics
import Foundation
import UIKit

@MainActor
final class CatalogLogoStore {
    static var shared: CatalogLogoStore { AppStores.current.catalogLogos }

    static func makeShared(directory: URL, online: Bool) -> CatalogLogoStore {
        // Hosted tests must not use the real network or reuse logos from another run.
        guard online, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return CatalogLogoStore(source: nil, directory: nil)
        }
        return CatalogLogoStore(source: CatalogLogoNetwork(), directory: directory)
    }

    private struct Resident {
        let image: UIImage
        let bytes: Int
    }

    private struct Request {
        var running = false
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>] = [:]
    }

    private let source: (any CatalogLogoSource)?
    private let files: CatalogLogoFiles
    private var images: [CatalogLogoHash: Resident] = [:]
    private var recent: [CatalogLogoHash] = []
    private var imageBytes = 0
    private var refused: Set<CatalogLogoHash> = []
    private var requests: [CatalogLogoHash: Request] = [:]
    private var queued: [CatalogLogoHash] = []
    private var running = 0

    init(source: (any CatalogLogoSource)?, directory: URL?) {
        self.source = source
        files = CatalogLogoFiles(directory: directory)
    }

    func cachedImage(for hash: CatalogLogoHash) -> UIImage? {
        guard let resident = images[hash] else { return nil }
        recent.removeAll { $0 == hash }
        recent.append(hash)
        return resident.image
    }

    func image(for hash: CatalogLogoHash) async -> UIImage? {
        guard !Task.isCancelled, !refused.contains(hash) else { return nil }
        if let image = cachedImage(for: hash) { return image }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                guard !Task.isCancelled else { waiter.resume(returning: nil); return }
                if requests[hash] == nil { queued.append(hash) }
                requests[hash, default: Request()].waiters[id] = waiter
                startQueued()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id, for: hash) }
        }
    }

    func clear() async {
        images = [:]
        recent = []
        imageBytes = 0
        refused = []
        await files.clear()
    }

    private func cancel(_ id: UUID, for hash: CatalogLogoHash) {
        requests[hash]?.waiters.removeValue(forKey: id)?.resume(returning: nil)
        if let request = requests[hash], !request.running && request.waiters.isEmpty {
            requests[hash] = nil
            queued.removeAll { $0 == hash }
        }
    }

    private func startQueued() {
        while running < 4, !queued.isEmpty {
            let hash = queued.removeFirst()
            requests[hash]?.running = true
            running += 1
            Task { await settle(hash) }
        }
    }

    private func hasWaiters(for hash: CatalogLogoHash) -> Bool {
        requests[hash]?.waiters.isEmpty == false
    }

    private func settle(_ hash: CatalogLogoHash) async {
        var decoded: CGImage?
        defer { finish(hash, decoded: decoded) }
        guard hasWaiters(for: hash) else { return }
        if let image = await files.read(hash) {
            decoded = image
            return
        }
        guard let source, hasWaiters(for: hash) else { return }
        switch await source.download(hash) {
        case .unavailable: break
        case .refused: refused.insert(hash)
        case .received(let data):
            guard let image = await files.decode(data, matching: hash) else {
                refused.insert(hash)
                return
            }
            if hasWaiters(for: hash) {
                await files.write(data, for: hash)
                decoded = image
            }
        }
    }

    private func finish(_ hash: CatalogLogoHash, decoded: CGImage?) {
        // A running request keeps its slot until it ends, even if its last
        // view left. Another view can join it in the meantime, not start a duplicate.
        let request = requests.removeValue(forKey: hash)
        let image: UIImage?
        if let request, !request.waiters.isEmpty, let decoded {
            let thumbnail = UIImage(cgImage: decoded).withRenderingMode(.alwaysOriginal)
            let bytes = decoded.bytesPerRow * decoded.height
            images[hash] = Resident(image: thumbnail, bytes: bytes)
            recent.append(hash)
            imageBytes += bytes
            while recent.count > 64 || imageBytes > 2 * 1_024 * 1_024 {
                imageBytes -= images.removeValue(forKey: recent.removeFirst())?.bytes ?? 0
            }
            image = thumbnail
        } else {
            image = nil
        }
        if let request { for waiter in request.waiters.values { waiter.resume(returning: image) } }
        running -= 1
        startQueued()
    }
}

/// Keeps file I/O, digest verification and ImageIO off the UI actor.
private actor CatalogLogoFiles {
    let directory: URL?

    init(directory: URL?) { self.directory = directory }

    func decode(_ data: Data, matching hash: CatalogLogoHash) -> CGImage? {
        CatalogLogoImage.decode(data, matching: hash)
    }

    func read(_ hash: CatalogLogoHash) -> CGImage? {
        guard let directory else { return nil }
        let url = file(hash, in: directory)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: CatalogLogoImage.byteLimit + 1),
              let image = decode(data, matching: hash) else {
            // A corrupt cache file is not a refusal of the server's copy.
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return image
    }

    func write(_ data: Data, for hash: CatalogLogoHash) {
        guard let directory else { return }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            // Save the original bytes so a later reader can verify the same hash.
            try data.write(to: file(hash, in: directory), options: .atomic)
        } catch { return }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                           options: .skipsHiddenFiles) else { return }
        let records = urls.compactMap { url -> (url: URL, bytes: Int, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let bytes = values.fileSize else { return nil }
            return (url, bytes, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }
        var bytes = 0
        for (index, record) in records.enumerated() {
            if index < 64, record.bytes <= 8 * 1_024 * 1_024 - bytes {
                bytes += record.bytes
            } else {
                try? manager.removeItem(at: record.url)
            }
        }
    }

    func clear() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func file(_ hash: CatalogLogoHash, in directory: URL) -> URL {
        directory.appendingPathComponent("\(hash.text).png")
    }
}
