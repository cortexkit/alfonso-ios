import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Retain this object for the asset's lifetime. The custom scheme keeps the
/// player on the paired computer's authenticated management connection rather
/// than turning an artifact ID into an unauthenticated HTTP URL.
@MainActor
final class ArtifactResourceLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    let asset: AVURLAsset
    private let address: ArtifactAddress
    private let client: any ManagementClient
    private let title: String?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// The file's size, type and checksum, read once. The player asks for many
    /// ranges, and a sealed file's stat doesn't change, so each request reuses
    /// it rather than asking the computer again.
    private var stat: ArtifactStat?

    /// `stat` is the file's stat when the caller has already read it.
    init(address: ArtifactAddress, client: any ManagementClient, stat: ArtifactStat? = nil, title: String? = nil) {
        self.address = address
        self.client = client
        self.title = title
        self.stat = stat
        asset = AVURLAsset(url: URL(string: "alfonso-artifact://file/\(UUID().uuidString)")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: .main)
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        let key = ObjectIdentifier(request)
        tasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { tasks[key] = nil }
            do {
                let stat = try await fileStat()
                let plan = try ArtifactResourcePlan(stat: stat)
                try Task.checkCancellation()
                if let info = request.contentInformationRequest {
                    info.contentLength = Int64(stat.size)
                    info.contentType = ArtifactVideoType.binaryFallback(mime: stat.mime, title: title ?? stat.title)?.identifier
                        ?? UTType(mimeType: stat.mime)?.identifier ?? UTType.data.identifier
                    info.isByteRangeAccessSupported = true
                }
                if let data = request.dataRequest {
                    for read in try plan.reads(
                        requestedOffset: data.requestedOffset, currentOffset: data.currentOffset,
                        requestedLength: data.requestedLength, toEnd: data.requestsAllDataToEndOfResource) {
                        try Task.checkCancellation()
                        let bytes = try await client.artifactReadRange(
                            address, offset: read.range.offset, length: read.range.length)
                        try Task.checkCancellation()
                        data.respond(with: try read.bytes(from: bytes))
                    }
                }
                try Task.checkCancellation()
                request.finishLoading()
            } catch {
                if !Task.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest
    ) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    /// The file's stat, read from the computer the first time it's needed.
    func fileStat() async throws -> ArtifactStat {
        if let stat { return stat }
        let read = try await client.artifactStat(address)
        stat = read
        return read
    }
}

enum ArtifactVideoType {
    /// A generic binary MIME type doesn't tell the player which video format
    /// to open. Use the same filename classification as the Artifacts tab.
    static func binaryFallback(mime: String, title: String?) -> UTType? {
        let type = mime.lowercased().split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard type == "application/octet-stream", let title,
              AgentArtifactKind.ofArtifact(kind: "file", mime: type, title: title) == .video
        else { return nil }
        return UTType(filenameExtension: (title as NSString).pathExtension)
    }
}
