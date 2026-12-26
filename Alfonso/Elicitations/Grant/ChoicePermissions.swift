import Foundation
import SignedKit

// An ordinary card isn't signed. But a choice on it, such as "Always allow emails to anna@example.com", and what is ticked in
// one of its sections can have a permission behind them that counts on every computer it names. Such an answer always
// carries this phone's signature. SignedKit reads the permissions, makes the bytes and the answer.

/// What an ordinary card says about the permissions behind its options.
struct CardChoices: Sendable, Equatable {
    /// The card as SignedKit gets it, also for reading what stands behind the ticks.
    let served: Data
    /// Nil if the library can't say anything about them. Then no option with a permission can be answered.
    let options: ChoiceGrants?
    /// Who filed the card. SignedKit checks each permission against it.
    private let requester: String?

    /// Nil for a card on which nothing can be signed.
    init?(_ card: [String: Any]) {
        guard let served = SignedCardReader.served(card) else { return nil }
        self.served = served
        options = try? ChoiceGrants(optionsOf: served, place: .init(thisComputer: nil, fonsos: .judgedByApp))
        requester = card["requesterLabel"] as? String
    }

    /// Whether the same is shown and would be signed. Members that differ in every reply don't count, and what else the card
    /// says is compared as part of the record.
    static func == (one: Self, other: Self) -> Bool {
        one.requester == other.requester && ChoiceGrants.same(one.options, other.options)
    }
}

extension ChoiceGrants {
    static func same(_ one: ChoiceGrants?, _ other: ChoiceGrants?) -> Bool {
        guard let one, let other else { return one == nil && other == nil }
        return one === other || (try? one.isSame(as: other)) == true
    }
}

/// What stands behind ticks, on a card or in the review of an installation.
protocol BehindTicks: Sendable, Equatable {
    var grants: ChoiceGrants { get }
}

/// What the computer says stands behind these ticks, and no others.
struct PickedGrants: BehindTicks {
    let picks: ElicitationPicksAnswer
    let grants: ChoiceGrants
    /// Every one of them may be signed without a check of the person.
    var tapIsEnough: Bool { !grants.all.isEmpty && grants.all.allSatisfy { $0.grant?.takesATap == true } }

    /// `reply` is the answer of `consent.picked_grants` for `picks`. Throws if anything in it isn't clear or belongs to
    /// other ticks.
    init(reply: Data, picks: ElicitationPicksAnswer, on card: CardChoices) throws(Refusal) {
        let ticked = picks.selections.sorted { $0.key < $1.key }.map { ChoiceGrants.Ticked(key: $0.key, options: $0.value) }
        grants = try ChoiceGrants(picked: reply, on: card.served, ticked: ticked, place: .init(thisComputer: nil, fonsos: .judgedByApp))
        self.picks = picks
    }

    static func == (one: Self, other: Self) -> Bool {
        one.picks == other.picks && one.tapIsEnough == other.tapIsEnough && ChoiceGrants.same(one.grants, other.grants)
    }
}

/// How the question about the ticks has ended.
enum PickedGrantsReading: Sendable, Equatable {
    case read(PickedGrants)
    /// The computer didn't answer, or refused. Asking again can help.
    case failed
    /// It answered something that this phone can't sign.
    case unreadable
}

extension ElicitationRecord {
    /// Whether an answer on this card may need this phone's signature.
    var hasSignedChoices: Bool {
        options.contains(where: \.carriesPermission) || cardPicks?.sections.contains(where: \.signsGrants) == true
    }

    /// Whether something can stand behind these ticks. Only the computer knows whether it does.
    func ticksCanSign(_ picks: ElicitationPicksAnswer?) -> Bool {
        guard let picks else { return false }
        return cardPicks?.sections.contains { $0.signsGrants && picks.selections[$0.key]?.isEmpty == false } == true
    }
}

