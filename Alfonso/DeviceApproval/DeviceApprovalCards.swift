import Foundation
import SubcFed

/// The name the phone shows for a device's platform, or nil for no platform
/// line at all.
///
/// Only the three platforms the design names for computers get a name.
/// `unknown` and any other value are client-declared text the phone can't
/// vouch for, so the card shows no platform line rather than repeating it;
/// such a value never refuses the card.
enum DeviceApprovalPlatform {
    static func displayName(_ platform: String) -> String? {
        switch platform {
        case "macos": return "macOS"
        case "linux": return "Linux"
        case "windows": return "Windows"
        default: return nil
        }
    }
}

/// What a person can do from a card. The model never offers an action the
/// design doesn't allow for that card.
enum DeviceApprovalAction: Equatable, Sendable {
    /// Approve a pending enrollment.
    case approve
    /// Cancel a pending enrollment.
    case cancel
    /// Authorize a pending removal now, without waiting for its deadline.
    case authorizeRemoval
    /// Cancel a pending removal.
    case cancelRemoval
    /// Veto a held account merge.
    case vetoMerge
}

/// Milliseconds since 1970 as a date. The design sends times as canonical
/// decimal strings, which SubcFed has already validated as integers no
/// larger than 2^53 - 1.
func deviceApprovalDate(_ value: DeviceApprovalValue) -> Date {
    Date(timeIntervalSince1970: TimeInterval(UInt64(value.rawValue) ?? 0) / 1_000)
}

/// A card for one operation, identified by the operation's id and carrying
/// the version of the view it shows.
protocol DeviceApprovalVersionedCard: Identifiable where ID == String {
    var stateVersion: String { get }
}

/// A pending enrollment: a computer or phone waiting to join the account.
///
/// Built only from a view SubcFed has checked, from a signed notice or the
/// authenticated approvals list. The comparison code is the one SubcFed
/// computed from the target's own keys, never a code the service supplied.
struct DeviceApprovalEnrollmentCard: DeviceApprovalVersionedCard, Sendable {
    /// The view the card shows. An approval or cancel is signed only against
    /// this exact view, so a challenge naming another predecessor, version or
    /// target is refused before Face ID is asked for.
    let view: DeviceApprovalEnrollmentView
    /// The signed notice that delivered it, or nil when it came from the list.
    let noticeID: String?
    /// True when the enrollment's target is this phone. A device can't
    /// approve its own enrollment, so the card then offers only Cancel.
    let isThisPhone: Bool

    var id: String { view.enrollmentID.rawValue }
    /// Untrusted text chosen by whoever enrolled the device. Shown as plain
    /// text only.
    var deviceName: String { view.deviceName }
    var platformName: String? { DeviceApprovalPlatform.displayName(view.platform) }
    /// Twelve digits in three groups of four, `dddd-dddd-dddd`.
    var comparisonCode: String { view.target.fingerprint.comparisonCode }
    var signInMethod: String { view.signInMethod }
    var createdAt: Date { deviceApprovalDate(view.createdAtMS) }
    /// When the device turns on by itself unless someone cancels. While
    /// `automaticHold` is set this is a lower bound, not a promise.
    var deadline: Date { deviceApprovalDate(view.activateAfterMS) }
    var automaticHold: String? { view.automaticHold }
    /// The device this enrollment replaces, which approval also retires, or
    /// nil for an addition.
    var predecessor: DeviceApprovalPredecessor? { view.predecessor }
    var stateVersion: String { view.stateVersion.rawValue }

    var actions: [DeviceApprovalAction] {
        guard view.state == "pending" else { return [] }
        return isThisPhone ? [.cancel] : [.approve, .cancel]
    }
}

/// A pending removal of a device, or a pending device-token rotation.
struct DeviceApprovalRemovalCard: DeviceApprovalVersionedCard, Sendable {
    let view: DeviceApprovalRemovalView
    let noticeID: String?
    /// True when the removal's target is this phone. The card then offers
    /// only Cancel; removing this phone at once is the separate
    /// "remove this phone" action.
    let isThisPhone: Bool

    var id: String { view.removalID.rawValue }
    var deviceName: String { view.deviceName }
    var platformName: String? { DeviceApprovalPlatform.displayName(view.platform) }
    var comparisonCode: String { view.target.fingerprint.comparisonCode }
    /// `revoke` or `rotate-token`.
    var kind: String { view.kind.rawValue }
    var signInMethod: String { view.signInMethod }
    var createdAt: Date { deviceApprovalDate(view.createdAtMS) }
    /// When the removal happens by itself unless someone cancels.
    var deadline: Date { deviceApprovalDate(view.executeAfterMS) }
    var automaticHold: String? { view.automaticHold }
    var stateVersion: String { view.stateVersion.rawValue }

    var actions: [DeviceApprovalAction] {
        guard view.state == "pending" else { return [] }
        return isThisPhone ? [.cancelRemoval] : [.authorizeRemoval, .cancelRemoval]
    }
}

/// A held merge of two accounts, which any active device of either account
/// can veto before its deadline. There is no action that shortens the hold.
struct DeviceApprovalMergeCard: DeviceApprovalVersionedCard, Sendable {
    let view: DeviceApprovalMergeView
    let noticeID: String?

    var id: String { view.mergeID.rawValue }
    var primaryAccount: String { view.primaryAccount.rawValue }
    var secondaryAccount: String { view.secondaryAccount.rawValue }
    var createdAt: Date { deviceApprovalDate(view.createdAtMS) }
    /// When the merge commits by itself unless vetoed.
    var deadline: Date { deviceApprovalDate(view.executeAfterMS) }
    var automaticHold: String? { view.automaticHold }
    var stateVersion: String { view.stateVersion.rawValue }

    var actions: [DeviceApprovalAction] {
        view.state == "pending" ? [.vetoMerge] : []
    }
}
