import Foundation
@testable import Alfonso

/// Lets existing scripted page fixtures exercise the module-routed reader.
/// Numbered pages without an explicit version share one stable fixture frame.
func occipitalTestReader(_ base: any ManagementClient) -> any ManagementClient {
    if base.readsOccipitalTranscript { return base }
    return ModuleRoutedClient(base: OccipitalTestRouting(base: base),
                       module: ModuleRoutedClient.sessionReaderModule,
                       operations: ModuleRoutedClient.sessionReadOperations)
}

func occipitalTestSender(_ base: any ManagementClient) -> ModuleRoutedClient {
    ModuleRoutedClient(base: OccipitalTestRouting(base: base), module: ModuleRoutedClient.sessionReaderModule,
        operations: ModuleRoutedClient.sessionReadOperations
            .union([FedOperation.sessionEnqueueUserMessage.rawValue, FedOperation.sessionStop.rawValue])
            .union(ModuleRoutedClient.uploadOperations).union(ModuleRoutedClient.commandOperations))
}

func liveOccipitalTestSender(client: any ManagementClient, session: String,
                             route: SessionRoute? = .occipital, harness: String? = "opencode") -> LiveAlfonChatSender {
    LiveAlfonChatSender(client: occipitalTestSender(client), session: session, route: route, harness: harness)
}

private actor OccipitalTestRouting: ModuleRoutingClient {
    let base: any ManagementClient
    private var frame: String?
    nonisolated var computerID: String? { base.computerID }

    init(base: any ManagementClient) { self.base = base }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await base.call(method: method, params: params)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String,
                    dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        guard module == ModuleRoutedClient.sessionReaderModule else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        if let routing = base as? any ModuleRoutingClient {
            return try await routing.uploadCall(method: method, params: params, payload: payload,
                module: module, dispatchAllowed: dispatchAllowed)
        }
        return try await base.uploadCall(method: method, params: params, payload: payload,
            dispatchAllowed: dispatchAllowed)
    }

    func uploadPayloadLimit(module: String) async throws -> Int {
        if let routing = base as? any ModuleRoutingClient { return try await routing.uploadPayloadLimit(module: module) }
        return try await base.uploadPayloadLimit()
    }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        guard module == ModuleRoutedClient.sessionReaderModule else {
            throw ManagementCallError(message: "unexpected fixture module")
        }
        if let claim = params["claim"] as? [String: any Sendable], let held = claim["heldVersion"] as? String {
            frame = held
        }
        let data: Data
        if let routing = base as? any ModuleRoutingClient {
            data = try await routing.call(method: method, params: params, module: module)
        } else {
            data = try await base.call(method: method, params: params)
        }
        guard method == FedOperation.sessionTranscriptPage.rawValue,
              var page = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        if let version = page["version"] as? String { frame = version; return data }
        guard let messages = page["messages"] as? [[String: Any]],
              frame != nil
                || messages.contains(where: { ($0["messageId"] as? String)?.isEmpty != false }) else { return data }
        frame = frame ?? "fixture-frame"
        page["version"] = frame
        return try JSONSerialization.data(withJSONObject: page)
    }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        guard module == ModuleRoutedClient.sessionReaderModule else {
            throw ManagementCallError(message: "unexpected fixture module")
        }
        if let routing = base as? any ModuleRoutingClient {
            return try await routing.watch(method: method, params: params, module: module)
        }
        return try await base.watch(method: method, params: params)
    }

    func isOperationAvailable(_ method: String) async -> Bool { await base.isOperationAvailable(method) }
    func isOperationAvailable(_ method: String, module: String) async -> Bool {
        guard module == ModuleRoutedClient.sessionReaderModule else { return false }
        if let routing = base as? any ModuleRoutingClient {
            return await routing.isOperationAvailable(method, module: module)
        }
        return await base.isOperationAvailable(method)
    }
}
