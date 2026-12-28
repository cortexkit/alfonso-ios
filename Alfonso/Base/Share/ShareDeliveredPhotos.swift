import Foundation

/// A settled share's photo copies and file summaries wait here for the app to
/// add them to its sent records.
package struct ShareDeliveredPhotos: Codable {
    package let item: ShareInboxItem
    package let clientMessageID: String
    package let confirmed: Bool
    package var files: [File]? = nil
    package var uploadedPaths: [String]? = nil

    package struct File: Codable, Equatable {
        package let name: String
        package let mime: String
        package let byteCount: Int

        package init(name: String, mime: String, byteCount: Int) {
            self.name = name
            self.mime = mime
            self.byteCount = byteCount
        }
    }

    package static func folder(_ root: URL) -> URL { root.appendingPathComponent("DeliveredPhotos", isDirectory: true) }
    package func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try ShareFolder.writeDurably(encoder.encode(self), to: Self.folder(root).appendingPathComponent(item.id + ".json"))
    }
    package static func load(from root: URL) -> [Self] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: folder(root), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            do {
                return try decoder.decode(Self.self, from: data)
            } catch {
                try? manager.removeItem(at: url)
                return nil
            }
        }
    }
    package func remove(from root: URL) {
        try? FileManager.default.removeItem(at: Self.folder(root).appendingPathComponent(item.id + ".json"))
    }

    package init(item: ShareInboxItem, clientMessageID: String, confirmed: Bool, files: [File]? = nil, uploadedPaths: [String]? = nil) {
        self.item = item
        self.clientMessageID = clientMessageID
        self.confirmed = confirmed
        self.files = files
        self.uploadedPaths = uploadedPaths
    }
}
