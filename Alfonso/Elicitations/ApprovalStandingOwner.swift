import Foundation
import Observation
import SignedKit
import Synchronization
import UIKit

/// One rules handle for as long as a computer is paired, even if its client is replaced.
@MainActor @Observable
final class ApprovalStandingOwner {
    struct Wire {
        let session: @MainActor () async -> UInt64?
        let call: @MainActor (FedOperation, [String: any Sendable], UInt64, @escaping @Sendable () -> Bool) async throws -> Data
        let register: @MainActor (String, UInt64, @escaping @Sendable () -> Bool) async -> ApprovalStanding.End
    }

    private final class Rules: Sendable {
        let locked: Mutex<ApprovalStanding>
        init(_ rules: sending ApprovalStanding) { locked = Mutex(rules) }
        func mayLeave(_ number: UInt64) -> Bool { locked.withLock { $0.mayLeave(number) } }
    }

    @ObservationIgnored private let rules: Rules?
    @ObservationIgnored private var wire: Wire?
    @ObservationIgnored private var session: ApprovalStanding.Session?
    @ObservationIgnored private var binding = UUID()
    private(set) var standing: ApprovalStanding.Standing = .notKnown
    private(set) var askAgain: ApprovalStanding.AskAgain?

    init() {
        if let made = try? ApprovalStanding() { rules = Rules(made) } else { rules = nil }
    }

    func use(_ wire: Wire?) {
        binding = UUID()
        self.wire = wire
        sessionIs(nil)
    }

    func sessionIs(_ session: ApprovalStanding.Session?) {
        self.session = session
        tell(.session(session: session))
    }

    func frontIs(_ front: ApprovalStanding.Front?) { tell(.front(front: front)) }
    func pressAskAgain() { tell(.askAgain) }

    nonisolated func allowsPresenceAnswer() -> Bool {
        guard let rules else { return true }
        let standing = rules.locked.withLock { $0.view.standing }
        return (try? ApprovalStanding.verify(standing, words: .init(computer: "", device: .iphone, languages: [])).maySayYes) ?? false
    }

    private func tell(_ event: ApprovalStanding.Event) {
        guard let rules, let turn = try? rules.locked.withLock({ rules in
            let actions = try rules.handle(event)
            return (actions, rules.view)
        }) else { return }
        if standing != turn.1.standing { standing = turn.1.standing }
        if askAgain != turn.1.askAgain { askAgain = turn.1.askAgain }
        for action in turn.0 {
            let wire = self.wire
            let binding = self.binding
            Task { [weak self] in
                await self?.perform(action, rules: rules, wire: wire, binding: binding)
            }
        }
    }

    private func perform(_ action: ApprovalStanding.Action, rules: Rules, wire: Wire?, binding: UUID) async {
        let number: UInt64, serial: UInt64
        switch action {
        case .read(let n, let s), .register(let n, let s, _): (number, serial) = (n, s)
        }
        let mayLeave: @Sendable () -> Bool = { rules.mayLeave(number) }
        let end: ApprovalStanding.Event
        switch action {
        case .read:
            let body: Data?
            if let wire, self.binding == binding, mayLeave() {
                body = try? await wire.call(.approvalKeyStanding, [:], serial, mayLeave)
            } else { body = nil }
            end = .answered(number: number, reply: body)
        case .register(_, _, let fingerprint):
            let result: ApprovalStanding.End
            if let wire, self.binding == binding, mayLeave() {
                result = await wire.register(fingerprint, serial, mayLeave)
            } else { result = .refused }
            end = .asked(number: number, end: result)
        }
        // The end and install notifications are on separate streams. An old answer can return before either is observed.
        if let wire, await wire.session() != serial, self.binding == binding, session?.id == serial {
            sessionIs(nil)
        }
        tell(end)
    }
}

extension ApprovalStanding.Words {
    @MainActor static func onThisDevice(computer: String, languages: [String] = Bundle.main.preferredLocalizations) -> Self {
        .init(computer: computer, device: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone, languages: languages)
    }
}

/// Keeps the paired owners alive and tells them which page is over the others.
@MainActor @Observable
final class ApprovalStandings {
    private struct Binding {
        let client: FedManagementClient
        let account: String
        let lifetime = UUID()
        var refresh = UUID()
    }

    private struct Page: Equatable {
        let token: UUID
        let computer: String
        let front: ApprovalStanding.Front
    }

