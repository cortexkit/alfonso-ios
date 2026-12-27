import Foundation
import SubcFed

/// A runner's or Chat Views' answer that it can't take a message now, but may
/// take the same message later. The message never ran and nothing was recorded.
struct RunnerRefusal: Equatable, Sendable {
    /// The shortest wait between two tries of the same message.
    static let minimumWait: Duration = .seconds(30)

    var runnerCode: String?
    var cause: String?
    /// The folder a refusal names, for a chat that waits for one.
    var path: String?
    /// The wait the refusal names, never less than `minimumWait`. Nil when it
    /// names none.
    var namedWait: Duration?
    /// The computer's own reason. Only the message's card says it; the tries go by the members above.
    var told: RefusalReason?

    /// The code when what holds the message back is the Fonso's account.
    var accountCode: String? {
        switch runnerCode {
        case "account_limit_exhausted", "account_selection_refused", "concurrency_full": runnerCode
        default: nil
        }
    }

    /// The code of a chat whose last reply is paused. It takes no message meanwhile, and `cause` is the pause's reason.
    static let pausedCode = "run_paused"
    /// The cause of a runner that can't open its chats without the key from the Credential Vault.
    static let vaultCause = "key_unavailable"

    /// A locked vault, a chat on its way back from the backup and a paused
    /// reply can each last for hours, and somebody knows of each of them. The
    /// message waits as long as they do. Whatever else holds it back ends its
    /// tries, so that nobody takes a message for sent that isn't.
    static func waitsWithoutEnd(runnerCode: String?, cause: String?) -> Bool {
        runnerCode == ChatRestoring.code || runnerCode == pausedCode || cause == vaultCause
    }
    var waitsWithoutEnd: Bool { Self.waitsWithoutEnd(runnerCode: runnerCode, cause: cause) }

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
    /// The computer's own reason for the latest refusal, for the card of a message whose tries have ended.
    private(set) var told: RefusalReason?
    /// Whether the latest try never reached Occipital. Such a message waits
    /// without an end, until a refusal shows that it got through again.
    var suspended = false

    /// Nil while the message waits for something that has no end of its own.
    var end: Date? {
        RunnerRefusal.waitsWithoutEnd(runnerCode: runnerCode, cause: cause) ? nil : countsFrom.addingTimeInterval(Self.limit)
    }

    init(_ refusal: RunnerRefusal, at now: Date) {
        countsFrom = Self.start(refusal, at: now)
        runnerCode = refusal.runnerCode
        cause = refusal.cause
        told = refusal.told
    }

    mutating func note(_ refusal: RunnerRefusal, at now: Date) {
        // Only a named wait longer than the limit moves the end. The last try
        // before the end nearly always names a time just past it, so if short
        // waits counted, a busy account would keep the message trying forever.
        let named = refusal.retryAt(after: now)
        if let end {
            if refusal.namedWait != nil, named.timeIntervalSince(now) > Self.limit, named > end { countsFrom = named }
        } else {
            // The hours in which the vault was locked aren't tries of what holds the message back now.
            countsFrom = Self.start(refusal, at: now)
        }
        runnerCode = refusal.runnerCode
        cause = refusal.cause
        told = refusal.told
        suspended = false
    }

    private static func start(_ refusal: RunnerRefusal, at now: Date) -> Date {
        refusal.namedWait == nil ? now : refusal.retryAt(after: now)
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
        if case let .string(path)? = fields["path"] { refusal.path = path }
        if case let .integer(milliseconds)? = fields["retryAfterMs"] {
            refusal.namedWait = max(RunnerRefusal.minimumWait, .milliseconds(milliseconds))
        }
        refusal.told = RefusalReason(self, from: ChatRouting.readerModule)
        return refusal
    }
}

/// A Fonso's model that its computer can't use: a runner's final answer to a message. Nothing was recorded, so the same message goes
/// through once the person has put it right.
struct UnusableModel: Equatable, Sendable {
    enum Reason: String, Sendable {
        case noKeyOrLogin = "provider_not_signed_in"
        case unknown = "model_unknown"
    }

    let reason: Reason
    /// The ids of the provider and the model, where the answer names them. A kept message's entry doesn't, and the chat may have
    /// another model by now, so its own isn't taken for them.
    var provider: String?
    var model: String?

    init?(runnerCode: String?, provider: String? = nil, model: String? = nil) {
        guard let reason = runnerCode.flatMap(Reason.init) else { return nil }
        self.reason = reason
        self.provider = provider.flatMap { PushPayloadReader.displayText($0, limit: 100) }
        self.model = model.flatMap { PushPayloadReader.displayText($0, limit: 100) }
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
}
