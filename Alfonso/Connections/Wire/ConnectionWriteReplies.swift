import Foundation
import SubcFed

extension ConnectionsWire {
    enum PolicySetOutcome: Equatable, Decodable, Sendable {
        case set, declined, unrecognized

        private enum Keys: String, CodingKey { case outcome }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            switch try fields.decode(String.self, forKey: .outcome) {
            case "set": self = .set
            case "declined": self = .declined
            default: self = .unrecognized
            }
        }
    }

    enum RuleAddOutcome: Equatable, Decodable, Sendable {
        case added(ruleID: String), unchanged(ruleID: String), declined, unrecognized

        private enum Keys: String, CodingKey { case outcome, ruleID = "rule_id" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let outcome = try fields.decode(String.self, forKey: .outcome)
            if outcome == "declined" {
                self = .declined
            } else if let id = try? fields.decode(String.self, forKey: .ruleID),
                      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                switch outcome {
                case "added": self = .added(ruleID: id)
                case "unchanged": self = .unchanged(ruleID: id)
                default: self = .unrecognized
                }
            } else {
                self = .unrecognized
            }
        }
    }

    struct AskForAccessReply: Decodable, Equatable, Sendable {
        let connectionID: String
        let isOn: Bool

        private enum CodingKeys: String, CodingKey { case connectionID = "connection_id", isOn = "ask_for_access" }
    }

    /// Only structured Plexus refusals describe why a Connections call was refused.
    /// The transport error may contain private text; callers receive only its code and field.
    struct Refusal: Equatable, Sendable {
        enum Field: String, Sendable {
            case targetKind = "target.kind", targetScope = "target.scope", targetValue = "target.value"
        }

        let code: String
        let field: Field?

        init?(_ error: any Error) {
            guard error.managementModuleSource?.moduleID == ConnectionsWire.moduleID,
                  let code = error.managementCode else { return nil }
            self.code = code
            if case .object(let detail)? = error.managementDetail, case .string(let value)? = detail["field"] {
                field = Field(rawValue: value)
            } else {
                field = nil
            }
        }
    }
}
