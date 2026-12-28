import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer connection that also carries voice messages and calls, as
/// `FedManagementClient` does.
private final class VoiceConnection: ModuleRoutingClient, RealtimeTransport, @unchecked Sendable {
    func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { throw CancellationError() }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        throw CancellationError()
    }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }

    func voiceCall(_ method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    func voiceCallTracked(_ method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        throw CancellationError()
    }
    func voiceSettledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        throw CancellationError()
    }
    func voiceAppendPayloadLimit() async throws -> Int { 0 }
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data { Data() }
    func voiceOperationAvailable(_ method: String) async -> Bool { true }
}

/// A chat's client is built by Home as `SessionRouteBinding.reader`, never as
/// the bare connection. Voice messages and calls must still reach the
/// computer's connection through it, or a real iPhone never offers them.
@Suite @MainActor
struct ChatVoiceTransportTests {
    @Test(arguments: [SessionRoute.occipital])
    func aChatClientReachesTheComputerForVoiceMessagesAndCalls(route: SessionRoute) {
        let connection = VoiceConnection()
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "ses_voice", route: route)
        let client = binding.reader(over: connection, allowsStop: true)
        #expect((client.realtimeTransport as? VoiceConnection) === connection)
        #expect((client.voiceTransport as? VoiceConnection) === connection)
    }

    @Test func aChatWhoseRouteIsUnknownOffersNeither() {
        let binding = SessionRouteBinding(computer: 0, harness: "opencode", session: "ses_voice", route: nil)
        let client = binding.reader(over: VoiceConnection(), allowsStop: true)
        #expect(client.realtimeTransport == nil)
        #expect(client.voiceTransport == nil)
    }
}
