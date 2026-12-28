import Synchronization

/// What a reservation counts against the call's one payload budget.
package struct CallPayloadAmount: Sendable, Hashable {
    /// Logical payload bytes: raw message bytes while queued, then the compact
    /// encoded size of whatever a holder keeps.
    package var bytes: Int = 0
    /// Report batches, frozen or pending.
    package var batches: Int = 0
    /// Distinct tool, speech and transcript ledger entries. These are never
    /// evicted, so they count until the call's state is discarded.
    package var ledgerEntries: Int = 0

    package static let zero = CallPayloadAmount()

    package static func bytes(_ count: Int) -> CallPayloadAmount { CallPayloadAmount(bytes: count) }

    fileprivate var isValid: Bool { bytes >= 0 && batches >= 0 && ledgerEntries >= 0 }

    fileprivate static func + (lhs: Self, rhs: Self) -> Self {
        CallPayloadAmount(bytes: lhs.bytes + rhs.bytes, batches: lhs.batches + rhs.batches,
                          ledgerEntries: lhs.ledgerEntries + rhs.ledgerEntries)
    }

    fileprivate static func - (lhs: Self, rhs: Self) -> Self {
        CallPayloadAmount(bytes: lhs.bytes - rhs.bytes, batches: lhs.batches - rhs.batches,
                          ledgerEntries: lhs.ledgerEntries - rhs.ledgerEntries)
    }

    fileprivate func fits(within limit: Self) -> Bool {
        bytes <= limit.bytes && batches <= limit.batches && ledgerEntries <= limit.ledgerEntries
    }

    package init(bytes: Int = 0, batches: Int = 0, ledgerEntries: Int = 0) {
        self.bytes = bytes
        self.batches = batches
        self.ledgerEntries = ledgerEntries
    }
}

/// The part of the call that holds a reserved unit. A unit moving between
/// holders keeps its reservation; only the label changes.
package enum CallPayloadHolder: Sendable, Hashable {
    case rawMessages
    case decodedEvents
    case transcriptAssembly
    case transcriptLedger
    case preConfirmation
    case reports
    case heldPersonLines
    case detachedSpeech
    case toolLedger
    case speechLedger
    case waitingResults
}

/// A handle to one reservation. Releasing it twice, or after the budget has
/// forgotten it, does nothing, so a copied handle cannot free bytes twice.
package struct CallPayloadReservation: Sendable, Hashable {
    fileprivate let budget: ObjectIdentifier
    fileprivate let id: UInt64
}

/// Raised by the reservation that would exceed the budget. Exactly one
/// overflow in a call has `isFirst` set: that reservation is the call's single
/// transition to locally incomplete. Every later attempt to grow also fails.
package struct CallPayloadOverflow: Error, Equatable, Sendable {
    package let isFirst: Bool

    package init(isFirst: Bool) {
        self.isFirst = isFirst
    }
}

