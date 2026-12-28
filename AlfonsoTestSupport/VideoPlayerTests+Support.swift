import AVFoundation
import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Serves `artifact.stat` from a recorded reply, or refuses it, or fails as
/// a lost connection does; counts the stat reads.
actor VideoComputer: ManagementClient {
    private var stat: Data?
    private let offersRanges: Bool
    private let refusal: String?
    private(set) var statCalls = 0

    init(stat: Data?, offersRanges: Bool = true, refusal: String? = nil) {
        self.stat = stat
        self.offersRanges = offersRanges
        self.refusal = refusal
    }

    nonisolated static func sample(_ name: String) throws -> [String: Any] {
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            ArtifactRangeVectorTestsHelpers.directory.appendingPathComponent("\(name).json"))) as? [String: Any])
        let reply = try #require(sample["reply"] as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    func serve(_ stat: Data) { self.stat = stat }

    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.artifactReadRange.rawValue ? offersRanges : true
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.artifactStat.rawValue else {
            throw ManagementCallError(message: "not served: \(method)")
        }
        statCalls += 1
        if let refusal { throw FedFailure.moduleError(code: refusal, message: "refused", detail: nil) }
        guard let stat else { throw ManagementCallError(message: "the connection dropped") }
        return stat
    }
}
