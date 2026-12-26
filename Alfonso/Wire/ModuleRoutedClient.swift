import Foundation

/// A client that can send an operation to a module of its computer other than
/// the one that serves it by default.
///
/// Every screen reaches a computer through one client, and each operation
/// normally goes to one module (`FedManagementClient.moduleOverrides`). A
/// session that a different module serves is read by naming that module per
/// call, over the same connection: a second client would open a second
/// connection, and a computer keeps only one per phone.
protocol ModuleRoutingClient: ManagementClient {
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data
    func uploadPayloadLimit(module: String) async throws -> Int
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data
    /// `callTracked` sent to `module`, so a lost reply can be read back by its
    /// effect id (`ManagementClient.settledOutcome`).
    func callTracked(method: String, params: [String: any Sendable], module: String) async throws -> ManagementTrackedReply
    func callTracked(method: String, params: [String: any Sendable], module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration, module: String) async throws -> Data
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch
    func isOperationAvailable(_ method: String, module: String) async -> Bool
}

extension ModuleRoutingClient {
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration, module: String) async throws -> Data {
        try await settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func callTracked(method: String, params: [String: any Sendable], module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        return try await callTracked(method: method, params: params, module: module)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Data {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }

    func uploadPayloadLimit(module: String) async throws -> Int {
        throw UndispatchedCallError(ManagementCallError(message: "Project uploads are unavailable."))
    }

    /// Clients without a transport store (fixtures, doubles) send the call
    /// untracked: there is no effect id, so nothing can be read back.
    func callTracked(method: String, params: [String: any Sendable], module: String) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params, module: module), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }
}

/// Sends a fixed set of operations to one module and everything else as its
/// base client would.
///
/// All conversation transcripts use Occipital. Non-chat operations keep the
/// base client's normal destination.
struct ModuleRoutedClient: ManagementClient {
    let base: any ModuleRoutingClient
    let module: String
    let operations: Set<String>

    /// The module that serves Broca sessions to the app, and the reads the
    /// app makes of one such session: its transcript and live text, and its
    /// details (model and token use) for the work card.
    static let sessionReaderModule = ChatRouting.readerModule
    static let uploadOperations: Set<String> = [
        FedOperation.uploadBegin.rawValue, FedOperation.uploadChunk.rawValue,
        FedOperation.uploadStatus.rawValue, FedOperation.uploadFinish.rawValue,
        FedOperation.uploadAbort.rawValue,
        FedOperation.uploadPlace.rawValue,
    ]
    static let sessionReadOperations: Set<String> = [
        FedOperation.sessionMedia.rawValue,
        FedOperation.sessionChatWatch.rawValue,
        FedOperation.sessionChatRead.rawValue,
        FedOperation.sessionTranscriptPage.rawValue,
        FedOperation.sessionDetails.rawValue,
        // Tool rows read each call's record, its detail page and the record
        // watch for the same session. A chat route lets through only the
        // session operations listed here, so a missing one reads as never
        // granted and the rows lose their outcome, duration and page.
        FedOperation.sessionToolDetail.rawValue,
        FedOperation.sessionViewRead.rawValue,
        FedOperation.sessionRequestContext.rawValue,
    ]

    /// What a person does in a head's chat. A worker's chat is read only.
    static let sessionWriteOperations: Set<String> = [
        FedOperation.sessionEnqueueUserMessage.rawValue,
        FedOperation.sessionStop.rawValue,
        FedOperation.sessionChatTakeBack.rawValue,
    ]

    /// The relay operations of the commands a person runs on a head chat's
    /// session (user-commands/v1), which Occipital serves.
    static let commandOperations: Set<String> = [
        FedOperation.commandsList.rawValue,
        FedOperation.commandsPreview.rawValue,
        FedOperation.commandsRun.rawValue,
    ]

    static func requiresRecordedRoute(_ method: String) -> Bool {
        sessionReadOperations.contains(method) || uploadOperations.contains(method) || commandOperations.contains(method)
            || sessionWriteOperations.contains(method)
    }

    /// A client that reads one session's transcript from Occipital, or nil when
    /// `base` can't route by module (fixtures and test doubles can't).
    static func sessionReader(over base: any ManagementClient) -> ModuleRoutedClient? {
        guard let routing = base as? any ModuleRoutingClient else { return nil }
        return ModuleRoutedClient(
            base: routing, module: sessionReaderModule, operations: sessionReadOperations)
    }

    /// Head chats may enqueue messages and run commands as well as read.
    /// Worker readers retain their read-only operation set.
    static func sessionSender(over base: any ManagementClient) -> ModuleRoutedClient? {
        guard let routing = base as? any ModuleRoutingClient else { return nil }
        return ModuleRoutedClient(
            base: routing, module: sessionReaderModule,
            operations: sessionReadOperations.union(sessionWriteOperations)
                .union(uploadOperations).union(commandOperations))
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard permitsChatOperation(method) else { throw UndispatchedCallError(SessionRoutePending()) }
        return operations.contains(method)
            ? try await base.call(method: method, params: params, module: module)
            : try await base.call(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        guard permitsChatOperation(method) else { throw UndispatchedCallError(SessionRoutePending()) }
        return operations.contains(method)
            ? try await base.callTracked(method: method, params: params, module: module)
            : try await base.callTracked(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard permitsChatOperation(method) else { throw UndispatchedCallError(SessionRoutePending()) }
        return operations.contains(method)
            ? try await base.callTracked(method: method, params: params, module: module, dispatchAllowed: dispatchAllowed)
            : try await base.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
    }

    /// All modules share the outcome store. Keep the original route so a
    /// retained refusal can be attributed without consulting today's catalog.
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        if operations.contains(method) {
            return try await base.settledOutcome(ofEffect: effect, method: method, timeout: timeout, module: module)
        }
        return try await base.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Data {
        guard operations.contains(method), Self.uploadOperations.contains(method) else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        return try await base.uploadCall(method: method, params: params, payload: payload, module: module, dispatchAllowed: dispatchAllowed)
    }

    func uploadPayloadLimit() async throws -> Int {
        guard Self.uploadOperations.isSubset(of: operations) else {
            throw UndispatchedCallError(SessionRoutePending())
        }
        return try await base.uploadPayloadLimit(module: module)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard permitsChatOperation(method) else { throw SessionRoutePending() }
        return operations.contains(method)
            ? try await base.watch(method: method, params: params, module: module)
            : try await base.watch(method: method, params: params)
    }

    /// A chat operation without an Occipital grant must not fall through to prefrontal.
    private func permitsChatOperation(_ method: String) -> Bool {
        let chatOperations = Self.sessionReadOperations.union(Self.sessionWriteOperations)
        return module != Self.sessionReaderModule || !chatOperations.contains(method) || operations.contains(method)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        guard permitsChatOperation(method) else { return false }
        return operations.contains(method)
            ? await base.isOperationAvailable(method, module: module)
            : await base.isOperationAvailable(method)
    }

    var computerID: String? { base.computerID }

    var ownProofReading: OwnProofAnswer.Reading? { base.ownProofReading }

    var vaultMemberID: String? { base.vaultMemberID }
}
