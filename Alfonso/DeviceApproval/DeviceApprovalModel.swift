import Foundation
import Observation
import SubcFed

/// Where this phone stands on its device-approval action key, the Secure
/// Enclave key that signs every approval, cancellation, removal and veto.
enum DeviceApprovalActionKeyStatus: Equatable, Sendable {
    /// Not looked at yet.
    case unknown
    /// This phone has no registered action key. The person's first answer
    /// to a request creates and registers one.
    case setupNeeded
    /// Registered under the account-issued key id.
    case ready(phoneKeyID: String)
    /// The account holds a different action key for this phone, one this
    /// phone no longer has (say, after a restore). Registering a new key is
    /// refused by design; this phone needs successor enrollment, which waits
    /// for another device's approval or 48 hours (§8).
    case successorRequired
}

/// Operation IDs are scoped to one family, not to the whole account.
struct DeviceApprovalCardID: Equatable, Sendable {
    let family: DeviceApprovalNotice.Kind
    let operationID: String
}

/// What became of a tapped security notification. The push itself carries
/// only a kind and a notice id, so nothing is offered until the phone has
/// fetched the signed notice or the authenticated lists.
struct DeviceApprovalPushOpening: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Fetching. Nothing actionable is shown yet.
        case verifying
        /// Fetched. `cardID` names the card the notice delivered when it is
        /// pending; nil means the operation is no longer pending, or arrived
        /// only through the lists, which carry no notice ids.
        case verified(cardID: DeviceApprovalCardID?)
        /// The fetch failed, so nothing was verified and nothing is offered.
        case unavailable
    }

    let kind: String
    let noticeID: String
    var phase: Phase
}

/// How an operation ended, as its resolved notice or final view said: the
/// family it belongs to and its state, such as `active`, `cancelled` or
/// `removed`. The screens use it to say how a card ended once it is gone.
struct DeviceApprovalEnding: Equatable, Sendable {
    let kind: DeviceApprovalNotice.Kind
    let state: String
}

/// A device the account's signed registry lists, kept so a card can name the
/// device an enrollment replaces. The enrollment names its predecessor only
/// by id and approval fingerprint, never by name.
struct DeviceApprovalRegisteredDevice: Equatable, Sendable {
    let x25519Hex: String
    let ed25519Hex: String
    let name: String
    /// A device can only be online with the credential that the account gives it after its approval.
    var isOnline = false
}

/// The cards the device-approval screens read: pending enrollments, removals
/// and merges, the action-key status, and the state of a tapped push.
///
/// Fed from two checked sources only: signed notices on the rendezvous
/// control socket, which SubcFed verifies against the pinned account key
/// before handing them over, and the authenticated device-approval lists,
/// which SubcFed decodes as closed objects. A push payload never makes a card.
@MainActor
@Observable
final class DeviceApprovalModel {
    static var shared: DeviceApprovalModel { AppStores.current.deviceApprovals }

    static func forgetDeletedAccount() { AppStores.current.forgetDeviceApprovals() }

    private(set) var enrollments: [DeviceApprovalEnrollmentCard] = []
    private(set) var removals: [DeviceApprovalRemovalCard] = []
    private(set) var merges: [DeviceApprovalMergeCard] = []
    var actionKey: DeviceApprovalActionKeyStatus = .unknown
    var pushOpening: DeviceApprovalPushOpening?
    /// This phone's rendezvous device id (its X25519 key in lowercase hex),
    /// which tells the cards whose target is this phone.
    var ownDeviceID: String?
    /// The devices the signed registry listed at the last refresh. Read only
    /// to name a predecessor and to say that an approved device has joined.
    var registeredDevices: [DeviceApprovalRegisteredDevice] = [] {
        didSet { seenOnline.formUnion(registeredDevices.lazy.filter(\.isOnline).map { $0.x25519Hex + $0.ed25519Hex }) }
    }
    /// Those that have been online since this app started, by both of their keys.
    private var seenOnline: Set<String> = []
    /// How each resolved operation ended, keyed like `resolvedVersions`.
    private(set) var endings: [String: DeviceApprovalEnding] = [:]
    /// How the operation a notice announced ended, keyed by notice id. A
    /// resolved notice carries the id of the notice that announced the
    /// operation, so a tapped push can say how its request ended.
    private(set) var noticeEndings: [String: DeviceApprovalEnding] = [:]

    /// The newest resolved version seen per operation, keyed by family and
    /// id. A list read that started before a resolved notice arrived can
    /// carry the operation's older pending view; this keeps such a view from
    /// bringing a resolved card back.
    @ObservationIgnored private var resolvedVersions: [String: UInt64] = [:]
    @ObservationIgnored private var readRevisions: [DeviceApprovalNotice.Kind: UUID] = [:]

    /// An inventory read can only apply while the part of the model it was
    /// issued against is unchanged by a notice, decision, or newer read.
    func beginInventoryRead(_ kind: DeviceApprovalNotice.Kind) -> UUID {
        let generation = UUID()
        readRevisions[kind] = generation
        return generation
    }

