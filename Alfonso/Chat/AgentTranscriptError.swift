import Foundation

/// A recorded reply failure. Provider words are kept for the detail sheet only.
struct AgentTranscriptError: Codable, Equatable, Hashable, Sendable {
    let name: String
    let message: String
    var statusCode: Int? = nil
    var isRetryable: Bool? = nil

    static func decode(_ value: Any?) -> Self? {
        guard let raw = value as? [String: Any],
              let name = raw["name"] as? String,
              let message = raw["message"] as? String else { return nil }
        return Self(name: name, message: message,
                    statusCode: raw["statusCode"] as? Int,
                    isRetryable: raw["isRetryable"] as? Bool)
    }

    func reportingText() -> String {
        switch self.name {
        case "APIError":
            if let statusCode { return String(localized: .Chat.replyRefusedCode(code: String(statusCode))) }
            return String(localized: .Chat.replyProviderError)
        case "ProviderAuthError":
            return String(localized: .Chat.replySignIn)
        case "MessageOutputLengthError":
            return String(localized: .Chat.replyOutputLimit)
        case "MessageAbortedError": return String(localized: .Chat.replyWasStopped)
        default: return String(localized: .Chat.replyFailed)
        }
    }
}
