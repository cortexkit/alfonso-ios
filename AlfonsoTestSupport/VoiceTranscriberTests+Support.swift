import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// A computer as the voice pipeline sees it: answers from the held samples,
/// and a record of every call.
final class FakeVoiceTransport: VoiceMediaTransport, @unchecked Sendable {
    struct Call {
        let method: String
        let params: [String: Any]
        let payloadCount: Int?
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.withLock { _calls } }
    func methods() -> [String] { calls.map(\.method) }
    func params(of method: String) -> [[String: Any]] { calls.filter { $0.method == method }.map(\.params) }

    var selectAvailable = true
    var prepareAvailable = true
    /// Successive answers to the catalog's append limit; the last repeats.
    var limits: [Int] = [2_097_152]
    private var limitReads = 0
    /// Answers to `route.select`, in order; the last repeats.
    var choices: [Result<Data, VoiceRefusal>] = []
    private var selects = 0
    var loseSelectionReply = false
    var selectionError: (any Error)?
    var settlementError: (any Error)?
    var callErrors: [String: any Error] = [:]
    var selectAfterAppend = false
    var settledSelection: Data?
    private var _settledEffects: [String] = []
    private var _settledMethods: [String] = []
    var settledEffects: [String] { lock.withLock { _settledEffects } }
    var settledMethods: [String] { lock.withLock { _settledMethods } }
    /// Answers to `media.submit`, in order; the last repeats.
    var submits: [Result<Data, VoiceRefusal>] = []
    private var submitCount = 0
    /// Answers to `media.status`, in order; the last repeats.
    var statuses: [Data] = []
    private var statusCount = 0
    /// Held while the upload begins, so a test can choose the phone before it.
    var beginDelay: Duration?
    var beforeTracked: (@Sendable (String) async throws -> Void)?
    /// Appends that fail with a transport error before any answer.
    var failingAppends: Set<Int> = []
    private var appendCount = 0
    private var received = 0
    var total = 0

    private func record(_ method: String, _ params: [String: any Sendable], payload: Int? = nil) {
        lock.withLock { _calls.append(Call(method: method, params: params, payloadCount: payload)) }
    }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        record(method, params)
        if let error = callErrors[method] { throw error }
        switch method {
        case VoiceWire.Method.status:
            let index = lock.withLock { () -> Int in defer { statusCount += 1 }; return statusCount }
            return statuses[min(index, statuses.count - 1)]
        case VoiceWire.Method.result:
            return try VoiceSamples.mediaResult("result_done")
        case VoiceWire.Method.uploadStatus:
            return try VoiceSamples.json(["state": "open", "received": lock.withLock { received }])
        case VoiceWire.Method.prepare:
            return try VoiceSamples.json([String: Any]())
        case VoiceWire.Method.contextForAgent:
            return try VoiceSamples.mediaResult(params["if_version"] == nil ? "context_full" : "context_unchanged")
        default:
            throw VoiceRefusal(code: "unexpected_\(method)")
        }
    }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await beforeTracked?(method)
        if method == VoiceWire.Method.uploadBegin, let beginDelay { try await Task.sleep(for: beginDelay) }
        record(method, params)
        if let error = callErrors[method] { throw error }
        func reply(_ data: Data) -> ManagementTrackedReply { ManagementTrackedReply(body: data, effect: nil) }
        switch method {
        case VoiceWire.Method.select:
            if selectAfterAppend {
                let deadline = ContinuousClock.now + .seconds(30)
                while !lock.withLock({ total > 0 && received == total }), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(1))
                }
                #expect(lock.withLock { total > 0 && received == total })
                // Let the staged upload finish before routing returns its choice.
                try await Task.sleep(for: .milliseconds(50))
            }
            if let selectionError {
                throw ManagementTrackedCallError(effect: "selection-effect", underlying: selectionError)
            }
            if loseSelectionReply {
                throw ManagementTrackedCallError(
                    effect: "selection-effect", underlying: URLError(.networkConnectionLost))
            }
            let index = lock.withLock { () -> Int in defer { selects += 1 }; return selects }
            return reply(try choices[min(index, choices.count - 1)].get())
        case VoiceWire.Method.uploadBegin:
            lock.withLock { total = params["bytes"] as? Int ?? 0 }
            return reply(try VoiceSamples.json(["upload_id": "example-upload-voice"]))
        case VoiceWire.Method.uploadCommit:
            let begin = try #require(self.params(of: VoiceWire.Method.uploadBegin).last)
            return reply(try VoiceSamples.json([
                "state": "committed", "sha256": begin["sha256"]!, "mime": begin["mime"]!, "bytes": begin["bytes"]!,
            ]))
        case VoiceWire.Method.submit:
            let index = lock.withLock { () -> Int in defer { submitCount += 1 }; return submitCount }
            return reply(try submits[min(index, submits.count - 1)].get())
        case VoiceWire.Method.cancel:
            return reply(try VoiceSamples.json([String: Any]()))
        default:
            throw VoiceRefusal(code: "unexpected_\(method)")
        }
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lock.withLock {
            _settledEffects.append(effect)
            _settledMethods.append(method)
        }
        if let settledSelection { return settledSelection }
        if let settlementError { throw settlementError }
        throw VoiceRefusal(code: "unexpected_settle")
    }

    func voiceAppendPayloadLimit() async throws -> Int {
        lock.withLock {
            defer { limitReads += 1 }
            return limits[min(limitReads, limits.count - 1)]
        }
    }

    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data {
        record(VoiceWire.Method.uploadAppend, params, payload: payload.count)
        if let error = callErrors[VoiceWire.Method.uploadAppend] { throw error }
        let index = lock.withLock { () -> Int in defer { appendCount += 1 }; return appendCount }
        if failingAppends.contains(index) {
            // The piece arrived, but its answer was lost.
            lock.withLock { received = (params["offset"] as? Int ?? 0) + payload.count }
            throw URLError(.networkConnectionLost)
        }
        let now = lock.withLock { () -> Int in
            received = (params["offset"] as? Int ?? 0) + payload.count
            return received
        }
        return try VoiceSamples.json(["received": now])
    }

    func voiceOperationAvailable(_ method: String) async -> Bool {
        switch method {
        case VoiceWire.Method.select: selectAvailable
        case VoiceWire.Method.prepare: prepareAvailable
        default: true
        }
    }
}

final class FakePhoneRecognizer: VoicePhoneRecognizer, @unchecked Sendable {
    var supportsOnDevice = true
    var language = "en-US"
    var text = "Spoken on the phone."
    private let lock = NSLock()
    private var _heard: [[String]] = []
    var heard: [[String]] { lock.withLock { _heard } }

    func transcribe(_ url: URL, contextualStrings: [String]) async throws -> String {
        lock.withLock { _heard.append(contextualStrings) }
        return text
    }
}
