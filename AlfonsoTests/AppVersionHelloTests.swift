import Foundation
@testable import SubcFed
import Testing
@testable import Alfonso

/// What a computer is told of this phone's app when a session opens, held
/// against Connected Devices' own samples of it.
struct AppVersionHelloTests {
    private static func samples() throws -> [[String: Any]] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/app-version-v1/hello.json")
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(object["cases"] as? [[String: Any]])
    }

    private static func sent(_ info: [String: Any]) throws -> [String: String]? {
        let frame = FedHelloCodec.buildLocalHello(
            policy: try FedManagementClient.helloPolicy(info: info), incarnation: "i", ledgerEpoch: "e", connectionAttemptID: nil)
        guard let value = frame.header["app_version"] else { return nil }
        return try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(value))
    }

    /// The app sends what the computer accepts, and leaves out what it would ignore.
    @Test func theAppSendsExactlyWhatAComputerReads() throws {
        var accepted = 0, ignored = 0
        for sample in try Self.samples() {
            let name = try #require(sample["name"] as? String), header = try #require(sample["header"] as? [String: Any])
            let read = sample["app_version"] as? [String: String]
            guard let said = header["app_version"] as? [String: Any], Set(said.keys).isSubset(of: ["version", "build"]) else { continue }
            let info = ["CFBundleShortVersionString": said["version"], "CFBundleVersion": said["build"]].compactMapValues(\.self)
            #expect(try Self.sent(info) == read, "\(name)")
            if read == nil { ignored += 1 } else { accepted += 1 }
        }
        #expect(accepted == 2 && ignored >= 8)
    }

    @Test func theTestedAppNamesItsOwnBuild() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let sent = try #require(try Self.sent(info))
        #expect(sent["version"]?.isEmpty == false && sent["build"]?.isEmpty == false)
    }

    /// Every ordinary session goes through this one place.
    @Test func theSessionsProfileCarriesIt() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        #expect(source.components(separatedBy: "FedPeerProfile(").count == 2)
        #expect(source.contains("helloPolicy: Self.helloPolicy(info: Bundle.main.infoDictionary ?? [:])"))
    }
}
