import Foundation
import Synchronization

/// The folder in which a demo keeps what the person does in it, for as long as
/// it runs.
struct DemoFolder: Sendable {
    private static let mark = "Demo-"
    /// Those of this launch. What an earlier one left behind is removed while
    /// a demo may already run.
    private static let ours = Mutex<Set<String>>([])

    let url: URL

    init(in parent: URL = FileManager.default.temporaryDirectory) {
        let name = Self.mark + UUID().uuidString
        _ = Self.ours.withLock { $0.insert(name) }
        url = parent.appendingPathComponent(name, isDirectory: true)
    }

    /// Removes it now, and again a little later: a draft or a picture that was
    /// just being written makes its folder anew.
    func remove() {
        try? FileManager.default.removeItem(at: url)
        Task.detached(priority: .utility) { [url] in
            for wait in [1, 5, 30] {
                try? await Task.sleep(for: .seconds(wait))
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// iOS may end the app while a demo runs, and its folder stays then.
    @discardableResult
    static func removeThoseLeftBehind(in parent: URL = FileManager.default.temporaryDirectory) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
            for name in names where name.hasPrefix(mark) && !ours.withLock({ $0.contains(name) }) {
                try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
            }
        }
    }
}
