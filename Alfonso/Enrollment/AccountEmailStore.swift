import Foundation

/// The email of the account this phone is signed in to, shown at the bottom
/// of the home screen's menu.
///
/// Kept in the app's preferences rather than the Keychain: it isn't a
/// secret, and losing it costs only its line in the menu. It is written when
/// this phone signs in with an email code.
struct AccountEmailStore {
    static let key = "alfonso.account.email"
    let defaults: UserDefaults

    init(defaults: UserDefaults = AppStores.current.settings) {
        self.defaults = defaults
    }

    /// The stored email, or nil when none is known.
    var email: String? {
        guard let stored = defaults.string(forKey: Self.key), !stored.isEmpty else { return nil }
        return stored
    }

    /// Stores `email`, trimmed. An empty or missing email clears what is
    /// stored, so the menu never shows an address that isn't this account's.
    func save(_ email: String?) {
        let trimmed = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set(trimmed, forKey: Self.key)
        }
    }
}

/// Keeps the stored account email current. It asks the account service when
/// the home screen first appears and each time the menu opens, at most once
/// a minute, and changes what is stored only when the service answers with
/// the email itself or says the account has none.
@MainActor
final class AccountEmailRefresher {
    typealias Fetch = @Sendable (String) async -> AccountClient.DeviceAccountReply

    /// The least time between two asks. A reader opening and closing the
    /// menu repeatedly would otherwise ask on every open, and the service
    /// allows each network address a fixed number of calls an hour.
    static let minimumInterval: TimeInterval = 60

    private let store: AccountEmailStore
    private let bearer: @Sendable () -> String?
    private let fetch: Fetch
    private let now: () -> Date
    private var lastAttempt: Date?
    private var inFlight: Task<String?, Never>?
    private var generation = UUID()

    init(
        store: AccountEmailStore = AccountEmailStore(),
        bearer: @escaping @Sendable () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() },
        fetch: @escaping Fetch = { [client = AccountClient()] in await client.deviceAccount(bearer: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.bearer = bearer
        self.fetch = fetch
        self.now = now
    }

    /// The email to show now.
    var email: String? { store.email }

    func forgetDeletedAccount() {
        generation = UUID()
        inFlight?.cancel()
        inFlight = nil
        lastAttempt = nil
        store.save(nil)
    }

    /// Asks the account service again, unless it was asked within the last
    /// minute or this phone holds no device token, and returns the email to
    /// show afterwards. Calls made while one is in flight share it.
    func refresh() async -> String? {
        if let inFlight { return await inFlight.value }
        if let lastAttempt, now().timeIntervalSince(lastAttempt) < Self.minimumInterval {
            return store.email
        }
        guard let bearer = bearer() else { return store.email }
        lastAttempt = now()
        let fetch = fetch
        let store = store
        let current = generation
        let task = Task { [weak self] () -> String? in
            let reply = await fetch(bearer)
            guard self?.generation == current, !Task.isCancelled else { return nil }
            if case .email(let email) = reply { store.save(email) }
            return store.email
        }
        inFlight = task
        let email = await task.value
        if generation == current { inFlight = nil }
        return email
    }
}
