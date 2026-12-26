import Foundation

/// A settled share's photo copies and file summaries wait here for the app to
/// add them to its sent records.
struct ShareDeliveredPhotos: Codable {
    let item: ShareInboxItem
    let clientMessageID: String
    let confirmed: Bool
    var files: [File]? = nil
    var uploadedPaths: [String]? = nil

    struct File: Codable, Equatable {
        let name: String
        let mime: String
        let byteCount: Int
    }

    static func folder(_ root: URL) -> URL { root.appendingPathComponent("DeliveredPhotos", isDirectory: true) }
    func save(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try ShareFolder.writeDurably(encoder.encode(self), to: Self.folder(root).appendingPathComponent(item.id + ".json"))
    }
    static func load(from root: URL) -> [Self] {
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
    func remove(from root: URL) {
        try? FileManager.default.removeItem(at: Self.folder(root).appendingPathComponent(item.id + ".json"))
    }
}
