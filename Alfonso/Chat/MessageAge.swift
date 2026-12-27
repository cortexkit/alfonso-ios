import Foundation

/// How long a message has waited on this phone before it goes out. A person's message wakes a sleeping Fonso, except when the person
/// wrote it before the Sleep began: a phone without a network at 21:00 must not end at 23:00 a Sleep from 22:00.
enum MessageAge {
    /// Set by the outbox around the send of a message that has waited.
    @TaskLocal static var milliseconds: Int?

    /// A message that goes out within this time counts as sent right away.
    static let atOnce: TimeInterval = 2

    /// Nil for a message that goes out right away.
    static func waited(since written: Date, until now: Date) -> Int? {
        let seconds = now.timeIntervalSince(written)
        return seconds < atOnce ? nil : Int(seconds * 1000)
    }
}
