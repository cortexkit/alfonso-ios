import Darwin

/// The installed CortexKit service of this user.
public enum InstalledService {
    /// The service's connection file, relative to the home folder. The same
    /// path is defined by `PROD_CONNECTION_RELATIVE_PATH` in the subconscious
    /// repository (crates/subc-transport/src/connection_file.rs).
    static let connectionFilePath = ".local/share/cortexkit/run/subc-connection.json"

    /// The only connection file the uploader ever uses. The home folder comes
    /// from the user database, so no environment variable, argument or working
    /// directory can point the uploader at another service.
    public static func connectionFile() throws -> String {
        try FileEnrollmentLock.homeDirectory(uid: geteuid()) + "/" + connectionFilePath
    }
}
