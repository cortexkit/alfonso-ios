import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct BackupExclusionTests {
    @Test func everythingButTheSettingsStaysOutOfABackup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Share", "Library"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("log".utf8).write(to: folder.appendingPathComponent("connections.json"))

        BackupExclusion.excludeChildren(of: folder)

        func isExcluded(_ name: String) throws -> Bool? {
            try folder.appendingPathComponent(name).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try isExcluded("Share") == true)
        #expect(try isExcluded("connections.json") == true)
        #expect(try isExcluded("Library") != true)
    }

    @MainActor @Test func theAppsOwnFolderIsMarkedAtLaunch() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        BackupExclusion.applyAtLaunch()
        #expect(try support.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
