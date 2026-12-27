import Foundation
import SignedKit

/// What stands behind ticks, on a card or in the review of an installation.
protocol BehindTicks: Sendable, Equatable {
    var grants: ChoiceGrants { get }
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

    static let unreadableLine = String(localized: .Elicitations.permissionCardUnreadable)
    static let ticksFailedLine = String(localized: .Elicitations.permissionTicksFailed)

    @MainActor func line(computer: String?) -> String {
        switch self {
        case .unreadable: Self.unreadableLine
        case .computerTooOld: String(localized: .Elicitations.noTooOld(computer: computer))
        case .tooMany: String(localized: .Elicitations.permissionTooMany)
        case .time(.checkClock): String(localized: .Elicitations.signedCheckClock)
        case .time(.permissionOver): String(localized: .Elicitations.signedPermissionOver)
        case .time(.deliveryOver): String(localized: .Elicitations.signedDeliveryOver)
        case .time: GrantReviewView.timeElapsed
        case .noPasscode: String(localized: .Elicitations.phoneNoPasscode)
        case .keyNotKnown: String(localized: .Elicitations.keyUnknown(computer: computer))
        }
    }

    /// Whether the person can do something about it here.
    var canTryAgain: Bool { self == .keyNotKnown }
}
