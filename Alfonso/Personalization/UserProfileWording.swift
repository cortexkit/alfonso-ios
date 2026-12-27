import Foundation

/// What a person reads when the computer doesn't take an answer. The types that
/// the computer sends are in `UserProfile.swift`.
extension ProfileRefusal {
    var line: String {
        switch self {
        case let .tooLong(limit): String(localized: .Personalization.profileTooLong(limit: limit))
        case .lineBreak: String(localized: .Personalization.profileOneLine)
        case .unknownTimeZone: String(localized: .Personalization.profileNoZone)
        case .unknownScope: String(localized: .Personalization.profilePlaceGone)
        case .notSaved: String(localized: .Personalization.profileNotSaved)
        case .unconfirmed: String(localized: .Personalization.profileNotConfirmed)
        }
    }
}
