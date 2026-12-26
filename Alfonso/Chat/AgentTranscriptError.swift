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
            if let statusCode { return "The model's provider refused this request (\(statusCode))." }
            return "The model's provider returned an error."
        case "ProviderAuthError":
            return "The model's provider needs you to sign in again."
        case "MessageOutputLengthError":
            return "The reply reached the model's output limit and stopped."
        case "MessageAbortedError": return "This reply was stopped."
        default: return "This reply failed."
        }
    }
}