/// Everything that one yes on an ordinary card signs. It's made from what the page shows and compared with the card as it is
/// before and after the person is asked.
struct ChoiceToSign: Sendable, Equatable {
    let option: ElicitationRecord.Option
    let picks: ElicitationPicksAnswer?
    /// What stands behind the option itself.
    let own: ChoiceGrants.Grant?
    let picked: PickedGrants?
    private let options: ChoiceGrants?

    /// What stands behind the option first, then what stands behind the ticks. Never empty.
    var grants: [ChoiceGrants.Grant] { [own].compactMap(\.self) + (picked?.grants.all.compactMap(\.grant) ?? []) }
    /// One signature over several needs a computer that takes that.
    var signsList: Bool { grants.count > 1 }

    /// Whether a tap is enough, so that this phone's second key signs without asking the person to verify it's them. Never for
    /// more than one permission. The computer's word alone doesn't count: `takesATap` is also about what this phone reads in
    /// the permission, for example that it's about using a plugin and not about sending email.
    var takesTap: Bool { grants.count == 1 && grants[0].takesATap }

    enum Reading: Equatable {
        /// Nothing stands behind this answer.
        case nothing
        case signs(ChoiceToSign)
        /// Nobody has read yet what stands behind these ticks.
        case ticksNotRead
        case unreadable
    }

    /// What a yes with this option and these ticks signs. `picked` counts only if it's about exactly these ticks.
    static func read(_ option: ElicitationRecord.Option, on record: ElicitationRecord, picks: ElicitationPicksAnswer?,
                     picked: PickedGrants?) -> Reading {
        // A no never carries a permission. If one does, it isn't clear what pressing it would mean.
        guard !option.effect.isDecline else { return option.carriesPermission ? .unreadable : .nothing }
        // Only the id is sent. If two options share it and one has a permission, nobody can say which one is answered.
        let sameID = record.options.filter { $0.id.utf8.elementsEqual(option.id.utf8) }
        guard sameID.count <= 1 || !sameID.contains(where: \.carriesPermission) else { return .unreadable }
        var own: ChoiceGrants.Grant?
        if option.carriesPermission {
            let behind = record.choices?.options?.all.filter { $0.behind.utf8.elementsEqual(option.id.utf8) } ?? []
            guard behind.count == 1, let grant = behind[0].grant, behind[0].onlyNo == nil else { return .unreadable }
            own = grant
        }
        var ticked: PickedGrants?
        if record.ticksCanSign(picks) {
            guard let picked, picked.picks == picks else { return .ticksNotRead }
            guard picked.grants.all.allSatisfy({ $0.grant != nil }) else { return .unreadable }
            ticked = picked
        }
        let choice = ChoiceToSign(option: option, picks: picks, own: own, picked: ticked, options: record.choices?.options)
        guard !choice.grants.isEmpty else { return .nothing }
        // One signature stands for one group of computers, and for no more permissions than a list can hold.
        guard choice.grants.count <= ChoiceGrants.mostPicked,
              Set(choice.grants.flatMap(\.permission.records).map(\.fleet)).count == 1 else { return .unreadable }
        return .signs(choice)
    }

    private var yes: ChoiceGrants.Yes {
        .init(option: own == nil ? nil : option.id, of: options, ticks: picked?.grants)
    }

    /// The bytes to sign with the key of this fingerprint.
    func prepare(key: String, nowMs: Int64, clock: SignedCard.Yes.Clock) -> ToSign? {
        try? yes.prepare(nowMs: nowMs, clock: clock, key: key)
    }

    /// Nil if the library fails, and then it can't be signed.
    func timeState(nowMs: Int64) -> SignedCard.TimeState? { try? yes.timing(nowMs: nowMs, clock: .computer).state }

    /// The first moment at which it can't be signed any more. The end of a delivery still counts, a permission's own doesn't.
    var cutoffMs: Int64 {
        grants.flatMap(\.permission.records).map(\.cutoffMs).min() ?? 0
    }

    static func == (one: Self, other: Self) -> Bool {
        one.option == other.option && one.option.id.utf8.elementsEqual(other.option.id.utf8) && one.picks == other.picks
            && one.own == other.own && one.picked == other.picked && ChoiceGrants.same(one.options, other.options)
    }
}

