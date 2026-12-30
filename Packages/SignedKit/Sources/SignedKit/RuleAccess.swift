import Foundation
import SignedCore

/// What a computer has prepared for one “Always allow” rule. Only the Rust reader sees the signed bytes.
public struct RuleAccess: Sendable {
    public enum OnlyHereReason: String, Decodable, Sendable {
        case staysHere = "stays_here"
        case thisComputerOnly = "this_computer_only"
    }

    public enum Access: Decodable, Sendable {
        case onlyHere(reason: OnlyHereReason?, fromMs: Int64?)
        case shared(grant: ChoiceGrants.Grant, digest: String, containersSize: Int)
        case onlyNo(why: SignedCard.OnlyNo)
    }

    public let access: Access
    /// There is nothing to sign unless the reply is exactly the rule that was requested.
    public let records: PreparedRecords?

    /// Pass nil for any part of the scope that cannot be shared or matched to the connection independently of this reply.
    public init(_ prepared: Data, for fonso: String?, subject: String?, tool: String?, place: SignedCard.Place) throws(Refusal) {
        let request = try Bridge.encode(Asked(fonso: fonso, subject: subject, tool: tool, place: place))
        let (records, access): (PreparedRecords, Access) = try PreparedRecords.read({ reply in
            Bridge.withBytes(prepared) { prepared, length in
                Bridge.withBytes(request) { signed_kit_rule_access(prepared, length, $0, $1, reply) }
            }
        }, contents: { access in
            if case .shared(let grant, _, _) = access { return .confirms(grants: [grant]) }
            return .confirms(grants: [])
        })
        self.access = access
        if case .shared = access { self.records = records } else { self.records = nil }
    }

    private struct Asked: Encodable {
        let fonso: String?
        let subject: String?
        let tool: String?
        let place: SignedCard.Place
    }
}
