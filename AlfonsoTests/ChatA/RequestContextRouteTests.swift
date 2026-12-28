import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct RequestContextRouteTests {
    @Test(arguments: [true, false])
    func sessionRouteUsesTheOccipitalGrant(_ granted: Bool) async throws {
        let base = ReaderProbe(granted: granted)
        let reader = try #require(ModuleRoutedClient.sessionReader(over: base))
        let chat = SessionRouteClient(
            base: reader, lifetime: SessionRouteLifetime(), computerID: nil,
            allowedSessionOperations: ModuleRoutedClient.sessionReadOperations)

        let reply = try await RequestContextReply.read(using: chat, harness: "opencode2", session: "ses_head")
        let probe = ReaderProbe.Event.probe(method: "session.request_context", module: "occipital")
        if granted {
            // A refusal from the reader still proves the read reached it.
            #expect(reply == .noPlan)
            #expect(await base.events == [probe, .call(
                method: "session.request_context", module: "occipital",
                params: ["harness": "opencode2", "session": "ses_head"])])
        } else {
            #expect(reply == .missingOperation)
            #expect(await base.events == [probe])
        }
    }

    @Test func requestContextIsAQueuedRead() {
        #expect(FedOperation.sessionRequestContext.schedulesAsRead)
    }

    private actor ReaderProbe: ModuleRoutingClient {
        enum Event: Equatable, Sendable {
            case probe(method: String, module: String?)
            case call(method: String, module: String?, params: [String: String])
        }

        let granted: Bool
        private(set) var events: [Event] = []

        init(granted: Bool) { self.granted = granted }

        func isOperationAvailable(_ method: String) async -> Bool {
            events.append(.probe(method: method, module: nil))
            return false
        }

        func isOperationAvailable(_ method: String, module: String) async -> Bool {
            events.append(.probe(method: method, module: module))
            return granted && method == "session.request_context" && module == "occipital"
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            events.append(.call(method: method, module: nil, params: params.compactMapValues { $0 as? String }))
            throw ManagementCallError(message: "Unexpected default route")
        }

        func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
            events.append(.call(method: method, module: module, params: params.compactMapValues { $0 as? String }))
            throw ManagementCallError(message: "No plan in force", code: "no_plan")
        }

        func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
        }
    }
}
