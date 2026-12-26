import Foundation

// MARK: Voice messages

extension FedManagementClient: VoiceMediaTransport {
    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data {
        try await call(method: method, params: params)
    }

    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params)
    }

    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func voiceOperationAvailable(_ method: String) async -> Bool {
        await isOperationAvailable(method)
    }
}
