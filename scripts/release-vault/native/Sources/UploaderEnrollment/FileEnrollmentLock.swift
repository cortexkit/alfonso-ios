import Darwin
import Foundation
import os

/// An exclusive `flock` on an empty file in a private directory under the
/// user's home directory: `~/.alfonso-ios-release-enrollment/enrollment.lock`.
/// A lock someone else holds is refused at once, or after `waitUpTo`.
///
/// The home directory comes from the user database for the effective user ID,
/// never from `HOME` or the working directory. Every component is opened
/// without following symbolic links and checked: the home directory must be
/// owned by the user and not writable by group or others, the lock directory
/// must be owned by the user with mode 0700, and the lock file must be a
/// regular, empty, single-link file owned by the user with mode 0600. The file
/// never holds data. The lock lasts until the handle is released or the
/// process exits.
public struct FileEnrollmentLock: EnrollmentLock {
    static let directoryName = ".alfonso-ios-release-enrollment"
    static let fileName = "enrollment.lock"

    enum LockError: Error {
        case home
        case parent
        case directory
        case file
        case busy
        case replaced
    }

    /// nil means the user's home directory from the user database.
    private let parentOverride: String?
    private let waitUpTo: Duration

    public init(waitUpTo: Duration = .zero) {
        self.parentOverride = nil
        self.waitUpTo = waitUpTo
    }

    /// Places the lock directory under `parentDirectory` instead of the home
    /// directory. Tests only.
    init(parentDirectory: String, waitUpTo: Duration = .zero) {
        self.parentOverride = parentDirectory
        self.waitUpTo = waitUpTo
    }

    public func acquire() throws -> any EnrollmentLockHandle {
        let uid = geteuid()
        let parentPath = try parentOverride ?? Self.homeDirectory(uid: uid)

        let parent = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw LockError.parent }
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0,
              Self.isDirectory(parentInfo), parentInfo.st_uid == uid,
              parentInfo.st_mode & (S_IWGRP | S_IWOTH) == 0
        else { throw LockError.parent }

        if mkdirat(parent, Self.directoryName, 0o700) != 0, errno != EEXIST { throw LockError.directory }
        let directory = openat(parent, Self.directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw LockError.directory }
        defer { close(directory) }
        var directoryInfo = stat()
        guard fstat(directory, &directoryInfo) == 0,
              Self.isDirectory(directoryInfo), directoryInfo.st_uid == uid,
              directoryInfo.st_mode & 0o7777 == 0o700
        else { throw LockError.directory }

        let file = openat(directory, Self.fileName, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw LockError.file }
        do {
            var fileInfo = stat()
            guard fstat(file, &fileInfo) == 0,
                  fileInfo.st_mode & S_IFMT == S_IFREG, fileInfo.st_uid == uid,
                  fileInfo.st_nlink == 1, fileInfo.st_size == 0,
                  fileInfo.st_mode & 0o7777 == 0o600
            else { throw LockError.file }
            let deadline = ContinuousClock.now + waitUpTo
            while flock(file, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline else { throw LockError.busy }
                usleep(10_000)
            }
            // The names may have been swapped between opening and locking;
            // the lock only counts if both names still lead to what was locked.
            var namedFile = stat()
            var namedDirectory = stat()
            guard fstatat(directory, Self.fileName, &namedFile, AT_SYMLINK_NOFOLLOW) == 0,
                  namedFile.st_dev == fileInfo.st_dev, namedFile.st_ino == fileInfo.st_ino,
                  fstatat(parent, Self.directoryName, &namedDirectory, AT_SYMLINK_NOFOLLOW) == 0,
                  namedDirectory.st_dev == directoryInfo.st_dev, namedDirectory.st_ino == directoryInfo.st_ino
            else { throw LockError.replaced }
        } catch {
            close(file)
            throw error
        }
        return Handle(descriptor: file)
    }

    private static func isDirectory(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR
    }

    static func homeDirectory(uid: uid_t) throws -> String {
        var entry = passwd()
        var found: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 4096)
        // Copy pw_dir while the getpwuid_r buffer and passwd record are still in scope.
        return try buffer.withUnsafeMutableBufferPointer { bytes in
            try withUnsafeMutablePointer(to: &entry) { record in
                let status = getpwuid_r(uid, record, bytes.baseAddress, bytes.count, &found)
                guard status == 0, found == record, let directory = record.pointee.pw_dir,
                      let path = String(validatingCString: directory), path.hasPrefix("/") else { throw LockError.home }
                return path
            }
        }
    }

    /// Closing the descriptor releases the lock. The empty file stays in place
    /// so every run locks the same file.
    /// A second release does nothing, so it can never close a descriptor
    /// number the process has since reused.
    private final class Handle: EnrollmentLockHandle {
        private let descriptor: OSAllocatedUnfairLock<Int32?>

        init(descriptor: Int32) {
            self.descriptor = OSAllocatedUnfairLock(initialState: descriptor)
        }

        func release() {
            let open = descriptor.withLock { value in
                defer { value = nil }
                return value
            }
            if let open { close(open) }
        }
    }
}
