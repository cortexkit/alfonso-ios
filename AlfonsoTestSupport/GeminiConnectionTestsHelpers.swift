import Foundation
import Synchronization
import Testing
import WebRTC
@testable import Alfonso

@MainActor
enum GeminiConnectionTestsHelpers {
    /// A flag a test's task sets on the main actor.
    @MainActor final class Flag {
        var value = false
    }

    nonisolated static func offer(in request: URLRequest) -> String {
        let object = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
        return object?["offer_sdp"] as? String ?? ""
    }

    @MainActor
    enum AnswerWriter {
        static func answer(for offer: String, candidate: String?) async throws -> String {
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let answerer = try #require(WebRTCShared.factory.peerConnection(
                with: configuration, constraints: constraints, delegate: nil))
            defer { answerer.close() }
            try await WebRTCShared.setRemote(answerer, RTCSessionDescription(type: .offer, sdp: offer),
                                             failure: GeminiConnectionError.answerRejected)
            var sdp: String = try await withCheckedThrowingContinuation { continuation in
                answerer.answer(for: constraints) { description, error in
                    if let description, error == nil { continuation.resume(returning: description.sdp) }
                    else { continuation.resume(throwing: GeminiConnectionError.answerRejected) }
                }
            }
            if let candidate {
                // Google's answers carry an empty ICE foundation; place one in
                // the first media section, the way the vendor's SDP has it.
                var lines = sdp.components(separatedBy: "\r\n")
                let mid = try #require(lines.firstIndex { $0.hasPrefix("a=mid:") })
                lines.insert(candidate, at: mid + 1)
                sdp = lines.joined(separator: "\r\n")
            }
            return sdp
        }
    }
}
