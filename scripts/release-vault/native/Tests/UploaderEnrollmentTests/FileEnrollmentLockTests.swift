import Darwin
import Foundation
import Testing
@testable import UploaderEnrollment

/// Runs the real file lock against a scratch parent directory inside the
/// package's build folder instead of the home directory.
@Suite struct FileEnrollmentLockTests {
    let parent: String
    var directory: String { parent + "/.alfonso-ios-release-enrollment" }
    var file: String { directory + "/enrollment.lock" }
    var lock: FileEnrollmentLock { FileEnrollmentLock(parentDirectory: parent) }

    init() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = package.appending(path: ".build/lock-tests").path(percentEncoded: false)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        parent = root + "/" + UUID().uuidString
        try #require(mkdir(parent, 0o700) == 0)
    }

    private func mode(_ path: String) throws -> mode_t {
        var info = stat()
        try #require(lstat(path, &info) == 0)
        return info.st_mode & 0o7777
    }

    @Test func createsAPrivateEmptyLockFileAndHoldsItExclusively() throws {
        let handle = try lock.acquire()
        #expect(try mode(directory) == 0o700)
        #expect(try mode(file) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["enrollment.lock"])

        // A second holder in the same process opens its own descriptor, which
        // flock treats as a separate holder.
        #expect(throws: FileEnrollmentLock.LockError.busy) { try lock.acquire() }
        handle.release()
        handle.release()

        let again = try lock.acquire()
        again.release()
        var info = stat()
        #expect(stat(file, &info) == 0 && info.st_size == 0)
    }

    @Test func waitsForABusyLockOnlyAsLongAsAllowed() throws {
        let handle = try lock.acquire()
        let patient = FileEnrollmentLock(parentDirectory: parent, waitUpTo: .milliseconds(100))
        #expect(throws: FileEnrollmentLock.LockError.busy) { try patient.acquire() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { handle.release() }
        try FileEnrollmentLock(parentDirectory: parent, waitUpTo: .seconds(5)).acquire().release()
    }

    @Test func refusesASymbolicLinkInPlaceOfTheLockFile() throws {
        try #require(mkdir(directory, 0o700) == 0)
        let target = directory + "/target"
        try #require(FileManager.default.createFile(atPath: target, contents: nil, attributes: [.posixPermissions: 0o600]))
        try #require(symlink(target, file) == 0)
        #expect(throws: FileEnrollmentLock.LockError.file) { try lock.acquire() }
    }

    @Test func refusesAHardLinkedLockFile() throws {
        try #require(mkdir(directory, 0o700) == 0)
        try #require(FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o600]))
        try #require(link(file, directory + "/second") == 0)
        #expect(throws: FileEnrollmentLock.LockError.file) { try lock.acquire() }
    }

    @Test func refusesALockFileOthersCanRead() throws {
        try #require(mkdir(directory, 0o700) == 0)
        try #require(FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o644]))
        #expect(throws: FileEnrollmentLock.LockError.file) { try lock.acquire() }
    }

    @Test func refusesALockFileHoldingData() throws {
        try #require(mkdir(directory, 0o700) == 0)
        try #require(FileManager.default.createFile(atPath: file, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600]))
        #expect(throws: FileEnrollmentLock.LockError.file) { try lock.acquire() }
    }

    @Test func refusesADirectoryInPlaceOfTheLockFile() throws {
        try #require(mkdir(directory, 0o700) == 0)
        try #require(mkdir(file, 0o700) == 0)
        #expect(throws: FileEnrollmentLock.LockError.file) { try lock.acquire() }
    }

    @Test func refusesALockDirectoryOthersCanEnter() throws {
        try #require(mkdir(directory, 0o700) == 0)
        try #require(chmod(directory, 0o755) == 0)
        #expect(throws: FileEnrollmentLock.LockError.directory) { try lock.acquire() }
    }

    @Test func refusesASymbolicLinkInPlaceOfTheLockDirectory() throws {
        let target = parent + "/elsewhere"
        try #require(mkdir(target, 0o700) == 0)
        try #require(symlink(target, directory) == 0)
        #expect(throws: FileEnrollmentLock.LockError.directory) { try lock.acquire() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target).isEmpty)
    }

    @Test func refusesAParentOthersCanWrite() throws {
        try #require(chmod(parent, 0o770) == 0)
        #expect(throws: FileEnrollmentLock.LockError.parent) { try lock.acquire() }
        #expect(!FileManager.default.fileExists(atPath: directory))
    }

    @Test func readsAnAbsoluteHomeFromTheUserDatabase() throws {
        let path = try FileEnrollmentLock.homeDirectory(uid: geteuid())
        #expect(path.hasPrefix("/") && path.utf8.count > 1)
    }

    @Test func refusesASymlinkAboveTheParentDirectory() throws {
        let alias = parent + "-alias"
        let nested = parent + "/child"
        try #require(mkdir(nested, 0o700) == 0)
        try #require(symlink(parent, alias) == 0)
        defer { unlink(alias) }
        #expect(throws: FileEnrollmentLock.LockError.parent) {
            try FileEnrollmentLock(parentDirectory: alias + "/child").acquire()
        }
    }

    @Test func refusesAParentReachedThroughASymbolicLink() throws {
        let alias = parent + "-alias"
        try #require(symlink(parent, alias) == 0)
        defer { unlink(alias) }
        #expect(throws: FileEnrollmentLock.LockError.parent) { try FileEnrollmentLock(parentDirectory: alias).acquire() }
    }
}
