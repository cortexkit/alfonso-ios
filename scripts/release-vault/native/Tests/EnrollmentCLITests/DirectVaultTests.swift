import Darwin
import Foundation
import SubcClient
import Testing
@testable import EnrollmentCLI

/// The adapter's own connection rules, without a vault.
struct DirectVaultTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("direct-vault-\(UUID().uuidString)")

    /// A connection file with made-up keys that names one endpoint.
    private func connectionFile(host: String, port: Int) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("connection.json")
        let body: [String: Any] = [
            "schema": SCHEMA_VERSION, "wire_version": Int(PROTOCOL_VERSION), "endpoints": [["host": host, "port": port]],
            "key": [Int](repeating: 7, count: MIN_KEY_LEN), "daemon_id": [Int](repeating: 9, count: DAEMON_ID_LEN),
            "pid": 1, "daemon_ver": "test",
        ]
        try JSONSerialization.data(withJSONObject: body).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file.path
    }

    /// 192.0.2.1 is reserved for documentation, so nothing answers there.
    @Test(arguments: [("192.0.2.1", LocalEndpointError.nonLoopbackIPv4), ("localhost", .nonNumericHost)])
    func onlyAVaultOnThisComputerIsAsked(host: String, refusal: LocalEndpointError) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = DirectVault(connectionFile: try connectionFile(host: host, port: 9))
        await #expect(throws: refusal) { try await vault.connect() }
    }

    @Test func aSilentVaultEndsTheConnection() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // It listens, so the connection opens, but it never says anything.
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { name -> Bool in
                bind(listener, name, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, name, &length) == 0
            }
        } ? Int(UInt16(bigEndian: address.sin_port)) : nil
        let vault = DirectVault(connectionFile: try connectionFile(host: "127.0.0.1", port: #require(port)),
                                timeout: .milliseconds(300))
        await #expect(throws: SubcTimeoutError.connect) { try await vault.connect() }
    }
}
