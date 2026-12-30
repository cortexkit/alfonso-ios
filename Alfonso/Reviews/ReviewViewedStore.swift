import Foundation
import Observation

/// The newest answer that each review has shown on this phone, per computer.
///
/// Prefrontal doesn't record what the phone's user has seen, so the phone keeps it: a Fonso's reply later than the newest one shown here is
/// new (`AgentArtifact.hasNewReply`, `AskReviewNews`). Both times come from the computer's clock, so a phone clock that is wrong changes
/// nothing. Review ids are unique only on the computer that holds them, hence the computer in the key.
///
/// Kept in `UserDefaults`; tests pass a defaults suite of their own.
@MainActor @Observable
final class ReviewViewedStore {
    static var standard: ReviewViewedStore { AppStores.current.reviewsViewed }

    private static let key = "reviews.lastOpenedAtMs"

    @ObservationIgnored private let defaults: UserDefaults
    /// Goes up with every answer that is shown for the first time, for those that watch.
    private(set) var answersShown = 0

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// When the newest reply that the review has shown here was written, in milliseconds since 1970, or nil when it never showed one.
    func lastOpenedAtMs(computer: String, review: String) -> Int64? {
        (table[computer]?[review] as? NSNumber)?.int64Value
    }

    /// Records that the review showed a reply written at `atMs`. A time earlier than the one held is ignored, so the record never moves back.
    func markOpened(computer: String, review: String, atMs: Int64) {
        if let held = lastOpenedAtMs(computer: computer, review: review), held >= atMs { return }
        var all = table
        var reviews = all[computer] ?? [:]
        reviews[review] = NSNumber(value: atMs)
        all[computer] = reviews
        defaults.set(all, forKey: Self.key)
        answersShown += 1
    }

    private var table: [String: [String: Any]] {
        defaults.dictionary(forKey: Self.key) as? [String: [String: Any]] ?? [:]
    }
}
