import Foundation
import Observation

/// The time on one paired computer, as far as this phone knows it.
///
/// A card's deadlines are written by the clock of the computer that holds it,
/// and the phone's own clock can be minutes away from that one. Cards carry
/// the computer's time when the reply was built (`servedAtMs`). This keeps the
/// latest of those together with the moment it belongs to on a clock that
/// nobody can set and that runs on while the phone sleeps, so the computer's
/// time now is the served time plus what has passed since.
///
/// For a reply that moment is when its request was sent. The computer read its
/// clock later than that, so the phone's idea of the time is a little ahead
/// and never promises time a card no longer has.
///
/// Holds the time in memory only. Safe to use from any thread, because replies
/// are read away from the main actor.
///
/// Observable, because a permission that begins with the yes is signed with this
/// time: when a reply moves it, the open request's page has to hear of it.
final class ServedClock: Sendable, Observable {
    typealias Moment = ContinuousClock.Instant

    private struct Reading {
        let servedAtMs: Int64
        let moment: Moment
    }

    private let reading = LockedValue<Reading?>(nil)
    private let steadyNow: @Sendable () -> Moment
    private let observers = ObservationRegistrar()

    init(steadyNow: @escaping @Sendable () -> Moment = { ContinuousClock.now }) {
        self.steadyNow = steadyNow
    }

    /// The moment to hand back to `set(from:at:)`: take it just before sending
    /// a request, or as a watch notice arrives.
    func moment() -> Moment { steadyNow() }

    /// Sets the clock from the card objects of one reply or notice. Every card
    /// of a reply carries the time that reply was built, so the largest is
    /// used. Cards without a usable time leave the clock as it is, and so does
    /// a reply whose request was sent before the one that set it, whichever
    /// reply came first.
    func set(from cards: [Any], at moment: Moment) {
        guard let served = cards.compactMap(Self.servedAtMs).max() else { return }
        observers.withMutation(of: self, keyPath: \.latest) {
            reading.withLock { current in
                if let current, moment < current.moment { return }
                current = Reading(servedAtMs: served, moment: moment)
            }
        }
    }

    /// The computer's time now in milliseconds since 1970, or nil while no
    /// card from it has carried its time, as from an older Approvals.
    func nowMillis() -> Int64? {
        guard let reading = latest else { return nil }
        let passed = (steadyNow() - reading.moment).components
        return reading.servedAtMs + passed.seconds * 1_000 + passed.attoseconds / 1_000_000_000_000_000
    }

    private var latest: Reading? {
        observers.access(self, keyPath: \.latest)
        return reading.withLock { $0 }
    }

    /// A time that isn't a positive whole number counts as missing, and the
    /// card itself stays readable. So does one past the largest whole number
    /// JSON carries exactly, which no clock can mean.
    private static func servedAtMs(_ card: Any) -> Int64? {
        guard let number = (card as? [String: Any])?[ElicitationWireKeys.servedAtMs] as? NSNumber,
              CFGetTypeID(number) == CFNumberGetTypeID(), !CFNumberIsFloatType(number),
              number.compare(NSNumber(value: 0)) == .orderedDescending,
              number.compare(NSNumber(value: Int64(9_007_199_254_740_991))) != .orderedDescending else { return nil }
        return number.int64Value
    }
}
