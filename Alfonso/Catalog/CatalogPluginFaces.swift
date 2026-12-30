import Foundation
import Observation
import SignedKit

/// The names and logos of the Catalog's plugins, for lists that name a plugin
/// but don't show the Catalog, such as Sign-ins & keys.
///
/// Kept on disk, so a list opens with its logos in place. The Catalog's public
/// list needs no account and says nothing about this person.
@MainActor @Observable
final class CatalogPluginFaces {
    struct Face: Codable, Equatable, Sendable {
        let title: String
        /// The logo's SHA-256, as `CatalogLogoStore` takes it.
        let logo: String?

        var logoHash: CatalogLogoHash? { logo.flatMap(CatalogLogoHash.init) }
    }

    /// What one walk through the list has found. A part of it doesn't say that a plugin is gone.
    struct Found: Sendable {
        var faces: [String: Face] = [:]
        var isWhole = false
    }

    typealias Read = @Sendable () async -> Found

    static var shared: CatalogPluginFaces { AppStores.current.catalogPluginFaces }

    /// Tests run inside the app, so there the shared store never uses the
    /// network or another run's file.
    static func makeShared(file: URL, online: Bool) -> CatalogPluginFaces {
        guard online, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return CatalogPluginFaces(read: nil, file: nil, now: { ContinuousClock.now })
        }
        let client = CatalogPublicClient()
        return CatalogPluginFaces(read: { await found(at: client) }, file: file, now: { ContinuousClock.now })
    }

    /// By package name, such as `@cortexkit/plugin-linear`.
    private(set) var faces: [String: Face]
    @ObservationIgnored private let read: Read?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var readAt: ContinuousClock.Instant?
    @ObservationIgnored private var reading: Task<Void, Never>?

    nonisolated static let readGap: Duration = .seconds(3_600)

    init(read: Read?, file: URL?, now: @escaping @MainActor () -> ContinuousClock.Instant) {
        self.read = read
        self.file = file
        self.now = now
        faces = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Face].self, from: $0) } ?? [:]
    }

    subscript(plugin: String?) -> Face? { plugin.flatMap { faces[$0] } }

    /// Reads the Catalog's list, at most once an hour. A walk that didn't reach
    /// the end adds what it found and is tried again the next time.
    @discardableResult
    func refresh() -> Task<Void, Never>? {
        if let reading { return reading }
        guard let read, readAt.map({ now() - $0 >= Self.readGap }) ?? true else { return nil }
        let task = Task { [weak self] in
            let result = await read()
            self?.take(result)
        }
        reading = task
        return task
    }

    func clear() {
        readAt = nil
        faces = [:]
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func take(_ result: Found) {
        reading = nil
        let (found, isWhole) = (result.faces, result.isWhole)
        guard !found.isEmpty else { return }
        if isWhole { readAt = now() }
        let next = isWhole ? found : faces.merging(found) { _, new in new }
        guard next != faces else { return }
        faces = next
        if let file, let data = try? JSONEncoder().encode(next) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: The public list

    private struct Page: Decodable {
        struct Row: Decodable {
            struct Icon: Decodable { let sha256: String }

            let kind: String
            let name: String
            let title: String?
            let icon: Icon?
        }

        /// A row that this version can't read doesn't take the others with it.
        struct Lenient: Decodable {
            let row: Row?
            init(from decoder: any Decoder) throws { row = try? Row(from: decoder) }
        }

        let schema: String
        let packages: [Lenient]
        let cursor: String?
    }

    /// Goes through the pages of the registry's list, 40 of them at most.
    nonisolated static func found(at client: CatalogPublicClient) async -> Found {
        var found = Found(), cursor: String?
        for _ in 0..<40 {
            // A plus sign in a cursor would read as a space.
            let after = cursor.flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.map { "&cursor=\($0)" } ?? ""
            guard case let .answer(status, body) = await client.answer(to: "/v1/browse?limit=50" + after, within: .seconds(60)), status == 200,
                  let page = try? JSONDecoder().decode(Page.self, from: body), page.schema == "ck-catalog-browse/v1" else { return found }
            for row in page.packages.compactMap({ $0.row }) where row.kind == "plugin" {
                found.faces[row.name] = Face(title: CatalogPackageLabel.title(CatalogJSON.title(row.title), for: row.name), logo: row.icon.flatMap { CatalogLogoHash($0.sha256) }?.text)
            }
            guard let next = page.cursor, !next.isEmpty else {
                found.isWhole = true
                return found
            }
            cursor = next
        }
        return found
    }
}