/// The one per-call budget shared by every holder of call payload: queued
/// raw messages, transcript assembly, buffering before the computer confirms
/// the call, reports, held person lines, detached speech, ledgers and waiting
/// results. It never evicts anything to make room. The first reservation that
/// does not fit closes it for growth for the rest of the call; releases and
/// transfers keep working so already accepted work can drain.
///
/// Delegate callbacks reserve raw messages on arbitrary threads, so the state
/// sits behind a short memory-only lock that never calls out.
package final class CallPayloadBudget: Sendable {
    package static let callLimit = CallPayloadAmount(bytes: 16 * 1024 * 1024, batches: 1024, ledgerEntries: 16_384)

    private struct Entry {
        var amount: CallPayloadAmount
        var holder: CallPayloadHolder
    }

    private struct State {
        var used = CallPayloadAmount.zero
        var entries: [UInt64: Entry] = [:]
        var nextID: UInt64 = 1
        var overflowed = false
    }

    package let limit: CallPayloadAmount
    // Not `LockedValue`: the reservation paths need the typed throws of this one's `withLock`.
    private let state = Synchronization.Mutex(State())

    /// Tests may pass a smaller limit; a call uses `callLimit`.
    package init(limit: CallPayloadAmount = CallPayloadBudget.callLimit) {
        self.limit = limit
    }

    package var hasOverflowed: Bool { state.withLock { $0.overflowed } }

    package var used: CallPayloadAmount { state.withLock { $0.used } }

    package func used(by holder: CallPayloadHolder) -> CallPayloadAmount {
        state.withLock { state in
            state.entries.values.filter { $0.holder == holder }.reduce(.zero) { $0 + $1.amount }
        }
    }

    /// The amount a live reservation holds, or nil once it has been released.
    package func amount(of reservation: CallPayloadReservation) -> CallPayloadAmount? {
        guard owns(reservation) else { return nil }
        return state.withLock { $0.entries[reservation.id]?.amount }
    }

    package func holder(of reservation: CallPayloadReservation) -> CallPayloadHolder? {
        guard owns(reservation) else { return nil }
        return state.withLock { $0.entries[reservation.id]?.holder }
    }

    package func reserve(_ amount: CallPayloadAmount, for holder: CallPayloadHolder) throws(CallPayloadOverflow)
        -> CallPayloadReservation {
        precondition(amount.isValid, "A reservation cannot be negative")
        let id: UInt64 = try state.withLock { (state) throws(CallPayloadOverflow) -> UInt64 in
            try Self.grow(&state, by: amount, limit: limit)
            let id = state.nextID
            state.nextID += 1
            state.entries[id] = Entry(amount: amount, holder: holder)
            return id
        }
        return CallPayloadReservation(budget: ObjectIdentifier(self), id: id)
    }

    package func release(_ reservation: CallPayloadReservation) {
        guard owns(reservation) else { return }
        state.withLock { state in
            guard let entry = state.entries.removeValue(forKey: reservation.id) else { return }
            state.used = state.used - entry.amount
        }
    }

    /// Hands a reserved unit to another holder without releasing it first, so
    /// no other reservation can take its room in between.
    package func transfer(_ reservation: CallPayloadReservation, to holder: CallPayloadHolder) {
        guard owns(reservation) else { return }
        state.withLock { $0.entries[reservation.id]?.holder = holder }
    }

    /// Changes what a reservation holds. Shrinking always succeeds; growing
    /// fails like a new reservation and leaves the old amount in place.
    package func resize(_ reservation: CallPayloadReservation, to amount: CallPayloadAmount) throws(CallPayloadOverflow) {
        precondition(amount.isValid, "A reservation cannot be negative")
        guard owns(reservation) else { return }
        try state.withLock { (state) throws(CallPayloadOverflow) in
            guard let entry = state.entries[reservation.id] else { return }
            let growth = CallPayloadAmount(bytes: max(0, amount.bytes - entry.amount.bytes),
                                           batches: max(0, amount.batches - entry.amount.batches),
                                           ledgerEntries: max(0, amount.ledgerEntries - entry.amount.ledgerEntries))
            try Self.grow(&state, by: growth, limit: limit)
            // `grow` has already counted the growth; settle the rest of the change.
            state.used = state.used - growth - entry.amount + amount
            state.entries[reservation.id]?.amount = amount
        }
    }

    /// Moves everything `source` holds into `target`, without a release and
    /// re-reservation in between. `source` is released by the move.
    package func merge(_ source: CallPayloadReservation, into target: CallPayloadReservation) {
        guard owns(source), owns(target), source != target else { return }
        state.withLock { state in
            guard let kept = state.entries[target.id],
                  let moved = state.entries.removeValue(forKey: source.id) else { return }
            state.entries[target.id]?.amount = kept.amount + moved.amount
        }
    }

    private func owns(_ reservation: CallPayloadReservation) -> Bool {
        reservation.budget == ObjectIdentifier(self)
    }

    private static func grow(_ state: inout State, by amount: CallPayloadAmount,
                             limit: CallPayloadAmount) throws(CallPayloadOverflow) {
        guard amount != .zero else { return }
        guard !state.overflowed else { throw CallPayloadOverflow(isFirst: false) }
        let total = state.used + amount
        guard total.fits(within: limit) else {
            state.overflowed = true
            throw CallPayloadOverflow(isFirst: true)
        }
        state.used = total
    }
}