    func isCurrentInventoryRead(_ generation: UUID, for kind: DeviceApprovalNotice.Kind) -> Bool {
        readRevisions[kind] == generation
    }

    init() {}

    // MARK: Signed notices

    /// Applies one verified notice. The three families stay apart: an
    /// enrollment notice only ever touches enrollment cards, and so on.
    func apply(_ notice: DeviceApprovalNotice) {
        let version = UInt64(notice.stateVersion) ?? 0
        switch notice.item {
        case let .enrollment(view):
            guard !isResolved(.approval, notice.operationID, at: version) else { return }
            readRevisions[.approval] = nil
            upsert(&enrollments, DeviceApprovalEnrollmentCard(
                view: view, noticeID: notice.noticeID, isThisPhone: isThisPhone(view.target)))
        case let .removal(view):
            guard !isResolved(.removal, notice.operationID, at: version) else { return }
            readRevisions[.removal] = nil
            upsert(&removals, DeviceApprovalRemovalCard(
                view: view, noticeID: notice.noticeID, isThisPhone: isThisPhone(view.target)))
        case let .merge(view):
            guard !isResolved(.merge, notice.operationID, at: version) else { return }
            readRevisions[.merge] = nil
            upsert(&merges, DeviceApprovalMergeCard(view: view, noticeID: notice.noticeID))
        case let .resolved(kind, state):
            markResolved(kind, notice.operationID, version: version, state: state)
            noticeEndings[notice.noticeID] = DeviceApprovalEnding(kind: kind, state: state)
        }
        // A tapped push waits for its signed notice; this is it, verified.
        if pushOpening?.noticeID == notice.noticeID {
            pushOpening?.phase = .verified(cardID: cardID(forNotice: notice.noticeID))
        }
    }

    // MARK: Authenticated lists

    /// Replaces the enrollment cards with the account's pending list. Notice
    /// ids already known are kept so a tapped push still finds its card.
    func replaceEnrollments(_ views: [DeviceApprovalEnrollmentView]) {
        readRevisions[.approval] = nil
        let known = Dictionary(enrollments.map { ($0.id, $0.noticeID) }, uniquingKeysWith: { first, _ in first })
        enrollments = views.filter { view in
            view.state == "pending"
                && !isResolved(.approval, view.enrollmentID.rawValue, at: UInt64(view.stateVersion.rawValue) ?? 0)
        }.map { view in
            DeviceApprovalEnrollmentCard(
                view: view, noticeID: known[view.enrollmentID.rawValue] ?? nil,
                isThisPhone: isThisPhone(view.target))
        }
    }

    /// Replaces the removal cards with the pending ones from the removals
    /// list, which also carries finished removals.
    func replaceRemovals(_ views: [DeviceApprovalRemovalView]) {
        readRevisions[.removal] = nil
        let known = Dictionary(removals.map { ($0.id, $0.noticeID) }, uniquingKeysWith: { first, _ in first })
        removals = views.filter { view in
            view.state == "pending"
                && !isResolved(.removal, view.removalID.rawValue, at: UInt64(view.stateVersion.rawValue) ?? 0)
        }.map { view in
            DeviceApprovalRemovalCard(
                view: view, noticeID: known[view.removalID.rawValue] ?? nil,
                isThisPhone: isThisPhone(view.target))
        }
    }

    /// Applies a merge read: a pending merge keeps or gains its card, any
    /// other state removes it.
    func applyMerge(_ view: DeviceApprovalMergeView) {
        readRevisions[.merge] = nil
        let id = view.mergeID.rawValue
        let version = UInt64(view.stateVersion.rawValue) ?? 0
        guard view.state == "pending" else {
            markResolved(.merge, id, version: version, state: view.state)
            return
        }
        guard !isResolved(.merge, id, at: version) else { return }
        let noticeID = merges.first { $0.id == id }?.noticeID
        upsert(&merges, DeviceApprovalMergeCard(view: view, noticeID: noticeID))
    }

    /// Drops a merge the service no longer knows (404 `merge_not_found`).
    func forgetMerge(id: String) {
        readRevisions[.merge] = nil
        merges.removeAll { $0.id == id }
    }

    /// Replaces the merge cards with the account's held list. Every row the
    /// service lists draws a card, whatever its state, except a row at or
    /// below a version this phone already saw resolved, which stays gone so
    /// a stale list can't bring a settled card back. A row that is no longer
    /// pending shows how it ended instead of offering an action (see the card
    /// presentation). Notice ids already known are kept so a tapped push
    /// still finds its card.
    func replaceMerges(_ views: [DeviceApprovalMergeView]) {
        readRevisions[.merge] = nil
        let known = Dictionary(merges.map { ($0.id, $0.noticeID) }, uniquingKeysWith: { first, _ in first })
        merges = views.filter { view in
            !isResolved(.merge, view.mergeID.rawValue, at: UInt64(view.stateVersion.rawValue) ?? 0)
        }.map { view in
            DeviceApprovalMergeCard(
                view: view, noticeID: known[view.mergeID.rawValue] ?? nil)
        }
    }

