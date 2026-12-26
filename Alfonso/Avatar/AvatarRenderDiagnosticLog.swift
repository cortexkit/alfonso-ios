import Foundation

/// A bounded diagnostic record for avatar rows that should have passed the registry gate.
///
/// Unsupported types and versions are intentionally absent: independently-versioned clients
/// routinely encounter those rows, so recording them would turn compatibility into noise.
actor AvatarRenderDiagnosticLog {
    static var shared: AvatarRenderDiagnosticLog { AppStores.current.avatarFailures }
    static let entryLimit = 50

    struct Entry: Codable, Equatable, Sendable {
        let at: Date
        let detail: String
    }

    private let fileURL: URL
    private var loaded = false
    private var entries: [Entry] = []

    init(directory: URL? = nil) {
        let base = directory ?? AppStores.current.places.own
        fileURL = base.appendingPathComponent("avatar-render-failures.json")
    }

    func record(_ detail: String, at: Date = Date()) {
        load()
        entries.append(Entry(at: at, detail: detail))
        if entries.count > Self.entryLimit {
            entries.removeFirst(entries.count - Self.entryLimit)
        }
        save()
    }

    func forgetAll() {
        loaded = true
        entries = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    func all() -> [Entry] {
        load()
        return entries
    }

    func summary() -> String {
        load()
        guard let newest = entries.last else { return "No malformed avatar has been seen." }
        let stamp = DateFormatter()
        stamp.dateStyle = .short
        stamp.timeStyle = .short
        return "\(entries.count) malformed avatar(s) · newest \(stamp.string(from: newest.at))\n\(newest.detail)"
    }

    private func load() {
        guard loaded == false else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
