import Foundation

/// What `callosum.own_proof_read` answers: `state` as sent and, from a Callosum
/// that reports session proof, whether this session's signature was proven.
package struct OwnProofAnswer: Equatable, Sendable {
    package let state: String
    package let sessionProven: Bool?

    package init(state: String, sessionProven: Bool? = nil) {
        self.state = state
        self.sessionProven = sessionProven
    }

    /// Only `none` and `accepted` tell this phone something it acts on. `waiting`,
    /// `refused` and `withdrawn` belong to Android proofs, and any future state
    /// is unknown too: each shows nothing and never marks a session to redial.
    package enum Reading: Equatable, Sendable {
        case noProof
        case accepted(sessionProven: Bool?)
        case unknown
    }

    package var reading: Reading {
        switch state {
        case "none": return .noProof
        case "accepted": return .accepted(sessionProven: sessionProven)
        default: return .unknown
        }
    }
}

extension OwnProofAnswer.Reading {
    /// Whether the computer hasn't confirmed that this phone runs the genuine
    /// Alfonso app: it has no proof of it, or this session began without a valid
    /// signature. It then offers the phone none of the operations its modules
    /// declare. A computer that doesn't say whether the session was proven is
    /// older, and nothing follows from its answer.
    package var leavesAppUnconfirmed: Bool {
        switch self {
        case .noProof, .accepted(sessionProven: .some(false)): true
        case .accepted, .unknown: false
        }
    }
}

extension OwnProofAnswer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case state
        case sessionProven = "session_proven"
        case camelSessionProven = "sessionProven"
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(String.self, forKey: .state)
        // `verbatimReplyOperations` keeps Callosum's `session_proven`; bytes a
        // caller already camelized spell it `sessionProven`. A present but
        // non-Boolean value throws, so an unreadable reply stays unknown.
        if container.contains(.sessionProven) {
            sessionProven = try container.decodeIfPresent(Bool.self, forKey: .sessionProven)
        } else {
            sessionProven = try container.decodeIfPresent(Bool.self, forKey: .camelSessionProven)
        }
    }
}