    // MARK: Decisions this phone made

    /// Records the view a decision returned, which is final for that card.
    func applyDecision(_ success: DeviceApprovalSuccess) {
        switch success {
        case let .enrollment(view):
            markResolved(.approval, view.enrollmentID.rawValue, version: UInt64(view.stateVersion.rawValue) ?? 0,
                         state: view.state)
        case let .removal(view):
            markResolved(.removal, view.removalID.rawValue, version: UInt64(view.stateVersion.rawValue) ?? 0,
                         state: view.state)
        case let .merge(view):
            markResolved(.merge, view.mergeID.rawValue, version: UInt64(view.stateVersion.rawValue) ?? 0,
                         state: view.state)
        case .registration, .collection, .refresh:
            break
        }
    }

    // MARK: Reading for the screens

    /// How an operation ended, when this phone has seen its resolved notice
    /// or final view.
    func ending(_ kind: DeviceApprovalNotice.Kind, id: String) -> DeviceApprovalEnding? {
        endings[Self.key(kind, id)]
    }

    /// The registry's name for the device an enrollment replaces, or nil when
    /// the registry lists no device with both its id and its approval
    /// fingerprint. The fingerprint is computed here from the registry row's
    /// own keys, so a row can lend its name only to the device it really is.
    func predecessorName(_ predecessor: DeviceApprovalPredecessor) -> String? {
        registeredDevices.first { device in
            device.x25519Hex == predecessor.deviceID.rawValue
                && (try? DeviceApprovalFingerprint(
                    roster: .rendezvous, ed25519Hex: device.ed25519Hex, x25519Hex: device.x25519Hex))?.hex
                == predecessor.approvalFingerprint.rawValue
        }?.name
    }

    /// Whether this very device, with both of its keys, has been there. The account lists a device from its approval on, before the device
    /// has heard of it.
    func hasBeenOnline(_ target: DeviceApprovalTarget) -> Bool {
        guard let x25519 = target.x25519PublicKey?.rawValue else { return false }
        return seenOnline.contains(x25519 + target.ed25519PublicKey.rawValue)
    }

    // MARK: Push

    /// The card a verified notice delivered, for a tapped push. Only a card
    /// with that notice id counts: the push names a notice, and the lists
    /// carry none.
    func cardID(forNotice noticeID: String) -> DeviceApprovalCardID? {
        let approval = enrollments.first { $0.noticeID == noticeID }.map { DeviceApprovalCardID(family: .approval, operationID: $0.id) }
        let removal = removals.first { $0.noticeID == noticeID }.map { DeviceApprovalCardID(family: .removal, operationID: $0.id) }
        let merge = merges.first { $0.noticeID == noticeID }.map { DeviceApprovalCardID(family: .merge, operationID: $0.id) }
        let matches = [approval, removal, merge].compactMap { $0 }
        return matches.count == 1 ? matches.first : nil
    }

    // MARK: Helpers

    private func isThisPhone(_ target: DeviceApprovalTarget) -> Bool {
        guard let ownDeviceID else { return false }
        return target.roster == .rendezvous && target.deviceID.rawValue == ownDeviceID
    }

    private static func key(_ kind: DeviceApprovalNotice.Kind, _ id: String) -> String {
        "\(kind.rawValue):\(id)"
    }

    private func isResolved(_ kind: DeviceApprovalNotice.Kind, _ id: String, at version: UInt64) -> Bool {
        guard let resolved = resolvedVersions[Self.key(kind, id)] else { return false }
        return version <= resolved
    }

    /// A resolved operation's card is removed, not kept as an actionable
    /// card: a stale push or list can't make it actionable again.
    private func markResolved(_ kind: DeviceApprovalNotice.Kind, _ id: String, version: UInt64, state: String) {
        readRevisions[kind] = nil
        let key = Self.key(kind, id)
        if version >= (resolvedVersions[key] ?? 0) {
            endings[key] = DeviceApprovalEnding(kind: kind, state: state)
        }
        resolvedVersions[key] = max(resolvedVersions[key] ?? 0, version)
        switch kind {
        case .approval: enrollments.removeAll { $0.id == id }
        case .removal: removals.removeAll { $0.id == id }
        case .merge: merges.removeAll { $0.id == id }
        }
    }

    /// Adds a card or replaces the one with its id, unless the held card is
    /// newer: a replayed notice can arrive after a later version.
    private func upsert<Card: DeviceApprovalVersionedCard>(_ cards: inout [Card], _ card: Card) {
        if let index = cards.firstIndex(where: { $0.id == card.id }) {
            guard (UInt64(cards[index].stateVersion) ?? 0) <= (UInt64(card.stateVersion) ?? 0) else { return }
            cards[index] = card
        } else {
            cards.append(card)
        }
    }
}