/// A signed yes to an ordinary card, as the library has made it. It holds only what the signature adds to the answer.
struct ChoiceApproval: Sendable {
    let choice: ChoiceToSign
    /// The bytes under the signature.
    let signed: Data
    /// The fingerprint of the key that has signed them.
    let signer: String
    /// Signed after a tap alone, with the key that works without "Verify it's you".
    let byTap: Bool
    let members: [String: any Sendable]

    /// Nil unless `signature` is one over these bytes by the key that they name.
    init?(_ choice: ChoiceToSign, _ toSign: ToSign, signer: String, byTap: Bool = false, signature: Data, publicKey: Data) {
        guard case let .toTheCard(text) = try? toSign.answer(signature: signature, publicKey: publicKey, clientFeatures: []),
              let members = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], !members.isEmpty,
              let sendable = try? members.mapValues(CingulateListReply.sendableJSON) else { return nil }
        self.choice = choice
        signed = toSign.bytes
        self.signer = signer
        self.byTap = byTap
        self.members = sendable
    }
}

/// What the store wants to see before it sends a yes to a card on which something can be signed.
enum ChoiceAnswer: Sendable {
    case signed(ChoiceApproval)
    /// The computer has said that nothing stands behind these ticks.
    case nothingToSign(PickedGrants)
}

/// Why a yes that needs a signature can't be given here. The option then stands there pale, and is never answered in
/// another way, also not for this computer alone.
///
/// It's only about this phone and the computer that asks. Another computer of the permission that doesn't know this phone's
/// key yet is no reason: the permission counts where the key is known, and the Permissions page shows how each computer stands.
enum ChoiceBlocker: Sendable, Equatable {
    case unreadable
    /// The computer takes no signature over several permissions.
    case computerTooOld
    /// More than one signature or one call can hold. The person can untick some.
    case tooMany
    case time(SignedCard.TimeState)
    case noPasscode
    /// The computer doesn't know this phone's key, or hasn't said yet that it does.
    case keyNotKnown

    static let unreadableLine = "This card can't be read whole. Update Alfonso."
    static let ticksFailedLine = "Couldn't read what this allows."

    @MainActor func line(computer: String?) -> String {
        switch self {
        case .unreadable: Self.unreadableLine
        case .computerTooOld: SignatureList.updateLine(computer: computer)
        case .tooMany: "Too many at once. Untick some, then allow the rest on the plugin's page."
        case .time(.checkClock): "Check the date and time on this phone."
        case .time(.permissionOver): "This permission has expired."
        case .time(.deliveryOver): "The delivery deadline has passed."
        case .time: GrantReviewView.timeElapsed
        case .noPasscode: "This phone has no passcode."
        case .keyNotKnown: "\(computer ?? "The computer") doesn't know this phone's key yet."
        }
    }

    /// Whether the person can do something about it here.
    var canTryAgain: Bool { self == .keyNotKnown }
}

/// Which key signs a yes.
enum ChoiceKey: Sendable, Equatable {
    /// The one that asks the person. With `makesTapKey` the same check also vouches for a new key that doesn't ask, so that
    /// the next everyday permission takes one tap.
    case check(makesTapKey: Bool)
    case tap

    static let tapFromThenOn = "From then on a tap is enough for everyday permissions like this one."
}

/// One press on the button of a choice, by touch or by VoiceOver. Only the button's own action makes one.
///
/// The key that asks nobody signs for nothing else: not for a notification, not in the background, and not when the page has
/// moved on since the press.
@MainActor
final class ChoicePress {
    let choice: ChoiceToSign
    private let isInFront: () -> Bool
    private var spent = false

    /// `isInFront` says whether the app is active and the page on the screen, still offering exactly this choice.
    init(_ choice: ChoiceToSign, isInFront: @escaping () -> Bool) {
        self.choice = choice
        self.isInFront = isInFront
    }

    var counts: Bool { !spent && isInFront() }

    /// True once at most.
    func spend() -> Bool {
        guard counts else { return false }
        spent = true
        return true
    }
}
