import Foundation
import UIKit

/// A view that shows a website's icon and wants to hear when it arrives or
/// goes away.
@MainActor
package protocol SiteIconWatcher: AnyObject {
    func siteIconChanged()
}

/// Website icons by host: kept in memory and on disk under the app's caches
/// folder, fetched again after 30 days, and left alone for 7 days after a
/// website had no usable icon. At most four websites are fetched at once,
/// and a website already being fetched is never fetched twice.
///
/// Nothing here ever reports an error: a website without an icon simply
/// keeps the row's generic mark.
@MainActor
package final class SiteIconStore {
    /// The app's store. Unit tests run inside the app, so there it never
    /// touches the network: a row drawn by a test keeps its generic mark
    /// unless the test passes a store of its own.
    package static var shared: SiteIconStore { AppStores.current.siteIcons }

    package static func makeShared(directory: URL) -> SiteIconStore {
        SiteIconStore(
            network: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? SiteIconURLSessionNetwork() : nil,
            directory: directory)
    }

    /// What the disk keeps per host: when it was decided, and the icon's
    /// PNG bytes, or none for a website without a usable icon.
    package struct Record: Codable, Equatable, Sendable {
        package let host: String
        package let savedAt: Date
        package let png: Data?

        package init(host: String, savedAt: Date, png: Data?) {
            self.host = host
            self.savedAt = savedAt
            self.png = png
        }
    }

    private struct WeakWatcher { weak var watcher: (any SiteIconWatcher)? }

    private let fetcher: SiteIconFetcher?
    private let directory: URL?
    private let clock: @Sendable () -> Date
    private let limit: Int
    private var records: [String: Record] = [:]
    private var images: [String: UIImage] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var waiting: [(host: String, done: CheckedContinuation<Void, Never>)] = []
    private var running = 0
    private var watchers: [String: [WeakWatcher]] = [:]

    /// `network` nil makes a store that never fetches. `directory` nil keeps
    /// icons in memory only.
    package init(network: (any SiteIconNetwork)?, directory: URL?, clock: @escaping @Sendable () -> Date = { Date() },
         limit: Int = SiteIconPolicy.concurrentFetches) {
        fetcher = network.map { SiteIconFetcher(network: $0) }
        self.directory = directory
        self.clock = clock
        self.limit = max(1, limit)
    }

    /// The icon to draw for `host` right now, if one is known.
    package func image(for host: String) -> UIImage? {
        images[host]
    }

    /// Calls `watcher.siteIconChanged()` whenever `host`'s icon arrives or
    /// goes away, for as long as the watcher lives.
    package func watch(_ host: String, _ watcher: any SiteIconWatcher) {
        var list = watchers[host, default: []].filter { $0.watcher != nil }
        if !list.contains(where: { $0.watcher === watcher }) { list.append(WeakWatcher(watcher: watcher)) }
        watchers[host] = list
    }

    /// Asks for `host`'s icon because a row showing it is on screen. Returns
    /// the work that settles it, shared by every caller while it runs, or
    /// nil when nothing needs doing: the host is refused, the store never
    /// fetches, or what it has is still fresh.
    @discardableResult
    package func want(_ raw: String) -> Task<Void, Never>? {
        guard fetcher != nil, let host = SiteIconPolicy.acceptableName(raw) else { return nil }
        if let task = tasks[host] { return task }
        if let record = records[host], isFresh(record) { return nil }
        let task = Task { await self.settle(host) }
        tasks[host] = task
        return task
    }

    package func clear() {
        records = [:]
        images = [:]
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func isFresh(_ record: Record) -> Bool {
        let age = clock().timeIntervalSince(record.savedAt)
        return age < (record.png == nil ? SiteIconPolicy.missLifetime : SiteIconPolicy.hitLifetime)
    }

    private func settle(_ host: String) async {
        defer { tasks[host] = nil }
        if records[host] == nil, let directory {
            let stored = await Task.detached { Self.read(host, in: directory) }.value
            if let stored { apply(stored) }
        }
        if let record = records[host], isFresh(record) { return }
        guard let fetcher else { return }
        await withCheckedContinuation { waiting.append((host, $0)); startWaiting() }
        let png = await fetcher.fetch(site: host)
        running -= 1
        startWaiting()
        let record = Record(host: host, savedAt: clock(), png: png)
        apply(record)
        if let directory { await Task.detached { Self.write(record, in: directory) }.value }
    }

    /// Lets queued fetches start while fewer than the limit are running.
    private func startWaiting() {
        while running < limit, !waiting.isEmpty {
            running += 1
            waiting.removeFirst().done.resume()
        }
    }

    private func apply(_ record: Record) {
        records[record.host] = record
        let image = record.png.flatMap { UIImage(data: $0) }
        let changed = image != nil || images[record.host] != nil
        images[record.host] = image
        guard changed else { return }
        for entry in watchers[record.host] ?? [] { entry.watcher?.siteIconChanged() }
    }

    // MARK: Disk

    /// Hosts are already plain DNS names (letters, digits, hyphens and
    /// dots), so each one names its own file safely.
    nonisolated private static func file(_ host: String, in directory: URL) -> URL {
        directory.appending(path: "\(host).json", directoryHint: .notDirectory)
    }

    nonisolated private static func read(_ host: String, in directory: URL) -> Record? {
        guard let data = try? Data(contentsOf: file(host, in: directory)),
              let record = try? JSONDecoder().decode(Record.self, from: data), record.host == host
        else { return nil }
        return record
    }

    nonisolated private static func write(_ record: Record, in directory: URL) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(record.host, in: directory), options: .atomic)
    }
}
