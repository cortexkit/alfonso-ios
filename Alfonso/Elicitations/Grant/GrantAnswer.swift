import Foundation
import SignedKit

/// A session snapshot that can be checked just before a queued write.
protocol GrantBatchSessionSnapshot: Sendable {
    nonisolated func presenceSessionSerial() -> UInt64?
}

extension FedManagementClient: GrantBatchSessionSnapshot {}

/// The answer to a card with one permission or several. Only a yes is signed. A no can also be about a card that this phone
/// can't read, so it needs nothing of it.
enum GrantAnswer: Sendable {
    case approve(Approval)
    case decline

    /// A signed yes, as the library has made it.
    struct Approval: Sendable {
        /// The choice that was signed.
        let choice: String
        /// The bytes under the signature.
        let signed: Data
        /// The time they were made for, in milliseconds since 1970. "Once" and "For a day" have it in their bytes, so only
        /// this time gives the same bytes again.
        let madeAtMs: Int64
        /// The fingerprint of the key that has signed them.
        let signer: String
        fileprivate let members: [String: any Sendable]

        /// Nil unless `signature` is one over these bytes by the key that they name.
        init?(_ choice: String, _ toSign: ToSign, madeAtMs: Int64, signer: String, signature: Data, publicKey: Data) {
            guard case let .toTheCard(text) = try? toSign.answer(signature: signature, publicKey: publicKey, clientFeatures: []),
                  let members = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let sendable = try? members.mapValues(CingulateListReply.sendableJSON) else { return nil }
            self.choice = choice
            signed = toSign.bytes
            self.madeAtMs = madeAtMs
            self.signer = signer
            self.members = sendable
        }
    }

    static let features = ["grant-card", "grant-card-groups", "grant-card-secrets", "grant-card-batch",
                           "grant-card-alternatives"] + ElicitationWireKeys.savedSecretFeatures

    var choiceID: String {
        switch self {
        case let .approve(approval): approval.choice
        case .decline: "decline"
        }
    }

    /// Everything but the card's id, which the call adds.
    var params: [String: any Sendable] {
        var params: [String: any Sendable] = [:]
        if case let .approve(approval) = self { params = approval.members }
        else { params[ElicitationWireKeys.paramChoiceID] = choiceID }
        params[ElicitationWireKeys.paramClientFeatures] = Self.features
        return params
    }
}
