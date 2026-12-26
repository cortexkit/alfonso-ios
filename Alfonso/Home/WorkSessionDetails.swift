import Foundation
import SubcChatAskSupport

/// A worker session's details as Occipital serves them (`session.details`):
/// the model it runs on and the tokens it has spent, for the work card on an
/// agent's details page.
///
/// The token counts are the runner's own totals for the whole session: every
/// model step it has taken, for every message it was given. The runner's
/// contract says they never go down. A count the reply leaves out means no
/// step reported it, which is unknown, not zero.
struct WorkSessionDetails: Equatable, Sendable {
    typealias Model = SessionNextSendModel

    struct Usage: Equatable, Sendable {
        let inputTokens: Int?
        let cachedInputTokens: Int?
        let cacheWriteTokens: Int?
        let outputTokens: Int?
        let reasoningTokens: Int?
        let steps: Int?
        /// Steps that reported no token counts at all.
        let unreportedSteps: Int?
    }

    let model: Model?
    /// Nil when the reply carries no `usage`: the runner leaves it out until
    /// the session has counts to report.
    let usage: Usage?

    /// Decodes a reply's result, with its keys as the computer sends them or
    /// already camel-cased.
    static func decode(_ data: Data) throws -> WorkSessionDetails {
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let object = JSONKeyNormalizer.camelize(raw) as? [String: Any]
        else { throw ManagementCallError(message: "session.details: the reply was not a JSON object") }
        let model = Model.decode(object["model"])
        let usage = (object["usage"] as? [String: Any]).map { usage in
            Usage(
                inputTokens: count(usage["inputTokens"]),
                cachedInputTokens: count(usage["cachedInputTokens"]),
                cacheWriteTokens: count(usage["cacheWriteTokens"]),
                outputTokens: count(usage["outputTokens"]),
                reasoningTokens: count(usage["reasoningTokens"]),
                steps: count(usage["steps"]),
                unreportedSteps: count(usage["unreportedSteps"]))
        }
        return WorkSessionDetails(model: model, usage: usage)
    }

    /// A non-negative whole number, or nil for anything else, including a
    /// count the reply leaves out.
    private static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let whole = Int(exactly: number.doubleValue), whole >= 0
        else { return nil }
        return whole
    }
}

/// Reads one piece of work's session details, from the computer and module
/// that serve its transcript.
typealias WorkSessionDetailsLoader = @Sendable () async throws -> WorkSessionDetails

extension ManagementClient {
    /// Reads one worker session's details. A client that routes session reads
    /// to Occipital (`ModuleRoutedClient.sessionReader`) sends it there.
    func workSessionDetails(harness: String, session: String) async throws -> WorkSessionDetails {
        let data = try await call(
            method: FedOperation.sessionDetails.rawValue,
            params: ["session": session, "harness": harness])
        return try WorkSessionDetails.decode(data)
    }
}
