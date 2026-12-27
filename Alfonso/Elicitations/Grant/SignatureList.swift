import CryptoKit
import Foundation
import SignedKit

/// What one signature covers on an automation's card that needs several: the
/// digest of each signed thing. A signed thing is a grant record's bytes, or
/// the vault's approval envelope for all the connections. A permission card
/// doesn't come through here: SignedKit makes its bytes and its answer.
///
/// The person sees the whole card and is asked once, so the phone signs once.
/// Whoever later checks one of the things makes its digest from the bytes in
/// front of them and looks for it here, without knowing the card. One signed
/// thing has no list: it keeps its own form of signature.
struct SignatureList: Equatable, Sendable {
    static let sizes = 2...32

    /// SHA-256 of each signed thing in lowercase hex, ascending, so one card
    /// has exactly one text.
    let digests: [String]

    /// Nil for fewer than two things, more than 32, or the same thing twice.
    init?(_ things: [Data]) {
        guard Self.sizes.contains(things.count) else { return nil }
        let digests = things.map { Hex.lowercase(Data(SHA256.hash(data: $0))) }.sorted()
        guard Set(digests).count == digests.count else { return nil }
        self.digests = digests
    }

    /// The exact bytes the key named by `fingerprint` signs: canonical JSON
    /// (RFC 8785). Every value is fixed text or hex and the keys are already
    /// in order, so nothing here needs escaping or sorting.
    func text(fingerprint: String) -> Data? {
        guard Hex.data(fingerprint, length: 64) != nil else { return nil }
        let listed = digests.map { "\"\($0)\"" }.joined(separator: ",")
        return Data(#"{"digests":[\#(listed)],"kind":"signature-list/v1","signer":{"fingerprint":"\#(fingerprint)","key":"device"}}"#.utf8)
    }

    /// What is signed for an automation's only grant, in the form that a
    /// single record has: canonical JSON over the digest of its bytes.
    static func text(only record: Data, fingerprint: String) -> Data? {
        guard Hex.data(fingerprint, length: 64) != nil else { return nil }
        let digest = Hex.lowercase(Data(SHA256.hash(data: record)))
        return Data(#"{"kind":"fleet-signature/v1","record_digest":"\#(digest)","signer":{"fingerprint":"\#(fingerprint)","key":"device"}}"#.utf8)
    }
}

/// The one signature an answer to an automation's install card carries, made with this phone's consent key for that computer.
/// `signer` is the key's fingerprint.
enum GrantAnswerSignature: Sendable {
    /// The card's only signed thing is this record.
    case record(SignedPermission, signer: String, der: Data)
    case list(SignatureList, signer: String, der: Data)

    var params: [String: any Sendable] {
        switch self {
        case let .record(permission, signer, der):
            ["grantSignatures": [["grant_id": permission.record.grantID, "signer": signer, "signature_b64url": Base64URL.encode(der)]]]
        case let .list(list, signer, der):
            ["grantListSignature": ["signer": signer, "digests": list.digests,
                                    "signature_b64url": Base64URL.encode(der)] as [String: any Sendable]]
        }
    }
}
