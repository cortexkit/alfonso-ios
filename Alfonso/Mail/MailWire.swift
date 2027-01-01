import Foundation
import SignedKit
import SubcFed

enum MailWire {
    static let registry: [FedOperation] = [.mailAssignmentsRead, .mailAssignmentsWatch, .mailPrepare, .mailCommit, .mailResult]
    static let provider: [FedOperation] = [.mailSourceAddresses, .mailSourceState, .mailSourceStateWatch, .mailGapSeen]
    static let changes: Set<FedOperation> = [.mailCommit, .mailGapSeen]
    private static let watches: Set<FedOperation> = [.mailAssignmentsWatch, .mailSourceStateWatch]
    /// What a computer can ask the person before it carries out `mail.commit`.
    static let questions: Set<String> = ["ask_mail_assign", "ask_mail_move", "ask_mail_widen", "ask_mail_assign_and_limit", "ask_mail_move_and_limit"]
    static let parts = ["entorhinal", "plexus", "cerebellum", "basal", "prefrontal"]
    static let registryModules = Dictionary(uniqueKeysWithValues: registry.map { ($0.rawValue, "entorhinal") })
    private static let names = Set((registry + provider).map(\.rawValue))

    static func contains(_ method: String) -> Bool { names.contains(method) }

    static func operations(on part: String) -> [FedOperation] {
        switch part {
        case "entorhinal": registry
        case "plexus", "cerebellum": provider
        default: []
        }
    }

    static func request(operation: String, part: String, body: String, watch: Bool) -> (FedOperation, [String: any Sendable])? {
        guard let op = FedOperation(rawValue: operation), operations(on: part).contains(op), watches.contains(op) == watch,
              let envelope = RuleManagement.object(body), envelope["method"] as? String == operation,
              let params = envelope["params"] as? [String: any Sendable] else { return nil }
        return (op, params)
    }

    /// Names the review that a change is based on, so that it leaves only on the connection on which that review came.
    struct Review: Hashable {
        let id: String
        let digest: String

        init?(_ fields: [String: any Sendable]) {
            guard let id = fields["review_id"] as? String, let digest = fields["digest"] as? String else { return nil }
            self.id = id
            self.digest = digest
        }

        static func inAnswer(_ answer: MailPage.Answer) -> Self? {
            guard case .body(let text) = answer, let envelope = RuleManagement.object(text),
                  let result = envelope["result"] as? [String: any Sendable] else { return nil }
            return .init(result)
        }
    }

    static func answer(_ body: Data) -> MailPage.Answer {
        guard let text = String(data: body, encoding: .utf8) else { return .mayHaveArrived }
        return .body(text: text)
    }

    static func answer(_ error: any Error) -> MailPage.Answer {
        switch CallEnd(error) {
        case .answered(let body): return answer(body)
        case .didNotRun: return .notSent
        case .leftOut, .unknown: return .mayHaveArrived
        case .refused(let code, let detail, let message):
            struct Refusal: Encodable { let code: String; let message: String; let detail: FedJSONValue? }
            guard let bytes = try? JSONEncoder().encode(["error": Refusal(code: code, message: message ?? "", detail: detail)]) else {
                return .mayHaveArrived
            }
            return .body(text: String(decoding: bytes, as: UTF8.self))
        }
    }

    static func gmailURL(_ address: String) -> URL? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "mail.google.com"
        url.path = "/mail/"
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = address.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        url.percentEncodedQuery = "authuser=\(encoded)"
        return url.url
    }
}
