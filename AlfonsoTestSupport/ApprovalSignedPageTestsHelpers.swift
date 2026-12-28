import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ApprovalSignedPageTestsHelpers {
    typealias Rules = ApprovalMachine

    typealias Phone = ApprovalPageTestsHelpers.Phone

    static let fonsos = ["agent-cedar": "Cedar", "agent_cedar": "Cedar", "agent-maple": "Maple"]

    /// The page of a card, on a phone that may sign it, if the rules want to know that.
    static func open(_ card: Data, at realTime: Int64? = nil, servedAt: Int64? = nil, mayName: Bool = true,
                     ownerCheck: DeviceOwnerCheck = .faceID, vault knownVault: String? = nil,
                     signingKey: P256.Signing.PrivateKey = .init()) throws -> Phone {
        // The vault that the request names is the one of the request's computer. A card can name other vaults as well.
        let vault = try knownVault ?? SignedSample.home(#require(JSONSerialization.jsonObject(with: card) as? SignedSample.Object))
        let phone = try Phone(card, at: realTime, fonsos: mayName ? fonsos : [:], ownerCheck: ownerCheck, vault: vault)
        let key = signingKey.publicKey.x963Representation, pairing = String(repeating: "1", count: 32)
        let signer = Rules.Signer(key: key, pairing: pairing,
                                  session: .init(computer: String(repeating: "a", count: 64), pairing: pairing, pairingID: "pairing-1"))
        for _ in 0..<2 {
            guard let about = phone.signsFor else { break }
            phone.tell(.signing(.init(about: about, here: .ready(signer: signer), clock: servedAt.map { $0 - phone.now.steady }, second: .not)))
        }
        return phone
    }
}
