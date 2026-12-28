import Foundation

/// Live acceptance receipts, not part of the saved conversation. The producer owns
/// the state and reason vocabulary; a newer value must not stop transcript decoding.
struct TranscriptQueuedSend: Decodable, Equatable, Sendable {
    struct Held: Decodable, Equatable, Sendable {
        let sinceMs: Int64
        let untilMs: Int64
    }

    let clientMessageId: String
    let acceptedAtMs: Int64
    let state: String
    var reason: String?
    var endedAtMs: Int64?
    var runnerCode: String?
    var retryAfterMs: Int64?
    var cause: String?
    var held: Held?
    var awaits: Wait?

    /// A damaged explanation must not discard the acceptance receipt or
    /// the other messages on the same watch notice.
    struct Wait: Decodable, Equatable, Sendable {
        /// What the message waits for, where this app has words for it.
        enum Reason: String {
            case restart = "runner_restart", vault = "credential_vault_unavailable", asleep = "agent_asleep"
            /// Chat Views holds the message as long as these three last.
            case restoring = "session_restoring", paused = "run_paused", locked = "key_unavailable"
            /// The runner keeps the message until the Fonso's account has room, or until the person has signed in.
            case accountLimit = "account_limit", signIn = "auth_required"
            case spendCheck = "spend_check", spendingUnsettled = "spending_unsettled"

            /// Who can end the wait: the runner, the person, or either by its cause.
            fileprivate var parties: Set<String> {
                switch self {
                case .restart, .vault, .accountLimit, .spendCheck, .spendingUnsettled: ["runner"]
                case .asleep, .locked, .signIn: ["person"]
                case .restoring, .paused: ["person", "runner"]
                }
            }
        }

        private enum CodingKeys: String, CodingKey { case cause, path }

        let reason: Reason?
        /// The runner's own reason for the wait, and the folder it names.
        let cause: String?
        let path: String?
        let awaits: TranscriptLastRun.Awaits?

        init(from decoder: Decoder) throws {
            let wait = try? TranscriptLastRun.Awaits(from: decoder)
            let named = wait?.reason.flatMap(Reason.init)
            reason = named?.parties.contains(wait?.party ?? "") == true ? named : nil
            awaits = wait
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            cause = try? fields?.decodeIfPresent(String.self, forKey: .cause)
            path = try? fields?.decodeIfPresent(String.self, forKey: .path)
        }
    }

    var hostRefusal: SendProblem? {
        guard state == "unsent", reason == "host_refused" else { return nil }
        return .hostRefused(cause: cause,
            since: Date(timeIntervalSince1970: Double(endedAtMs ?? acceptedAtMs) / 1000))
    }

    func accountRetryAt(attempt: Int = 0) -> Date? {
        guard state == "unsent", reason != "host_refused", let endedAtMs,
              runnerCode == "account_limit_exhausted" || runnerCode == "account_selection_refused"
                || runnerCode == "concurrency_full" else { return nil }
        // Never sooner than 30 s, as for a direct send's account wait: a runner
        // that names no real wait must not turn a refusal into a resend loop.
        let delay = retryAfterMs.map { max(30, Double($0) / 1000) }
            ?? min(900, 60 * pow(2, Double(min(attempt, 4))))
        return Date(timeIntervalSince1970: Double(endedAtMs) / 1000 + delay)
    }

    func accountProblem(attempt: Int = 0) -> SendProblem? {
        guard let retryAt = accountRetryAt(attempt: attempt), let endedAtMs, let runnerCode else { return nil }
        return .accountWait(code: runnerCode, retryAt: retryAt,
                            since: Date(timeIntervalSince1970: Double(endedAtMs) / 1000))
    }
}

struct TranscriptQueuedSends: Equatable, Sendable {
    var entries: [TranscriptQueuedSend] = []
    var truncated = false

    static func decode(_ object: [String: Any]) -> Self {
        let entries = (object["queuedSends"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil as TranscriptQueuedSend? }
            return try? JSONDecoder().decode(TranscriptQueuedSend.self, from: data)
        }
        return Self(entries: entries, truncated: object["queuedSendsTruncated"] as? Bool ?? false)
    }

    func presentation(for id: String, agentName: String, computerName: String? = nil, storedIDs: Set<String>, retried: Set<String>, attempt: Int = 0) -> HeldSendPresentation? {
        guard !storedIDs.contains(id), let entry = entries.first(where: { $0.clientMessageId == id }) else { return nil }
        switch entry.state {
        case "queued":
            // The same receipt stays queued after the wait. Only the latest
            // reply can say whether the runner is still waiting.
            guard let wait = entry.awaits?.sentence(agentName: agentName, computerName: computerName) else {
                return entry.held == nil ? nil : .sending
            }
            return .init(text: wait, canSendAgain: false, stillGoes: true)
        case "unknown": return .mayNotHaveArrived
        case "unsent":
            if let problem = entry.hostRefusal { return .hostRefused(problem) }
            if let problem = entry.accountProblem(attempt: attempt) {
                // Without the title, so that it's one short line.
                return .init(text: problem.explanation, canSendAgain: false, problem: problem,
                             stillGoes: true)
            }
            let reason = entry.cause == SendProblem.folderMissingCause ? entry.cause : entry.reason
            return .unsent(reason: reason, refusal: entry.refusal(computerName: computerName), agentName: agentName, computerName: computerName,
                           canSendAgain: !retried.contains(id))
        default: return nil
        }
    }

    func presentation(for record: SentMessage, agentName: String, computerName: String? = nil, storedIDs: Set<String>, retried: Set<String>, attempt: Int = 0) -> HeldSendPresentation? {
        let id = record.clientMessageID ?? record.id
        let retriedIDs = retried.contains(record.id) ? retried.union([id]) : retried
        return presentation(for: id, agentName: agentName, computerName: computerName, storedIDs: storedIDs, retried: retriedIDs, attempt: attempt)
    }
}

/// What the menu of a message that waits offers. Without `edit` its words and
/// files aren't on this phone.
struct WaitingMessageActions {
    let edit: (() -> Void)?
    let delete: () -> Void
}
