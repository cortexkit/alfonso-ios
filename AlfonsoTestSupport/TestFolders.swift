import Foundation

/// Source-tree folders for tests that read samples or app sources from disk.
///
/// Tests live in per-area folders and shared helpers live in this library, so
/// `#filePath` at a test's call site no longer sits beside `Fixtures`.
enum TestFolders {
    /// `<checkout>/AlfonsoTests`, which holds `Fixtures`.
    static let tests = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("AlfonsoTests", isDirectory: true)
    /// `<checkout>/AlfonsoTests/Fixtures`.
    static let fixtures = tests.appendingPathComponent("Fixtures", isDirectory: true)
    /// The checkout root.
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}
