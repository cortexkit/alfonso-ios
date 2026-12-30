import Foundation
import SignedCore

/// What the shared rules can safely say in a list. Reading a row does not open a page or change a machine.
public struct ApprovalGlance: Decodable, ApprovalPayload {
    public let above: SharedSentence
    public let line: Line
    public let place: SharedSentence
    public let askedOn: SharedSentence?
    public let card: [String: [[SharedSentence]]]?
    public let asker: Asker
    public let expiresAtMs: Int64?
    /// Do not use any other text from the card to fill out this row.
    public let protected: Bool

    public enum Line: Decodable, ApprovalPayload {
        case card(text: ApprovalMachine.CardText)
        case app(text: SharedSentence)
    }

    public enum Asker: Decodable, ApprovalPayload {
        case person(person: ApprovalMachine.Who)
        case issuer(module: String)
        case computer
        case approvalNeeded
    }

    public struct Facts: Encodable, Equatable, ApprovalPayload {
        public let names: ApprovalMachine.Names
        public let app: ApprovalMachine.App

        public init(names: ApprovalMachine.Names, app: ApprovalMachine.App) {
            (self.names, self.app) = (names, app)
        }
    }

    /// `card` is the exact JSON value as served. Its words are never used as a fallback if the bridge itself fails.
    public static func read(card: Data, facts: Facts) throws(ApprovalMachine.Failure) -> Self {
        let facts = try ApprovalMachine.encode(facts)
        return try ApprovalMachine.call { reply in
            Bridge.withBytes(card) { bytes, len in
                Bridge.withBytes(facts) { rules_glance(bytes, len, $0, $1, reply) }
            }
        }
    }
}
