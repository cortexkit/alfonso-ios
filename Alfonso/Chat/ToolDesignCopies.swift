import Foundation
import Synchronization

/// How tools want their calls and notices drawn, kept on the phone for all
/// chats. A chat opens with its kept messages before the computer answers, and
/// the words of a call and the card of a notice are made from this.
final class ToolDesignCopies: Sendable {
    private struct Kept: Codable {
        var views: [String: ToolDisplayView] = [:]
        var templates: [String: String] = [:]
        /// When a chat last showed a view, by the view's name.
        var used: [String: Date] = [:]
    }

    private struct State {
        var kept: Kept?
        var isWriting = false
    }

    /// How many views are kept. All computers of one person together have
    /// fewer.
    static let mostViews = 400

    private let file: URL
    private let state = Mutex(State())
    /// Held while the file is written or deleted, so that a write that has
    /// begun can't bring back what is just being deleted.
    private let fileInUse = Mutex(())

    private let mayKeep: @Sendable () -> Bool

    init(file: URL, mayKeep: @escaping @Sendable () -> Bool = { true }) {
        self.file = file
        self.mayKeep = mayKeep
    }

    /// What is kept. Read from the disk the first time, so ask for it once off
    /// the main thread when the app starts.
    var held: ToolDisplayCache {
        state.withLock { state in
            let kept = kept(&state)
            return ToolDisplayCache(views: kept.views, templates: kept.templates)
        }
    }

    /// Keeps what a chat has learned.
    func keep(_ shown: ToolDisplayCache, now: Date = .now) {
        let writes = state.withLock { state -> Bool in
            var kept = kept(&state)
            var changed = false
            for (name, view) in shown.views {
                if kept.views[name].map({ $0.revision < view.revision }) ?? true {
                    kept.views[name] = view
                    changed = true
                }
                kept.used[name] = now
            }
            for (name, template) in shown.templates where kept.templates[name] == nil {
                kept.templates[name] = template
                changed = true
            }
            guard changed else { return false }
            Self.shorten(&kept)
            state.kept = kept
            defer { state.isWriting = true }
            return !state.isWriting
        }
        guard writes else { return }
        Task.detached(priority: .utility) { [self] in
            try? await Task.sleep(for: .seconds(1))
            write()
        }
    }

    func clear() {
        state.withLock { $0.kept = Kept() }
        fileInUse.withLock { _ in try? FileManager.default.removeItem(at: file) }
    }

    func storedBytes() -> Int64 {
        // A URL remembers the size it was asked for before.
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func kept(_ state: inout State) -> Kept {
        if let kept = state.kept { return kept }
        // A file of another version is forgotten; everything can be read again.
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        state.kept = kept
        return kept
    }

    private func write() {
        fileInUse.withLock { _ in
            let kept = state.withLock { state in
                state.isWriting = false
                return state.kept
            }
            // The copies can have been deleted since this write was planned.
            guard let kept, !kept.views.isEmpty || !kept.templates.isEmpty, mayKeep(), let data = try? JSONEncoder().encode(kept) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private static func shorten(_ kept: inout Kept) {
        guard kept.views.count > mostViews else { return }
        let stay = kept.used.sorted { $0.value > $1.value }.prefix(mostViews * 3 / 4).map(\.key)
        kept.used = kept.used.filter { stay.contains($0.key) }
        kept.views = kept.views.filter { kept.used[$0.key] != nil }
        let templates = Set(kept.views.values.flatMap { [$0.row, $0.page].compactMap(\.self) })
        kept.templates = kept.templates.filter { templates.contains($0.key) }
    }
}
