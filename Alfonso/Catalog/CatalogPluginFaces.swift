import Foundation
import Observation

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

    typealias Read = @Sendable () async -> CatalogBrowseResult

    static var shared: CatalogPluginFaces { AppStores.current.catalogPluginFaces }

    /// Tests run inside the app, so there the shared store never uses the
    /// network or another run's file.
    static func makeShared(file: URL, online: Bool) -> CatalogPluginFaces {
        guard online, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return CatalogPluginFaces(read: nil, file: nil, now: { ContinuousClock.now })
        }
        let reader = CatalogPublicReader(client: CatalogPublicClient())
        return CatalogPluginFaces(read: { await reader.refresh() }, file: file, now: { ContinuousClock.now })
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

    private func take(_ result: CatalogBrowseResult) {
        reading = nil
        let found = Dictionary(result.packages.filter { $0.kind == "plugin" }.map {
            ($0.name, Face(title: $0.displayTitle, logo: $0.logoHash?.text))
        }, uniquingKeysWith: { first, _ in first })
        guard !found.isEmpty else { return }
        let isWhole = !result.isStale && !result.isPartial
        if isWhole { readAt = now() }
        let next = isWhole ? found : faces.merging(found) { _, new in new }
        guard next != faces else { return }
        faces = next
        if let file, let data = try? JSONEncoder().encode(next) { try? data.write(to: file, options: .atomic) }
    }
}
