import Foundation
import SubcFed

/// A chat that was brought over from another program, by the names that its computer gives it. Until it runs here, its Fonso has no
/// chat to open.
struct ImportedChat: Codable, Hashable, Sendable {
    let importId: String
    let rowId: String

    /// What the computer says about it now.
    struct Standing: Equatable, Sendable {
        /// The program that is to run the chat.
        let harness: String
        /// The model that this program couldn't use. Nil when the computer doesn't name it.
        let model: HeadModelPick?
        /// Whether it waits for another model. No longer when it has started meanwhile, or stopped for another reason.
        let takesAnotherModel: Bool
    }

    enum Start: Sendable {
        case started, notSent, unknown
        case refused(any Error)
    }

    private struct Reply: Decodable {
        struct Run: Decodable { let rows: [Row] }
        struct Row: Decodable {
            struct Chat: Decodable { let harness: String }
            struct Stopped: Decodable {
                struct Detail: Decodable { let model: Model? }
                let retryWith: [String]?
                let detail: Detail?
            }
            let rowId: String
            let state: String
            let chat: Chat?
            let stopped: Stopped?
        }
        struct Model: Decodable { let provider: String, model: String, variant: String? }
        let `import`: Run
    }

    /// Nil when the import has no such chat any more.
    func standing(over client: any ManagementClient) async throws -> Standing? {
        let data = try await client.call(method: FedOperation.importStatus.rawValue, params: ["importId": importId])
        guard let row = try JSONDecoder().decode(Reply.self, from: data).import.rows.first(where: { $0.rowId == rowId }),
              let harness = row.chat?.harness else { return nil }
        return Standing(harness: harness,
                        model: row.stopped?.detail?.model.map { .init(provider: $0.provider, model: $0.model, variant: $0.variant) },
                        takesAnotherModel: row.state == "failed" && row.stopped?.retryWith?.contains("model") == true)
    }

    /// Starts the chat with `model`, or with the one it has when nil. It goes out once: a lost answer is looked up, never sent again.
    func start(with model: HeadModelPick?, over client: any ManagementClient) async -> Start {
        let method = FedOperation.importRetry.rawValue
        var params: [String: any Sendable] = ["importId": importId, "rowId": rowId]
        if let model {
            var named: [String: any Sendable] = ["provider": model.provider, "model": model.model]
            if let variant = model.variant { named["variant"] = variant }
            params["model"] = named
        }
        do {
            _ = try await client.callTracked(method: method, params: params)
            return .started
        } catch let tracked as ManagementTrackedCallError {
            guard let effect = tracked.lostReplyEffect else { return Self.end(of: tracked.underlying) }
            return switch await client.settledMutation(effect: effect, method: method) {
            case .reply: .started
            case let .refused(error): .refused(error)
            case .notSent: .notSent
            case .indeterminate, .unknown: .unknown
            }
        } catch {
            return Self.end(of: error)
        }
    }

    private static func end(of error: any Error) -> Start {
        if error.managementCode != nil { return .refused(error) }
        return error.provedNotSent ? .notSent : .unknown
    }
}