    private final class Observers {
        var tokens: [any NSObjectProtocol] = []
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    private(set) var owners: [String: ApprovalStandingOwner] = [:]
    @ObservationIgnored private var bindings: [String: Binding] = [:]
    @ObservationIgnored private var pages: [Page] = []
    @ObservationIgnored private var foreground = UIApplication.shared.applicationState != .background
    /// A page that is about all computers asks each of them, without being one computer's page.
    @ObservationIgnored private var wanted: Set<UUID> = []
    @ObservationIgnored private let observers = Observers()

    init(owners: [String: ApprovalStandingOwner] = [:]) {
        self.owners = owners
        observers.tokens = [(UIApplication.didEnterBackgroundNotification, false),
                            (UIApplication.willEnterForegroundNotification, true)].map { name, foreground in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.foregroundIs(foreground) }
            }
        }
    }

    func bind(_ clients: [String: FedManagementClient], account: String, registry: ConfigConsentKeyRegistry) {
        for id in owners.keys where clients[id] == nil {
            owners.removeValue(forKey: id)?.use(nil)
            bindings[id] = nil
        }
        for (id, client) in clients {
            if let bound = bindings[id], bound.client === client, bound.account == account { continue }
            bindings[id] = Binding(client: client, account: account)
            let owner = owners[id] ?? ApprovalStandingOwner()
            owner.use(.init(session: { client.presenceSessionSerial() }, call: { method, params, session, mayLeave in
                try await client.consentSessionCall(method, params: params, session: session, mayLeave: mayLeave)
            }, register: { [weak registry] key, session, mayLeave in
                guard let registry else { return .refused }
                return await registry.askAgain(computerID: id, client: client, session: session, key: key, mayLeave: mayLeave)
            }))
            owners[id] = owner
            if foreground, let page = pages.last, page.computer == id { owner.frontIs(page.front) } else { owner.frontIs(resting) }
        }
    }

    func refresh(_ id: String, client: any ConfigConsentSessions, key: @MainActor () -> String?) async {
        guard let bound = bindings[id], bound.client === (client as? FedManagementClient), let owner = owners[id] else { return }
        let ticket = UUID()
        bindings[id]?.refresh = ticket
        guard let session = bound.client.presenceSessionSerial(), bound.client.pairingLifetime.isCurrent else {
            owner.sessionIs(nil)
            return
        }
        let standing = await bound.client.consentSessionOffers(.approvalKeyStanding, session: session)
        let register = await bound.client.consentSessionOffers(.consentKeyRegister, session: session)
        guard bindings[id]?.lifetime == bound.lifetime, bindings[id]?.refresh == ticket, !Task.isCancelled else { return }
        guard bound.client.presenceSessionSerial() == session, bound.client.pairingLifetime.isCurrent else {
            owner.sessionIs(nil)
            return
        }
        owner.sessionIs(.init(id: session, pairing: bound.client.pairingLifetime.generation.uuidString,
                              account: bound.account, key: key(), offersStanding: standing, offersRegister: register))
    }

    func front(_ token: UUID, computer: String? = nil, page: ApprovalStanding.Front? = nil) {
        let before = pages.last
        let next: Page? = if let computer, let page { Page(token: token, computer: computer, front: page) } else { nil }
        if pages.first(where: { $0.token == token }) == next { return }
        pages.removeAll { $0.token == token }
        if let next { pages.append(next) }
        if foreground { publishFront(from: before, to: pages.last) }
    }

    /// As long as anybody wants it, the standing on every computer is known.
    func wantAll(_ token: UUID, _ wants: Bool) {
        let before = !wanted.isEmpty
        if wants { wanted.insert(token) } else { wanted.remove(token) }
        guard foreground, before != !wanted.isEmpty else { return }
        for (id, owner) in owners where pages.last?.computer != id { owner.frontIs(resting) }
    }

    /// What a computer's rules hear while none of its own pages is in front.
    private var resting: ApprovalStanding.Front? { foreground && !wanted.isEmpty ? .computer : nil }

    private func foregroundIs(_ next: Bool) {
        guard foreground != next else { return }
        foreground = next
        publishFront(from: next ? nil : pages.last, to: next ? pages.last : nil)
        if !wanted.isEmpty { for (id, owner) in owners where pages.last?.computer != id { owner.frontIs(resting) } }
    }

    private func publishFront(from before: Page?, to after: Page?) {
        guard before != after else { return }
        if let before, before.computer != after?.computer { owners[before.computer]?.frontIs(resting) }
        if let after { owners[after.computer]?.frontIs(after.front) }
    }
}
