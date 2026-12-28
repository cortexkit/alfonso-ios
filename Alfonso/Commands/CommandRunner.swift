import Foundation
import SubcFed

/// What one press of Run came to.
enum CommandRunResult: Equatable, Sendable {
    /// The module's answer.
    case reply(UserCommandRunReply)
    /// The module stayed unavailable through the quiet retries. Nothing ran.
    case unreachable
    /// This phone may not run commands on the computer.
    case notExposed
    /// The run may or may not have happened, and the phone couldn't settle it
    /// within the approval window.
    case uncertain
    /// The module refused the run (an error, not an outcome).
    case refused(code: String?)
    case refusedArgument(field: String)
}

/// Sends one press's `commands.run` request and repeats only that same request.
///
/// The request, request id included, is built once by the caller and never
/// rebuilt here. A module stores each run's answer under its request id, so a
/// repeat under the same id returns the stored answer instead of running
/// twice. A new id for a run whose fate is unknown could run it twice, which
/// is why a lost reply is read back from the connection's record first, and is
/// otherwise repeated only under the same id.
struct CommandRunner {
    let client: any ManagementClient
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// How long one read-back of a lost reply waits for the connection to
    /// settle it.
    var lookupTimeout: Duration = SettledMutation.lookupTimeout

    /// A run needing the module's own approval keeps the call open while it
    /// waits, and the module bounds that wait at five minutes. A reply lost
    /// in that time is read back for this long, with a margin for the
    /// module's answer to arrive.
    static let approvalWindow: Duration = .seconds(5 * 60 + 30)
    /// The quiet waits before each repeat of a run the module couldn't take.
    static let backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]
    /// Answers that the same request can still change: a stop whose own answer got lost on the computer, and a stopped reply that hasn't
    /// ended yet.
    static let unfinished: Set<String> = ["outcome_unknown", "stop_all_turn_not_ended"]

    func run(params: [String: any Sendable]) async -> CommandRunResult {
        let method = FedOperation.commandsRun.rawValue
        let deadline = now() + Self.approvalWindow
        var repeats = 0
        var lostEffect: String?

        /// Whether to send the same request once more after this answer.
        func repeatsAfter(_ result: CommandRunResult) async -> Bool {
            guard case let .reply(reply) = result, Self.unfinished.contains(reply.outcome), repeats < Self.backoff.count, now() < deadline,
                  !Task.isCancelled else { return false }
            try? await sleep(Self.backoff[repeats])
            repeats += 1
            return true
        }

        while true {
            let failure: any Error
            if let effect = lostEffect {
                switch await client.settledMutation(effect: effect, method: method, timeout: lookupTimeout) {
                case .reply(let data):
                    lostEffect = nil
                    let result = Self.decode(data)
                    if await repeatsAfter(result) { continue }
                    return result
                case .refused(let error):
                    lostEffect = nil
                    failure = error
                case .notSent, .indeterminate:
                    // Either it never reached the computer, or the connection
                    // can't say. The module keeps each answer by request id,
                    // so sending the same request again can't run it twice.
                    lostEffect = nil
                    guard repeats < Self.backoff.count, now() < deadline else { return .uncertain }
                    repeats += 1
                    continue
                case .unknown:
                    guard now() < deadline else { return .uncertain }
                    try? await sleep(.seconds(1))
                    continue
                }
            } else {
                do {
                    let reply = try await client.callTracked(method: method, params: params)
                    let result = Self.decode(reply.body)
                    if await repeatsAfter(result) { continue }
                    return result
                } catch let tracked as ManagementTrackedCallError {
                    if let effect = tracked.lostReplyEffect {
                        // The call may be waiting for the module's approval
                        // when the connection gives up on it. The record of
                        // the call settles it, never a fresh request.
                        lostEffect = effect
                        continue
                    }
                    failure = tracked.underlying
                } catch {
                    failure = error
                }
            }

            if Self.isNotExposed(failure) { return .notExposed }
            let code = failure.managementCode
            switch code {
            case "unavailable", "command_unavailable", "command_outcome_unknown", nil:
                // `unavailable` and `command_unavailable` mean nothing ran.
                // `command_outcome_unknown` and a failure with no code may
                // have run, and only a repeat under the same id may settle
                // them. Each repeat sends the very same request.
                guard repeats < Self.backoff.count, !Task.isCancelled else {
                    return code == "unavailable" || code == "command_unavailable" || failure.provedNotSent
                        ? .unreachable : .uncertain
                }
                try? await sleep(Self.backoff[repeats])
                repeats += 1
            default:
                if let field = CommandArgumentRefusal.field(in: failure) { return .refusedArgument(field: field) }
                return .refused(code: code)
            }
        }
    }

    static func decode(_ data: Data) -> CommandRunResult {
        guard let reply = try? UserCommandRunReply.decode(data) else { return .uncertain }
        return .reply(reply)
    }

    /// A run this phone isn't granted: the computer doesn't expose
    /// `commands.run` to it, or refuses it as not permitted.
    static func isNotExposed(_ error: any Error) -> Bool {
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure { return true }
        return ["not_exposed", "fed_not_exposed", "not_permitted", "forbidden", "unauthorized",
                "caller_not_admitted", "fed_unknown_operation", "unknown_method"]
            .contains(error.managementCode ?? "")
    }
}
