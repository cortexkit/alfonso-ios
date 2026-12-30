import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite
struct FleetConnectVaultTests {
    private typealias S = FlowInstallGrantsSamples

    private enum Pretag {
        static let folder = TestFolders.fixtures
            .appendingPathComponent("connect-flow-v2")
        static let distinctIDsFolder = folder.deletingLastPathComponent()
            .appendingPathComponent("connect-flow-v2.2")
    }

    @Test func pretagSamplesArePinnedIncludingTheDesktopCases() throws {
        let sums = try Data(contentsOf: Pretag.folder.appendingPathComponent("SHA256SUMS"))
        let readme = try Data(contentsOf: Pretag.folder.appendingPathComponent("README.md"))
        let data = try Data(contentsOf: Pretag.folder.appendingPathComponent("cases.json"))
        #expect(S.sha256(sums) == "095e9e1253cc64c28b629f8a3924cf45100c08cac44c99c8efcf10cb8482aac8")
        #expect(S.sha256(readme) == "71bd41de7db20c42dd4c819b4c813bf87f7d6b7db054ee1213524242925f3119")
        #expect(String(decoding: sums, as: UTF8.self) == "\(S.sha256(data))  cases.json\n")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: Pretag.folder.path)) == ["README.md", "SHA256SUMS", "cases.json"])
    }

    @Test func distinctFilingIDSamplesArePinnedByteForByte() throws {
        let folder = Pretag.distinctIDsFolder
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        let cases = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        #expect(S.sha256(sums) == "80a4b8e784bc3c035d2062f880eb4a769d0237cd86cc66ba6a5e86737636bb46")
        #expect(String(decoding: sums, as: UTF8.self) == "\(S.sha256(cases))  cases.json\n")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["README.md", "SHA256SUMS", "cases.json"])
    }
}
