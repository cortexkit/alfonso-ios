import Foundation
import SubcFed

/// The usage feed's operations, over the raw management seam: the paged read of
/// one session's feed rows, the live subscription that says a step was
/// committed, and the session history that reaches further back than the feed
/// holds.
///
/// Each read names the session filter explicitly (`harness` plus `session`,
/// always together), because the alternative — an unfiltered read — returns
/// every agent's steps and the phone would have to drop most of them. These
/// operations go out exactly as built and their replies come back exactly as
/// served (see `FedManagementClient.identityFreeOperations` and
/// `verbatimReplyOperations`). They live here as an extension rather than on the
/// client so the shared Wire files stay untouched.
extension ManagementClient {
    /// Reads one page of one session's feed rows, oldest first. `after` is a
    /// feed cursor and nothing else: the one a previous page or a notice held.
    func usageStepsRead(_ request: UsageStepsRequest) async throws -> UsageStepsReply {
        let data = try await call(
            method: FedOperation.usageStepsRead.rawValue, params: request.params)
        return try JSONDecoder().decode(UsageStepsReply.self, from: data)
    }

    /// Opens the subscription that says a step of this session was committed.
    /// A notice carries a cursor and no rows, so the caller answers it with a
    /// read. Throws `ManagementWatchEnd` when the watch cannot be opened, whose
    /// `moduleErrorCode` is the provider's refusal when it refused.
    func usageStepsSubscribe(harness: String, session: String) async throws -> any ManagementWatch {
        try await watch(
            method: FedOperation.usageStepsSubscribe.rawValue,
            params: ["harness": harness, "session": session])
    }

    /// Reads one session's stored steps from `usage.cache.steps`: the newest
    /// steps, oldest first, and whether the session has older ones.
    func usageCacheSteps(_ request: UsageCacheStepsRequest) async throws -> UsageCacheStepsReply {
        let data = try await call(
            method: FedOperation.usageCacheSteps.rawValue, params: request.params)
        return try JSONDecoder().decode(UsageCacheStepsReply.self, from: data)
    }

    func usageStepsContext(_ request: UsageStepsContextRequest) async throws -> UsageStepsContextReply {
        let data = try await call(method: FedOperation.usageStepsContext.rawValue, params: request.params)
        return try JSONDecoder().decode(UsageStepsContextReply.self, from: data)
    }

    /// Whether this computer offers the feed read. The subscription isn't
    /// needed: without it the session is read every few seconds instead. A
    /// definitive no answers false; an answer that cannot be determined
    /// answers true, and the calls themselves decide (see
    /// `ManagementClient.isOperationAvailable`).
    func usageStepsAvailable() async -> Bool {
        await isOperationAvailable(FedOperation.usageStepsRead.rawValue)
    }
}

/// Reads a notice's body. Notices share the reply's tolerance, so a member a
/// newer provider adds is ignored rather than ending the subscription.
enum UsageStepsNoticeDecoding {
    static func notice(from data: Data) throws -> UsageStepsNotice {
        try JSONDecoder().decode(UsageStepsNotice.self, from: data)
    }
}

extension Error {
    /// The catalog or the provider can refuse the joined read even when the
    /// separate history and live reads are available to this phone.
    var usageStepsContextNotAvailable: Bool {
        if case .catalogTargetUnavailable? = unwrappingUndispatched.managementFedFailure { return true }
        switch usageStepsRefusalCode {
        case "not_permitted", "not_exposed", "fed_not_exposed", "fed_target_unavailable": return true
        default: return false
        }
    }

    /// The provider's refusal code, from a read that failed or a subscription
    /// that could not be opened.
    var usageStepsRefusal: UsageStepsRefusal? {
        UsageStepsRefusal(code: usageStepsRefusalCode)
    }

    /// The provider's code as a string, whatever seam carried it.
    var usageStepsRefusalCode: String? {
        if let call = unwrappingUndispatched as? ManagementCallError, let code = call.code {
            return code
        }
        if let end = self as? ManagementWatchEnd, end.reason == ManagementWatchEnd.moduleError {
            return end.moduleErrorCode
        }
        return managementCode
    }

    /// The feed cursor a `cursor_expired` refusal names in its detail as the
    /// newest one, which is where the next read starts once history is
    /// reloaded. Nil when the refusal carried no detail, which leaves the
    /// reader to start from the oldest row the feed still holds.
    var usageStepsRefusalThrough: String? {
        guard case let .object(detail) = managementDetail,
              case let .string(through) = detail["through"]
        else { return nil }
        return through
    }
}
