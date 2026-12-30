import Foundation
import SubcFed

/// Sends one request to its computer, once, and says how it ended. `OutboxRules` decides what is sent and when.
///
/// When nobody knows whether a message arrived, `OutboxRules` has it sent again under the same id, by which the computer recognises it.
/// So nothing here looks for a lost answer.
struct SendingCalls: Sendable {
    /// What is to be sent. The service, the operation and the parameters come from `OutboxRules`.
    struct Request: Equatable, Sendable {
        let computer: String
        let service: String
        let operation: String
        /// A JSON object.
        let params: Data
        /// The bytes of a piece of a file.
        var piece: Data? = nil
    }

    /// Nil when this phone isn't paired with that computer any more.
    let client: @Sendable (_ computer: String) async -> (any ManagementClient)?
    var deadline: Duration = .seconds(30)
    /// How much longer to wait for the word that a stopped request hadn't left.
    var grace: Duration = .seconds(2)

    /// `veto` is asked until the request leaves, on any thread, and says why it may not. `leaves` is told when nothing holds the request
    /// back any more. That can be more than once, and the last time counts.
    func run(_ request: Request, veto: @escaping @Sendable () -> CallEnd.NotRun? = { nil }, leaves: @escaping @Sendable () -> Void = {}) async -> CallEnd {
        guard Self.operations[request.service]?.contains(request.operation) == true,
              let json = try? JSONSerialization.jsonObject(with: request.params),
              let params = try? CingulateListReply.sendableJSON(json) as? [String: any Sendable] else { return .didNotRun(.notOffered) }
        guard let client = await client(request.computer) else { return .didNotRun(.noConnection) }
        let way = Way(), first = FirstEnd()
        let mayLeave: @Sendable () -> Bool = {
            if let why = veto() {
                if !way.mayHaveLeft { first.set(.didNotRun(why)) }
                return false
            }
            guard way.pass() else { return false }
            leaves()
            return true
        }
        // Not cancelled when its time is over: what has left goes on, and iOS gives it time in the background.
        Task {
            do { first.set(.answered(try await Self.send(request, params, through: client, mayLeave: mayLeave))) }
            catch { first.set(CallEnd(error, hasLeft: way.mayHaveLeft)) }
        }
        let clock = Task {
            try await Task.sleep(for: deadline)
            guard way.close() else { return first.set(.didNotRun(.noConnection)) }
            try await Task.sleep(for: grace)
            first.set(.unknown)
        }
        defer { clock.cancel() }
        return await first.value()
    }

    private static func send(
        _ request: Request, _ params: [String: any Sendable], through client: any ManagementClient, mayLeave: @escaping @Sendable () -> Bool
    ) async throws -> Data {
        let method = request.operation
        guard request.service != prefrontal else {
            guard let piece = request.piece else {
                return try await client.callTracked(method: method, params: params, dispatchAllowed: mayLeave).body
            }
            guard mayLeave() else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            return try await client.call(method: method, params: params, payload: piece)
        }
        guard let routing = client as? any ModuleRoutingClient else { throw UndispatchedCallError(SessionRoutePending()) }
        return ModuleRoutedClient.uploadOperations.contains(method)
            ? try await routing.uploadCall(method: method, params: params, payload: request.piece, module: request.service, dispatchAllowed: mayLeave)
            : try await routing.callTracked(method: method, params: params, module: request.service, dispatchAllowed: mayLeave).body
    }

    private static let prefrontal = "prefrontal"

    /// Only what sending needs is let through, by the service that has it.
    private static let operations: [String: Set<String>] = [
        prefrontal: Set([FedOperation.roomsPost, .roomsDismissRejected, .attachmentBegin, .attachmentAppend, .attachmentCommit, .attachmentStatus].map(\.rawValue)),
        ChatRouting.readerModule: ModuleRoutedClient.uploadOperations
            .union([FedOperation.sessionEnqueueUserMessage, .sessionRetryUnsent, .sessionChatTakeBack, .sessionChatRead].map(\.rawValue)),
    ]
}

/// Whether a request may still leave, and whether it may have left.
private final class Way: Sendable {
    private struct State { var isClosed = false, wasPassed = false }
    private let state = LockedValue(State())

    var mayHaveLeft: Bool { state.withLock { $0.wasPassed } }

    /// Asked at every step before the request is written.
    func pass() -> Bool {
        state.withLock { state in
            guard !state.isClosed else { return false }
            state.wasPassed = true
            return true
        }
    }

    /// Nothing leaves any more. False when nothing can have left before.
    func close() -> Bool {
        state.withLock { state in
            state.isClosed = true
            return state.wasPassed
        }
    }
}

/// The first of several ends. The others come too late.
private final class FirstEnd: Sendable {
    private struct State { var end: CallEnd?, waiting: CheckedContinuation<CallEnd, Never>? }
    private let state = LockedValue(State())

    func set(_ end: CallEnd) {
        state.withLock { state -> CheckedContinuation<CallEnd, Never>? in
            guard state.end == nil else { return nil }
            state.end = end
            defer { state.waiting = nil }
            return state.waiting
        }?.resume(returning: end)
    }

    func value() async -> CallEnd {
        await withCheckedContinuation { waiting in
            state.withLock { state -> CallEnd? in
                if state.end == nil { state.waiting = waiting }
                return state.end
            }.map { waiting.resume(returning: $0) }
        }
    }
}
