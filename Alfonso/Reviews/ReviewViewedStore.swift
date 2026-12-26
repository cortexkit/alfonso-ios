import Foundation

/// When the reader last had each review open on this phone, per computer.
///
/// Prefrontal doesn't record what the phone's user has seen, so the phone keeps it:
/// an agent reply later than the last time its review was open here is a new
/// reply (`AgentArtifact.hasNewReply`). Review ids are unique only on the
/// computer that holds them, hence the computer in the key.
///
/// Kept in `UserDefaults`; tests pass a defaults suite of their own.
@MainActor
final class ReviewViewedStore {
    static var standard: ReviewViewedStore { AppStores.current.reviewsViewed }

    private static let key = "reviews.lastOpenedAtMs"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// When the review was last open here, in milliseconds since 1970, or
    /// nil when it never was.
    func lastOpenedAtMs(computer: String, review: String) -> Int64? {
        (table[computer]?[review] as? NSNumber)?.int64Value
    }

    /// Records the review as open at `atMs`. A time earlier than the one held
    /// is ignored, so the record never moves back.
    func markOpened(computer: String, review: String, atMs: Int64) {
        if let held = lastOpenedAtMs(computer: computer, review: review), held >= atMs { return }
        var all = table
        var reviews = all[computer] ?? [:]
        reviews[review] = NSNumber(value: atMs)
        all[computer] = reviews
        defaults.set(all, forKey: Self.key)
    }

    private var table: [String: [String: Any]] {
        defaults.dictionary(forKey: Self.key) as? [String: [String: Any]] ?? [:]
    }
}
