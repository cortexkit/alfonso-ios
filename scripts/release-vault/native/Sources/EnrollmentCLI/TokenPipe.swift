import Darwin

/// The caller's private pipe, the only place an Apple token is ever written.
struct TokenPipe {
    private let descriptor: Int32

    /// Accepts only the writing end of an unnamed pipe the caller passed on.
    /// 0, 1 and 2 are refused because they usually lead to a terminal or log.
    init?(descriptor: Int32) {
        var info = stat()
        guard descriptor >= 3, fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return nil }
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, flags & O_ACCMODE == O_WRONLY else { return nil }
        // A named pipe has a path that another program could open too.
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &path) != 0 else { return nil }
        self.descriptor = descriptor
    }

    /// Writes everything or throws. A reader that has gone away, or that lets
    /// the pipe stay full for `limit`, ends the write instead of the process.
    func write(_ bytes: [UInt8], within limit: Duration) throws {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { throw CommandFailure.pipeClosed }
        defer { _ = fcntl(descriptor, F_SETFL, flags) }
        let deadline = ContinuousClock.now + limit
        var rest = bytes[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                rest = rest.dropFirst(count)
                continue
            }
            guard count < 0, errno == EAGAIN || errno == EINTR, ContinuousClock.now < deadline else {
                throw CommandFailure.pipeClosed
            }
            usleep(10_000)
        }
    }
}
