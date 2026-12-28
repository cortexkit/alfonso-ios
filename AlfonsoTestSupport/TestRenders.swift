import Foundation

/// Where render tests save review pictures, when someone asked for them.
///
/// Pictures are for a person reviewing a change, never for an assertion, so
/// an ordinary run writes none and leaves the checkout untouched. Set
/// `MOCK_RENDER_DIR` (passed to the test process as
/// `TEST_RUNNER_MOCK_RENDER_DIR`) to a folder to get them; docs/testing.md has
/// the command. A test keeps drawing and checking either way.
enum TestRenders {
    private static var path: String? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty else { return nil }
        return path
    }

    static var isEnabled: Bool { path != nil }

    /// The named subfolder of the picture folder, created on demand, or nil
    /// when no pictures were asked for.
    static func folder(_ name: String) throws -> URL? {
        guard let path else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
