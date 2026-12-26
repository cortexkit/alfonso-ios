import Foundation
import SubcFed

/// A runner's or Chat Views' answer that it can't take a message now, but may
/// take the same message later. The message never ran and nothing was recorded.
struct RunnerRefusal: Equatable, Sendable {
    /// The shortest wait between two tries of the same message.
    static let minimumWait: Duration = .seconds(30)

    var runnerCode: String?
    var cause: String?
    /// The wait the refusal names, never less than `minimumWait`. Nil when it
    /// names none.
    var namedWait: Duration?

    /// The code when what holds the message back is the Fonso's account.
    var accountCode: String? {
        switch runnerCode {
        case "account_limit_exhausted", "account_selection_refused", "concurrency_full": runnerCode
        default: nil
        }
    }

    var retryDelay: Duration { namedWait ?? Self.minimumWait }

    /// The earliest next try, for a refusal that arrived at `now`.
    func retryAt(after now: Date) -> Date {
        let parts = retryDelay.components
        return now.addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }
}

/// How long the outbox goes on trying a message that is refused for now. Saved
/// with the message, so the end stays the same after a restart.
struct RunnerRefusalWait: Codable, Equatable, Sendable {
    static let limit: TimeInterval = 10 * 60

    /// The first refusal, or the time it named.
    private(set) var countsFrom: Date
    private(set) var runnerCode: String?
    private(set) var cause: String?
    /// Whether the latest try never reached Occipital. Such a message waits
    /// without an end, until a refusal shows that it got through again.
    var suspended = false

    var end: Date { countsFrom.addingTimeInterval(Self.limit) }

    init(_ refusal: RunnerRefusal, at now: Date) {
        countsFrom = refusal.namedWait == nil ? now : refusal.retryAt(after: now)
        runnerCode = refusal.runnerCode
        cause = refusal.cause
    }

    mutating func note(_ refusal: RunnerRefusal, at now: Date) {
        // Only a named wait longer than the limit moves the end. The last try
        // before the end nearly always names a time just past it, so if short
        // waits counted, a busy account would keep the message trying forever.
        let named = refusal.retryAt(after: now)
        if refusal.namedWait != nil, named.timeIntervalSince(now) > Self.limit, named > end { countsFrom = named }
        runnerCode = refusal.runnerCode
        cause = refusal.cause
        suspended = false
    }
}

extension Error {
    /// Occipital does not store a message refused by the runner. Only its explicit transient
    /// class permits an automatic resend; uploads and other routes stay unchanged.
    func transientRunnerRefusal(on route: SessionRoute?) -> RunnerRefusal? {
        guard route == .occipital,
              case let .moduleError(code, _, _, detail) = managementFedFailure,
              code == "runner_refused",
              case let .object(fields)? = detail,
              fields["class"] == .string("transient") else { return nil }
        var refusal = RunnerRefusal()
        if case let .string(runnerCode)? = fields["runnerCode"] { refusal.runnerCode = runnerCode }
        switch fields["cause"] {
        case nil, .null?: break
        case let .string(cause)?: refusal.cause = cause
        // A cause this phone can't read is still a cause, and a missing one
        // means that the AI model list was withdrawn.
        default: refusal.cause = ""
        }
        if case let .integer(milliseconds)? = fields["retryAfterMs"] {
            refusal.namedWait = max(RunnerRefusal.minimumWait, .milliseconds(milliseconds))
        }
        return refusal
    }
}

/// Why a chat can't use the computer's list of AI models: the `cause` a runner
/// sends beside the code `catalog_withdrawn`.
enum ModelListProblem: Equatable, Sendable {
    static let code = "catalog_withdrawn"

    /// CortexKit withdrew the list.
    case withdrawn
    /// The list can't be checked, or is trusted again but wasn't read yet.
    case unchecked
    /// The list is trusted, but isn't the one that a reply or a waiting
    /// message began with.
    case replaced

    /// Nil for a cause this phone doesn't know, which must not be worded as a
    /// withdrawn list.
    init?(cause: String?) {
        switch cause {
        case nil: self = .withdrawn
        case "trust_record_unreadable", "model_list_refresh_failed": self = .unchecked
        case "model_list_replaced": self = .replaced
        default: return nil
        }
    }

    /// Why a message waits. Nil when the general sentence fits better.
    func waiting(computerName: String?) -> String? {
        switch self {
        case .withdrawn: "CortexKit no longer trusts its list of AI models."
        case .unchecked: "\(computerName ?? "The computer") can't check the list of AI models right now."
        case .replaced: nil
        }
    }

    /// Why a message didn't reach the Fonso.
    func unsent(computerName: String?) -> String {
        switch self {
        case .withdrawn: "CortexKit no longer trusts its list of AI models."
        case .unchecked: "\(computerName ?? "The computer") couldn't check the list of AI models."
        case .replaced: "The list of AI models changed before this message was sent."
        }
    }

    /// Why a reply stopped between two of its steps.
    func stoppedReply(computerName: String?) -> String {
        switch self {
        case .withdrawn: "The reply stopped: CortexKit no longer trusts its list of AI models."
        case .unchecked: "The reply stopped: \(computerName ?? "the computer") couldn't check the list of AI models."
        case .replaced: "The reply stopped because the list of AI models changed. Send a message to continue."
        }
    }
}
