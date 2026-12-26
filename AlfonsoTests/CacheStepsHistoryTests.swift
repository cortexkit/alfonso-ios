import Foundation
import Testing
@testable import Alfonso

/// The Usage service's recorded pages of a chat that is read back to its start.
/// The app reads only the newest page so far.
struct CacheStepsHistoryTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/usage-cache-steps-history-v1")

    private static func decoded(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(body: Data(contentsOf: folder.appendingPathComponent(name)),
                                            method: FedOperation.usageCacheSteps.rawValue)
    }

    @Test(arguments: [("reply-model-runner-1-newest", 2, true), ("reply-model-runner-2-middle", 2, true),
                      ("reply-model-runner-3-oldest", 2, false), ("reply-omp-1-newest", 2, true),
                      ("reply-omp-2-oldest", 1, false)])
    func everyPageReads(name: String, steps: Int, earlier: Bool) throws {
        let reply = try JSONDecoder().decode(UsageCacheStepsReply.self, from: Self.decoded(name + ".json"))
        #expect(reply.steps.count == steps && reply.earlierSteps == earlier)
        #expect(reply.undatedSteps == (reply.harness == "omp" ? 1 : 0))
    }

    @Test func aRefusalIsToldByItsCode() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.folder.appendingPathComponent("rejected").path)
        #expect(names.count == 4)
        for name in names {
            #expect(throws: (any Error).self, "\(name)") { try Self.decoded("rejected/" + name) }
            do { _ = try Self.decoded("rejected/" + name) } catch { #expect(error.managementCode == "invalid_request", "\(name)") }
        }
    }
}
