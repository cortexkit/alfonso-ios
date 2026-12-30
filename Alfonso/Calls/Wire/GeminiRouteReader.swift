import Foundation
import SubcFed

enum GeminiRouteReader {
    static let provider = "google"
    /// The models that speak the Gemini protocol this phone implements.
    /// `gemini-live-duplex-1` differs only in what the computer does: it sends
    /// no `say`, and the voice fetches answers with a `check_replies` tool
    /// call, which the phone forwards like any other.
    static let models: Set<String> = ["gemini-live-1", "gemini-live-duplex-1"]

    static func selection(_ data: Data) throws -> CallSelection {
        var object = try CallsStrictReply.object(data)
        // Replies arrive unwrapped from the transport; a recorded reply keeps
        // its `{result: ...}` envelope. Both are read alike, as
        // `VoiceWire.object` reads them.
        if object.keys.count == 1, case let .object(result)? = object["result"] { object = result }
        guard case let .object(engine)? = object["engine"],
              case let .string(model)? = engine["model"], !model.isEmpty else { throw CallsStrictReply.malformed }

        if engine["provider"] == .string(provider) || model.hasPrefix("gemini-") {
            guard engine["provider"] == .string(provider), engine["module"] == .string(VoiceWire.mediaModule),
                  models.contains(model), engine["local"] == .boolean(false), engine["caller_local"] == .boolean(false) else {
                throw CallSelectionError.unsupported
            }
            guard case let .string(decisionID)? = object["decision_id"], !decisionID.isEmpty,
                  case .integer? = object["expires_at_ms"] else { throw CallsStrictReply.malformed }
            return CallSelection(decisionID: decisionID, model: model, route: .gemini, provider: .init(route: provider))
        }

        // The phone can call exactly one GPT-Live model. Every other engine is
        // refused here, before a token is asked for.
        guard engine["provider"] == .string(GPTLiveCallWire.routeProvider),
              engine["module"] == .string(VoiceWire.mediaModule), model == GPTLiveCallWire.model,
              engine["local"] == .boolean(false), engine["caller_local"] == .boolean(false) else {
            throw CallSelectionError.unsupported
        }
        guard case let .string(decisionID)? = object["decision_id"], !decisionID.isEmpty,
              case .integer? = object["expires_at_ms"] else { throw CallsStrictReply.malformed }
        return CallSelection(decisionID: decisionID, model: model, route: .gptLive, provider: .init(route: GPTLiveCallWire.routeProvider))
    }
}

enum CallSelectionError: Error, Equatable {
    case unsupported
}
