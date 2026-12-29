import Foundation
import Observation
import UIKit

/// The plans a sheet opened with. Saving one of them needs the same plans,
/// read again under the same trust id.
struct PlanPriceDraft {
    let providerID: String
    let plans: [PlanPrices.Plan]
    /// Revoked once Model Catalog serves other plans, another trust id, or
    /// withdraws its list.
    let lease: SignInReadLease
}

/// What the phone knows of one computer's Model Catalog: the plans read so
/// far, all under one trust id. A new trust id replaces every provider's
/// plans, even when the rates are the same.
///
/// Reads can overlap, so each takes a number from `begin()` before it is sent,
/// and an answer older than what is already known changes nothing.
@MainActor
@Observable
final class PlanPriceBook {
    /// The trust id the plans were read under, or nil for a Model Catalog
    /// that predates trust ids.
    private(set) var trustID: String?
    /// The plans the sheet offers, by Model Catalog's provider id.
    private(set) var plans: [String: [PlanPrices.Plan]] = [:]
    /// Model Catalog's name for each provider whose plans were read.
    private(set) var providerNames: [String: String] = [:]
    private(set) var isWithdrawn = false
    private var leases: [String: SignInReadLease] = [:]
    /// Set by the first trust id or withdrawal. From then on a reply without
    /// a trust id proves nothing.
    @ObservationIgnored private var requiresTrustID = false
    /// The number of the last read sent.
    @ObservationIgnored private(set) var started = 0
    /// The newest read whose answer set the trust state.
    @ObservationIgnored private var applied = 0
    /// Reads sent up to the last withdrawal. Their prices may predate it.
    @ObservationIgnored private var withdrawnThrough = 0
    /// The newest read accepted for each provider.
    @ObservationIgnored private var accepted: [String: Int] = [:]
    @ObservationIgnored private let pairing: UUID?

    init(pairing: UUID? = nil) { self.pairing = pairing }

    private static let books = NSMapTable<AnyObject, PlanPriceBook>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    /// The book every page of one computer shares, so that a trust id or a
    /// withdrawal seen on one page holds on the others and after they close.
    /// It lasts as long as the computer's client and its pairing.
    static func shared(by client: any ManagementClient) -> PlanPriceBook {
        // A struct client has no lasting identity to keep a book under.
        guard type(of: client) is AnyClass else { return PlanPriceBook() }
        let key = client as AnyObject
        let pairing = (client as? any PairedComputerClient)?.pushPairingGeneration
        if let book = books.object(forKey: key), book.pairing == pairing { return book }
        let book = PlanPriceBook(pairing: pairing)
        books.setObject(book, forKey: key)
        return book
    }

    func begin() -> Int {
        started += 1
        return started
    }

    /// Takes the prices that read number `read` returned for `provider`.
    func accept(_ prices: PlanPrices, for provider: String, read: Int) {
        guard read > withdrawnThrough, prices.trustID != nil || !requiresTrustID else { return }
        if isWithdrawn || prices.trustID != trustID {
            guard read > applied else { return }
            clear()
            isWithdrawn = false
            trustID = prices.trustID
        } else {
            guard read > accepted[provider] ?? 0 else { return }
        }
        if prices.trustID != nil { requiresTrustID = true }
        applied = max(applied, read)
        accepted[provider] = read
        let choices = prices.choices(for: provider)
        if plans[provider] != choices || leases[provider] == nil {
            leases[provider]?.revoke()
            leases[provider] = SignInReadLease()
            plans[provider] = choices
        }
        providerNames[provider] = prices.plans.first { $0.providerID == provider && $0.providerName != nil }?.providerName
    }

    /// Drops every price after read number `read` was refused because Model
    /// Catalog's list was withdrawn.
    func withdraw(read: Int) {
        guard read > withdrawnThrough, read > applied else { return }
        clear()
        trustID = nil
        isWithdrawn = true
        requiresTrustID = true
        applied = started
        withdrawnThrough = started
    }

    private func clear() {
        leases.values.forEach { $0.revoke() }
        leases = [:]
        plans = [:]
        providerNames = [:]
        accepted = [:]
    }

    func draft(for provider: String) -> PlanPriceDraft? {
        guard let choices = plans[provider], !choices.isEmpty, let lease = leases[provider] else { return nil }
        return PlanPriceDraft(providerID: provider, plans: choices, lease: lease)
    }

    /// Whether the plans in `draft` are still the ones this computer serves.
    func holds(_ draft: PlanPriceDraft) -> Bool {
        leases[draft.providerID] === draft.lease
    }

    /// Whether a read sent after read number `read` was accepted for `provider`.
    func wasRead(_ provider: String, after read: Int) -> Bool {
        (accepted[provider] ?? 0) > read
    }
}

/// Asks a page to read its prices again once a minute, and when the app
/// returns to the foreground, only while the page is on screen.
@MainActor
final class PriceCheckLifetime: NSObject {
    enum Cause: Equatable { case foreground, minute }

    private let interval: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let check: @MainActor (Cause) -> Void
    private var inView = false
    private var foreground = true
    private var loop: Task<Void, Never>?

    init(interval: Duration = .seconds(60),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         check: @escaping @MainActor (Cause) -> Void) {
        self.interval = interval
        self.sleep = sleep
        self.check = check
        super.init()
    }

    deinit { loop?.cancel() }

    /// Starts the minute checks. The page itself reads its prices as it
    /// appears, so this doesn't ask for a read at once.
    func start(in scene: UIWindowScene?) {
        stop()
        inView = true
        foreground = scene.map { $0.activationState == .foregroundActive } ?? true
        if let scene {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(sceneActivated), name: UIScene.didActivateNotification, object: scene)
            center.addObserver(self, selector: #selector(sceneDeactivated), name: UIScene.willDeactivateNotification, object: scene)
        }
        restart()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        inView = false
        restart()
    }

    @objc private func sceneActivated() { setForeground(true) }
    @objc private func sceneDeactivated() { setForeground(false) }

    func setForeground(_ value: Bool) {
        guard value != foreground else { return }
        foreground = value
        restart()
        if inView, foreground { check(.foreground) }
    }

    private func restart() {
        loop?.cancel()
        loop = nil
        guard inView, foreground else { return }
        loop = Task { [weak self, sleep, interval] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.check(.minute)
            }
        }
    }
}
