import Foundation

struct CatalogDirectoryEntry: Equatable, Sendable {
    let id: String?
    let category: String?
    let name: String?
    let plugin: String?
    let platforms: [String]?
    let authMethod: String?
}

enum CatalogDirectoryDecodeError: Error, Equatable {
    case invalidSnapshot
}

enum CatalogDirectoryDecoder {
    /// A snapshot has no follow-up operation. In particular, `next_cursor` is
    /// deliberately not decoded into a request the reader could accidentally
    /// issue against the changes feed.
    static func decode(_ data: Data) throws -> [CatalogDirectoryEntry] {
        guard let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any],
              let rawEntries = object["entries"] as? [Any]
        else { throw CatalogDirectoryDecodeError.invalidSnapshot }

        return rawEntries.compactMap { value in
            guard let object = value as? [String: Any],
                  object["status"] as? String == "active",
                  object["state"] as? String == "listed"
            else { return nil }

            let connect = object["connect"] as? [String: Any]
            let auth = connect?["auth"] as? [String: Any]
            return CatalogDirectoryEntry(
                id: object["id"] as? String,
                category: object["category"] as? String,
                name: object["name"] as? String,
                plugin: object["plugin"] as? String,
                platforms: CatalogJSON.strings(connect?["platforms"]),
                authMethod: auth?["method"] as? String)
        }
    }
}

enum CatalogDirectoryState: Equatable, Sendable {
    case off
    case loading
    case loaded([CatalogDirectoryEntry])
    case failed
}

actor CatalogDirectoryReader {
    private let client: CatalogPublicClient
    private var generation = 0
    private var activeRead: Task<Data, Error>?
    private(set) var state: CatalogDirectoryState = .off

    init(client: CatalogPublicClient) {
        self.client = client
    }

    func refresh() async -> CatalogDirectoryState {
        guard !Task.isCancelled else { return state }
        generation += 1
        let generation = self.generation
        activeRead?.cancel()
        state = .loading

        let read = Task { try await client.directorySnapshot() }
        activeRead = read
        do {
            let data = try await withTaskCancellationHandler {
                try await read.value
            } onCancel: {
                read.cancel()
            }
            try Task.checkCancellation()
            let entries = try CatalogDirectoryDecoder.decode(data)
            guard self.generation == generation else { return state }
            state = .loaded(entries)
        } catch {
            guard self.generation == generation else { return state }
            state = Task.isCancelled ? .off : .failed
        }
        activeRead = nil
        return state
    }

    /// Opting out, losing eligibility, or ending the Catalog session withdraws
    /// the current request and prevents its late reply from restoring entries.
    func reset() {
        generation += 1
        activeRead?.cancel()
        activeRead = nil
        state = .off
    }
}
