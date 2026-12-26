import CryptoKit
import Foundation
import SignedKit

/// One permission as SignedKit has read it, with the bytes that it was read from.
///
/// Names on a card can be looked up between two reads. So whether two readings are about the same permission is decided by
/// the bytes, and never by what is shown.
struct SignedPermission: Sendable, Equatable {
    /// What the computer has sent for it, not looked into here.
    struct Served: Sendable, Equatable {
        let record: Data
        let payload: Data

        /// `value` is any object with the two members that every signed permission has on a card.
        init?(_ value: Any?) {
            guard let object = value as? [String: Any],
                  let record = (object["record_b64url"] as? String).flatMap(Base64URL.decode),
                  let payload = (object["payload_b64url"] as? String).flatMap(Base64URL.decode) else { return nil }
            self.record = record
            self.payload = payload
        }

        var payloadDigest: String { Hex.lowercase(Data(SHA256.hash(data: payload))) }
    }

    let says: SignedCard.Permission
    /// When the permission was made and when it ends. Only a card with a choice of how long has several records for one
    /// permission, and such a permission isn't kept in this type.
    let record: SignedCard.Record
    let served: Served

    init?(_ says: SignedCard.Permission, served: Served?) {
        guard let served, says.records.count == 1, let record = says.records.first else { return nil }
        self.says = says
        self.record = record
        self.served = served
    }

    /// The first moment at which it can't be signed any more. The end of its delivery still counts, its own end doesn't.
    var cutoffMs: Int64 { record.cutoffMs }
}

/// A card with permissions that this phone can allow, read by the shared library: `card` makes the bytes to sign and the
/// answer, and the rest is what the page shows. For a card that can only be declined there is no `PermissionCard`, except when
/// the only reason is that it names another computer's vault. Then it has no choices, and the page says why.
///
/// It has one permission or several, all allowed together. Or it has one with a choice of how long, for a saved secret, and
/// then exactly one of its choices is signed (`offersLengths`).
struct PermissionCard: Sendable, Equatable {
    /// The library's name of the only yes on a card without a choice. It's also the id of the card's own option.
    static let approve = "approve"

    let card: SignedCard
    /// What the card asks for, in its order. On a card with a choice of how long, there is one permission, the same for each choice.
    let says: [SignedCard.Permission]
    /// The permissions that one yes allows together. Empty on a card with a choice of how long.
    let permissions: [SignedPermission]
    /// Everything on the card that can be signed, as the computer has sent it.
    private let served: [Data]

    /// Nil for a card that the library can't read or lets nobody allow, and for one that the page has no words for.
    /// `vault` is as in `SignedCardReader.read`.
    init?(wire: [String: Any], vault: String?) {
        guard let grant = wire["grant"] as? [String: Any], let card = SignedCardReader.read(wire, vault: vault),
              card.contents.onlyNo.isEmpty || card.contents.onlyNo == [.otherVault] else { return nil }
        let namesOtherVault = !card.contents.onlyNo.isEmpty
        let says: [SignedCard.Permission]
        let served: [SignedPermission.Served?]
        var request: Data?
        switch card.contents.facts {
        case let .permission(permission):
            says = [permission]
            served = (grant["alternatives"] as? [Any] ?? [grant]).map(SignedPermission.Served.init)
            if permission.request != nil {
                request = (grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode)
                guard request != nil else { return nil }
            }
        case let .permissions(permissions):
            (says, served) = (permissions, (grant["records"] as? [Any] ?? []).map(SignedPermission.Served.init))
        default: return nil
        }
        let known = served.compactMap(\.self)
        guard !known.isEmpty, known.count == served.count, known.count == says.flatMap(\.records).count else { return nil }
        if card.contents.choices.map(\.id) == [Self.approve] {
            let read = zip(says, known).compactMap { SignedPermission($0, served: $1) }
            guard read.count == says.count else { return nil }
            permissions = read
        } else {
            guard card.contents.choices.isEmpty == namesOtherVault, card.contents.choices.allSatisfy(\.hasSecretWords),
                  says.allSatisfy({ $0.rows.allSatisfy(\.isSavedSecretOfAFonso) }) else { return nil }
            permissions = []
        }
        self.card = card
        self.says = says
        self.served = known.flatMap { [$0.record, $0.payload] } + (request.map { [$0] } ?? [])
    }

    /// The person chooses how long, and one of several things is signed.
    var offersLengths: Bool { permissions.isEmpty }
    var choices: [SignedCard.Choice] { card.contents.choices }

    /// The vaults that "Once" and "For a day" would be signed for, by their member ids.
    var vaults: [String] { says.compactMap(\.request?.vault) }

    /// Whether an approval is one signature over a list. Then the card's computer has to say that it accepts one.
    var signsList: Bool { card.contents.signsAList }

    /// The first moment at which this choice can't be signed any more. The end of a delivery still counts, any other end
    /// doesn't.
    func cutoffMs(_ choice: String) -> Int64 {
        guard offersLengths else { return permissions.map(\.cutoffMs).min() ?? 0 }
        guard let choice = choices.first(where: { $0.id == choice }) else { return 0 }
        guard let grantID = choice.grantID else { return says.compactMap(\.request?.endsAtMs).min() ?? 0 }
        return says.flatMap(\.records).filter { $0.grantID == grantID }
            .map(\.cutoffMs).min() ?? 0
    }

    /// Whether another reading asks for the same, byte for byte, whatever the names on it are by now.
    func asksTheSame(as other: Self) -> Bool { served == other.served }

    /// Whose clock it is changes nothing about the state. Nil if the library fails, and then it can't be signed.
    func timeState(_ choice: String, nowMs: Int64) -> SignedCard.TimeState? {
        try? card.timing(choice: choice, nowMs: nowMs, clock: .computer).state
    }

    /// The choices that can be signed now, in the library's order.
    func openChoices(nowMs: Int64) -> [SignedCard.Choice] {
        choices.filter { timeState($0.id, nowMs: nowMs) == .open }
    }

    /// Whether anything on the card can be signed now. If not, it's how it stands with the longest choice.
    func timeState(nowMs: Int64) -> SignedCard.TimeState? {
        openChoices(nowMs: nowMs).isEmpty ? choices.last.flatMap { timeState($0.id, nowMs: nowMs) } : .open
    }

    /// The bytes to sign for this choice with the key of this fingerprint.
    func prepare(_ choice: String, key: String, nowMs: Int64, clock: SignedCard.Yes.Clock) -> ToSign? {
        try? card.prepare(.init(choice: choice, nowMs: nowMs, clock: clock, key: key))
    }

    /// Whether nothing on the page changes. The same card served again is the same reading.
    static func == (one: Self, other: Self) -> Bool {
        if one.card === other.card { return true }
        return one.card.contents == other.card.contents && one.served == other.served
            && (try? one.card.isSame(as: other.card)) == true
    }
}
