import Foundation
import SubcFed

/// How this phone names a model: the model catalog's own name and provider for
/// a model id, read from the computer that runs it (`display.model_names`) so
/// this phone and the desktop write a model the same way.
///
/// Until the computer answers, and whenever it can't, callers keep the words
/// this phone forms from the id itself
/// (`AgentHistoryPresentation.modelName`), so a line never blanks out waiting
/// for the catalog. The catalog's answer replaces those words only when it
/// names the model; an id the catalog can't name is shown as the raw id, since
/// a bare id belongs to many providers and a name made up here would be a
/// guess the desktop doesn't make.
enum ModelNames {
    /// The ids one read may name. The computer refuses more.
    static let maxIDsPerRead = 64
    /// How long an answer is kept. Names follow the catalog, which can change,
    /// so they are refreshed after thirty minutes. Names restored from disk
    /// stay visible while the catalog is read again.
    static let lifetime: TimeInterval = 30 * 60

    /// The request the computer expects: the ids asked, and nothing else.
    static func params(_ ids: [String]) -> [String: any Sendable] {
        ["ids": ids]
    }

    /// Reads a reply as the transport hands it over. Ids keep their own case:
    /// the decoder's key strategy is left alone, since an id is not a member
    /// name and must come back exactly as it was asked.
    static func decode(_ data: Data) throws -> ModelNamesReply {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .useDefaultKeys
        return try decoder.decode(ModelNamesReply.self, from: data)
    }

    /// The words a row shows for `id`: the catalog's answer, or this phone's
    /// own formatting until an answer arrives. An empty answer shows the id.
    static func label(id: String, answer: ModelNameAnswer?) -> String {
        if let answer { return answer.name == nil ? id : answer.line }
        let local = AgentHistoryPresentation.modelName(id: id)
        return [local.chip, local.provider].compactMap { $0 }.joined(separator: " · ")
    }

    static func id(model: String, provider: String?) -> String {
        guard let provider, !model.hasPrefix(provider + "/") else { return model }
        return provider + "/" + model
    }

    static func detailsLabel(model: String, provider: String?, answer: ModelNameAnswer?) -> String {
        if let answer { return answer.name == nil ? id(model: model, provider: provider) : answer.line }
        return SessionDiagnosticsPresentation.modelLine(model: model, provider: provider)
    }
}

extension ManagementClient {
    /// Asks this computer's model catalog to name `ids`, at most
    /// `ModelNames.maxIDsPerRead` of them.
    func modelNames(_ ids: [String]) async throws -> ModelNamesReply {
        guard (1...ModelNames.maxIDsPerRead).contains(ids.count),
              ids.allSatisfy({ (1...256).contains($0.utf8.count) }) else {
            throw ManagementCallError(message: "ids must contain 1–64 model ids of 1–256 bytes", code: "invalid_params")
        }
        let data = try await call(method: FedOperation.displayModelNames.rawValue,
                                  params: ModelNames.params(ids))
        return try ModelNames.decode(data)
    }
}

extension Error {
    /// Whether the computer answered `display.model_names` with
    /// `provider_unavailable` and `retryable: true`: the catalog couldn't be
    /// read yet, so the same question is worth asking later.
    var modelNamesRetryable: Bool {
        guard managementCode == "provider_unavailable" else { return false }
        guard case let .object(detail) = managementDetail,
              case .bool(true) = detail["retryable"]
        else { return false }
        return true
    }
}

// MARK: - Reply

/// A `display.model_names` reply: one answer per id asked.
struct ModelNamesReply: Decodable, Equatable, Sendable {
    /// The answers, by id. An id with an empty answer is one the catalog can't
    /// name, which is a different fact from an id the reply left out.
    let models: [String: ModelNameAnswer]

    private enum CodingKeys: String, CodingKey { case models }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        models = try container.decodeIfPresent([String: ModelNameAnswer].self, forKey: .models) ?? [:]
    }

    init(models: [String: ModelNameAnswer]) { self.models = models }
}

/// What the catalog says about one model id. `name` is absent for an id it
/// can't name (a bare id, a retired model, an id no model matches), which the
/// reply spells `{}`.
struct ModelNameAnswer: Decodable, Equatable, Sendable {
    let name: String?
    /// The provider's name as the catalog writes it; absent when it has none.
    let provider: String?
    /// The effort the id ends with, such as `xhigh`.
    let variant: String?

    private enum CodingKeys: String, CodingKey { case name, provider, variant }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        variant = try container.decodeIfPresent(String.self, forKey: .variant)
    }

    init(name: String?, provider: String?, variant: String?) {
        self.name = name
        self.provider = provider
        self.variant = variant
    }

    /// The line under a chat's heading: "Claude Sonnet 4.5 (latest) ·
    /// Anthropic", with the effort after it: "GPT-6.1 Sol · OpenAI · xhigh".
    var line: String {
        [name, provider, variant].compactMap(\.self).joined(separator: " · ")
    }

}
