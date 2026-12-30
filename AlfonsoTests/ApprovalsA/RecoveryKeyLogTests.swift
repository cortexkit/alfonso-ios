import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the phone's disk keeps of the recovery keys it has said yes to.
struct RecoveryKeyLogTests {
    private typealias Entry = RecoveryKeyLog.Entry

    private let log = RecoveryKeyLog(folder: FileManager.default.temporaryDirectory.appending(path: "recovery-\(UUID())", directoryHint: .isDirectory))

    private func entry(_ id: String, on computer: String = "studio", envelope: String = "e") -> Entry {
        .init(computer: computer, id: id, statementSha256: String(repeating: "a", count: 64), envelopeSha256: String(repeating: envelope, count: 64),
              pairing: String(repeating: "1", count: 32))
    }

    private func files() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: log.folder, includingPropertiesForKeys: nil) }

    @Test func eachRequestHasOneEntryAndOnlyTheSameOneIsDeleted() throws {
        defer { log.forgetAll() }
        #expect(try log.entries().isEmpty)
        let first = entry("el_1"), other = entry("el_1", on: "laptop"), newer = entry("el_1", envelope: "f")
        try log.write(first)
        try log.write(other)
        #expect(try Set(log.entries().map(\.computer)) == ["studio", "laptop"])
        try log.write(newer)
        try log.delete(first)
        #expect(try log.entries().count == 2 && log.entries().contains(newer))
        try log.delete(newer)
        try log.delete(newer)
        #expect(try log.entries() == [other])
        #expect(try log.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        log.forgetAll()
        #expect(try log.entries().isEmpty)
    }

    @Test(arguments: ["damaged", "empty", "another request's"])
    func oneUnreadableEntryMakesTheWholeLogUnreadable(_ how: String) throws {
        defer { log.forgetAll() }
        try log.write(entry("el_1"))
        try log.write(entry("el_2"))
        let file = try #require(files().first)
        switch how {
        case "damaged": try Data(#"{"computer":"studio","id":"el_1"}"#.utf8).write(to: file)
        case "empty": try Data().write(to: file)
        default: try JSONEncoder().encode(entry("el_3")).write(to: file)
        }
        #expect(throws: (any Error).self) { try log.entries() }
    }

    /// The app ended while it wrote. That answer never left.
    @Test func anEntryThatWasNotWrittenToItsEndDoesNotCount() throws {
        defer { log.forgetAll() }
        try log.write(entry("el_1"))
        try Data("{".utf8).write(to: log.folder.appendingPathComponent("half.json.part"))
        #expect(try log.entries().map(\.id) == ["el_1"])
    }

    @Test func theLogGoesWithTheAccount() {
        let places = AppPlaces(support: log.folder, caches: log.folder, group: { nil })
        #expect(places.ofTheAccount.contains(places.recoveryKeys))
    }
}
