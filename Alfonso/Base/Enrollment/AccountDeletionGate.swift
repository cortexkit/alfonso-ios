import Foundation
import SubcFed

/// A durable terminal latch shared by HTTP, rendezvous and the root. The
/// generation also fences clients and replies left over from the old account.
///
/// Two things close it: the account was deleted, or the account no longer has
/// this phone. While it is closed the app calls nobody, whichever it was.
package final class AccountDeletionGate: NSObject, @unchecked Sendable {
    package static var live: AccountDeletionGate { AppStores.current.accountDeletionGate }
    package static let didDelete = Notification.Name("Alfonso.accountDeleted")
    private static let terminalKey = "account-deletion.terminal"
    private static let deletedIDsKey = "account-deletion.deleted-ids"
    private static let deletionDateKey = "account-deletion.last-latched-at"
    private static let removalReasonKey = "account-removal.reason"
    private static let removalLossesKey = "account-removal.losses"

    /// Why the phone leaves its account.
    package enum Reason: String, Sendable {
        case accountDeleted
        /// The person removed this phone on this phone.
        case removedHere
        /// The account says that it doesn't have this phone any more.
        case removedElsewhere
        /// The settings came from another phone, in a backup. The account
        /// doesn't know this one yet.
        case newPhone

        package var isRemoval: Bool { self != .accountDeleted }
    }

    /// What the sign-in page says about a removal, until the person begins to
    /// sign in.
    package struct Removal: Equatable, Sendable {
        package let reason: Reason
        package let losses: AccountLossCounts

        package init(reason: Reason, losses: AccountLossCounts) {
            self.reason = reason
            self.losses = losses
        }
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var generation = UUID()
    /// Handlers for the current generation only.
    private var retirements: [UUID: @Sendable () -> Void] = [:]

    package init(defaults: UserDefaults = AppStores.current.settings) {
        self.defaults = defaults
        super.init()
    }

    /// Whether the latch is closed, for either reason.
    package var isDeleted: Bool { lock.withLock { defaults.bool(forKey: Self.terminalKey) } }

    /// Why the latch is closed, or nil while it's open. Builds that knew only
    /// deleted accounts stored no reason.
    package var reason: Reason? {
        lock.withLock { defaults.bool(forKey: Self.terminalKey) ? storedRemoval ?? .accountDeleted : nil }
    }

    private var storedRemoval: Reason? {
        defaults.string(forKey: Self.removalReasonKey).flatMap(Reason.init(rawValue:)).flatMap { $0.isRemoval ? $0 : nil }
    }

    /// What was counted before anything of the account was deleted.
    package var losses: AccountLossCounts? {
        lock.withLock {
            defaults.data(forKey: Self.removalLossesKey).flatMap { try? JSONDecoder().decode(AccountLossCounts.self, from: $0) }
        }
    }

    /// Keeps the first count. After an interruption the phone may already have
    /// deleted part of what was counted, so a second count would be too low.
    package func keepLosses(_ counts: AccountLossCounts) {
        guard losses == nil, let data = try? JSONEncoder().encode(counts) else { return }
        lock.withLock {
            guard defaults.bool(forKey: Self.terminalKey), storedRemoval != nil else { return }
            defaults.set(data, forKey: Self.removalLossesKey)
        }
    }

    /// The removal that the sign-in page still has to tell about.
    package var removalToShow: Removal? {
        guard !isDeleted, let reason = lock.withLock({ storedRemoval }) else { return nil }
        return Removal(reason: reason, losses: losses ?? AccountLossCounts())
    }

    package func forgetShownRemoval() {
        lock.withLock {
            guard !defaults.bool(forKey: Self.terminalKey) else { return }
            forgetRemoval()
        }
    }

    private func forgetRemoval() {
        defaults.removeObject(forKey: Self.removalReasonKey)
        defaults.removeObject(forKey: Self.removalLossesKey)
    }

    package func refusesShare(createdAt: Date) -> Bool {
        lock.withLock {
            if defaults.bool(forKey: Self.terminalKey) { return true }
            return (defaults.object(forKey: Self.deletionDateKey) as? Date).map { createdAt <= $0 } ?? false
        }
    }

    package func activeGeneration() throws -> UUID {
        try lock.withLock {
            guard !defaults.bool(forKey: Self.terminalKey) else { throw FedFailure.accountDeleted }
            return generation
        }
    }

    package func check(_ expected: UUID) throws {
        guard try activeGeneration() == expected else { throw FedFailure.accountDeleted }
    }

    /// Runs `handler` once when the generation `expected` stops being active,
    /// whether its account is deleted or signed out, or at once if it already
    /// has. It runs on the thread that ends the generation, before
    /// `didDelete` is posted and with no lock held, and must return quickly.
    package func onRetirement(of expected: UUID, _ handler: @escaping @Sendable () -> Void) -> RetirementRegistration {
        let id = UUID()
        let alreadyRetired = lock.withLock {
            guard generation == expected, !defaults.bool(forKey: Self.terminalKey) else { return true }
            retirements[id] = handler
            return false
        }
        if alreadyRetired { handler() }
        return RetirementRegistration { [weak self] in
            guard let self else { return }
            // Handed out of the lock, so whatever the handler holds is
            // released after it.
            _ = self.lock.withLock { self.retirements.removeValue(forKey: id) }
        }
    }

    /// The handlers to run once the lock is released.
    private func takeRetirements() -> [@Sendable () -> Void] {
        defer { retirements = [:] }
        return Array(retirements.values)
    }

    package func allowsCredential(accountID: String?) -> Bool {
        lock.withLock {
            guard !defaults.bool(forKey: Self.terminalKey) else { return false }
            guard let accountID else { return true }
            return !(defaults.stringArray(forKey: Self.deletedIDsKey) ?? []).contains(accountID)
        }
    }

    /// Such an answer needs no message where it arrives: a deleted account
    /// takes the whole app to its own page.
    package static func isAccountDeleted(_ error: any Error) -> Bool {
        (error as? FedPushServiceRefusal) == .accountDeleted || (error as? FedFailure) == .accountDeleted
    }

    package func reportDeleted(accountID: String?, generation expected: UUID) {
        var retired: [@Sendable () -> Void] = []
        let changed = lock.withLock {
            guard generation == expected else { return false }
            let alreadyDeleted = defaults.bool(forKey: Self.terminalKey)
            if let accountID, !accountID.isEmpty {
                let old = defaults.stringArray(forKey: Self.deletedIDsKey) ?? []
                guard alreadyDeleted || !old.contains(accountID) else { return false }
                if !old.contains(accountID) { defaults.set(old + [accountID], forKey: Self.deletedIDsKey) }
            }
            if !alreadyDeleted {
                // Without a stored reason the latch means a deleted account.
                forgetRemoval()
                defaults.set(Date(), forKey: Self.deletionDateKey)
                defaults.set(true, forKey: Self.terminalKey)
                retired = takeRetirements()
            }
            return !alreadyDeleted
        }
        retired.forEach { $0() }
        if changed { NotificationCenter.default.post(name: Self.didDelete, object: self) }
    }

    /// Closes the latch because the account doesn't have this phone. Of a phone
    /// that was signed in only the account may say so: call this only once it
    /// confirmed the removal this phone asked for, or answered a token renewal
    /// with `device_removed`.
    ///
    /// The account's id isn't recorded, since the same person may sign in to the
    /// same account again. A latch that is already closed keeps its reason.
    package func reportRemoved(_ reason: Reason, generation expected: UUID? = nil) {
        guard reason.isRemoval else { return }
        let retired = lock.withLock { () -> [@Sendable () -> Void]? in
            guard expected.map({ $0 == generation }) ?? true, !defaults.bool(forKey: Self.terminalKey) else { return nil }
            // The reason comes before the latch. An app that ends between the two
            // must not take this for a deleted account, which keeps its data.
            defaults.removeObject(forKey: Self.removalLossesKey)
            defaults.set(reason.rawValue, forKey: Self.removalReasonKey)
            defaults.set(Date(), forKey: Self.deletionDateKey)
            defaults.set(true, forKey: Self.terminalKey)
            return takeRetirements()
        }
        guard let retired else { return }
        retired.forEach { $0() }
        NotificationCenter.default.post(name: Self.didDelete, object: self)
    }

    /// Only call after clearing the account pins and the old paired computer list.
    package func finishSigningOut() {
        let retired = lock.withLock {
            generation = UUID()
            defaults.removeObject(forKey: "account-deletion.signed-out")
            defaults.removeObject(forKey: "account-deletion.needs-replacement-push-key")
            defaults.removeObject(forKey: Self.terminalKey)
            return takeRetirements()
        }
        retired.forEach { $0() }
    }
}

extension AppStores {
    package var accountDeletionGate: AccountDeletionGate { store { AccountDeletionGate(defaults: settings) } }
}
