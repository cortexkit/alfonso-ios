import Foundation

/// Only public model lists, names and the last reported head configuration live here.
/// Each computer has its own files, under the app's Application Support folder.
@MainActor
enum ModelPickerCache {
    static func file(computer: String, name: String) -> URL? {
        let key = computer.utf8.map { String(format: "%02x", $0) }.joined()
        return AppStores.current.places.modelPicker.appendingPathComponent("\(key)/\(name).json")
    }

    static func load<T: Decodable>(_ type: T.Type, from file: URL?) -> T? {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: file)) }
        catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }
}

/// Writes are ordered and atomic; disk work never sits on the presentation path.
@MainActor
final class ModelPickerCacheWriter {
    private var task: Task<Void, Never>?

    func save<T: Encodable>(_ value: T, to file: URL?) {
        guard let file, let data = try? JSONEncoder().encode(value) else { return }
        let previous = task
        task = Task.detached(priority: .utility) {
            await previous?.value
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch { /* A cache is optional; the in-memory answer still serves the picker. */ }
        }
    }

    func flush() async { await task?.value }
}
