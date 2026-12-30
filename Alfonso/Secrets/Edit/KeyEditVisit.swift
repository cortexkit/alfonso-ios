import Foundation
import Observation
import SignedKit

/// One open edit page, permanently attached to the list and vault that supplied the row.
@MainActor @Observable
final class KeyEditVisit {
    private let rules: KeyEditRules
    private let model: SecretsViewModel
    private let session: SecretVaultSession
    private let home: SecretHome.Home
    private let lease: PairedLease?
    private let languages: [String]
    private let mint: () -> (UInt64, [UInt8])
    private let input = KeyEditInput()
    private let observerID = UUID()
    private let lifetime = RevocableLease()
    @ObservationIgnored private var leaseEnd: LeaseEnd?
    @ObservationIgnored private var watchHome: Task<Void, Never>?
    @ObservationIgnored private var watchConnection: Task<Void, Never>?
    @ObservationIgnored private var sealed: [String: SealedDeposit] = [:]
    @ObservationIgnored private var sending: (attempt: UInt64, lease: RevocableLease)?

    let name: String
    private(set) var page: KeyEditRules.Page
    private(set) var websiteIDs: [UUID] = []
    private var cleanWebsites: [String]
    private(set) var hasKeyInput = false
    private(set) var keyClears = 0
    var hasWebsiteInput: Bool { page.websites.map(\.text) != cleanWebsites }

    init?(
        entry: SecretListEntry, model: SecretsViewModel, lease: PairedLease? = nil,
        languages: [String] = Bundle.main.preferredLocalizations,
        mint: @escaping () -> (UInt64, [UInt8]) = KeyEditVisit.freshID
    ) {
        guard let session = model.session, let home = model.home.home, let raw = entry.vaultRow,
              let rules = try? KeyEditRules(name: entry.name, memberID: home.memberID, computer: home.computerName),
              let id = try? rules.beginRead(),
              (try? rules.handle(.access(connected: Self.connected(session), changes: model.editChanges(on: session, computerKey: home.computerKey)))) != nil,
              (try? rules.handle(.read(id: id, reading: .row(body: raw), rulePorts: model.takesRulePorts))) != nil,
              let page = try? rules.page(languages: languages) else { return nil }
        self.name = entry.name
        self.model = model
        self.session = session
        self.home = home
        self.lease = lease
        self.languages = languages
        self.mint = mint
        self.rules = rules
        self.page = page
        cleanWebsites = page.websites.map(\.text)
        websiteIDs = page.websites.map { _ in UUID() }
        if let lease {
            leaseEnd = LeaseEnd(of: lease) { [weak self] in
                Task { @MainActor in self?.close(pairingEnded: true) }
            }
        }
        model.editReadListeners[observerID] = { [weak self] owner in
            guard let self, self.session === owner, lifetime.isLive, let id = try? self.rules.beginRead() else { return nil }
            return { [weak self] reading in self?.read(reading, id: id) }
        }
    }

    func open() {
        guard lifetime.isLive, watchHome == nil else { return }
        watchHome = Task { [weak self, model, home, session] in
            for await _ in Observations({ @MainActor in model.editChanges(on: session, computerKey: home.computerKey) }) {
                guard !Task.isCancelled else { break }
                self?.syncAccess()
            }
        }
        if let connection = session.keyEditConnection {
            watchConnection = Task { [weak self] in
                for await _ in await connection.reachabilityChanges() {
                    guard !Task.isCancelled else { break }
                    self?.syncAccess()
                }
            }
        }
        readAgain()
    }

    isolated deinit { close() }

    func close(pairingEnded: Bool = false) {
        guard lifetime.isLive else { return }
        lifetime.revoke()
        sending?.lease.revoke()
        model.editReadListeners.removeValue(forKey: observerID)
        watchHome?.cancel()
        watchConnection?.cancel()
        apply(pairingEnded ? .pairingEnded : .close)
        forgetKey()
        sealed.removeAll()
    }

    func changeWebsite(_ field: Int, to text: String) { apply(.websiteChanged(field: field, text: text), typing: true) }
    func leaveWebsite(_ field: Int) { apply(.websiteLeft(field: field)) }
    func addWebsite() { apply(.addWebsite, typing: true) }
    func removeWebsite(_ field: Int) { apply(.removeWebsite(field: field), typing: true, removed: field) }
    func cancelWebsites() { apply(.cancelWebsites, resetWebsites: true) }
    func openReplace() { syncAccess(); apply(.openReplace) }
    func closeReplace() { apply(.closeReplace) }

    func changeKey(_ value: String) {
        guard lifetime.isLive, page.replaceOpen, page.canType, let kind = page.kind else { return }
        let judgment = input.replace(with: value, kind: kind)
        hasKeyInput = !input.isEmpty
        apply(.keyChanged(looked: judgment))
    }

    func press(_ part: KeyEditRules.Part) {
        guard lifetime.isLive else { return }
        syncAccess()
        let (now, bytes) = mint()
        apply(.press(part: part, unixMs: now, random: bytes))
    }

    nonisolated private static func freshID() -> (UInt64, [UInt8]) {
        var random = SystemRandomNumberGenerator()
        return (UInt64(Date.now.timeIntervalSince1970 * 1000), (0..<10).map { _ in UInt8.random(in: .min ... .max, using: &random) })
    }

    private static func connected(_ session: SecretVaultSession) -> Bool {
        guard let connection = session.keyEditConnection else { return true }
        switch connection.reachabilitySnapshot.state {
        case .ready, .answered: return true
        case .unknown, .closed: return false
        }
    }

    private func syncAccess() {
        guard lifetime.isLive else { return }
        guard lease?.isLive != false else { close(pairingEnded: true); return }
        apply(.access(connected: Self.connected(session), changes: model.editChanges(on: session, computerKey: home.computerKey)))
    }

    private func read(_ result: KeyEditListReading, id: UInt64) {
        guard lifetime.isLive else { return }
        syncAccess()
        apply(result.event(for: name, id: id))
    }

    private func readAgain() {
        Task { [model, session] in _ = await model.readForKeyEdit(on: session) }
    }

    private func apply(_ event: KeyEditRules.Event, typing: Bool = false, removed: Int? = nil, resetWebsites: Bool = false) {
        let preserveDraft = typing || hasWebsiteInput
        guard let turn = try? rules.handle(event) else { return }
        for action in turn.actions { perform(action) }
        guard let next = try? rules.page(languages: languages) else { return }
        if next.websites.count < websiteIDs.count, let removed, websiteIDs.indices.contains(removed) {
            websiteIDs.remove(at: removed)
        }
        if websiteIDs.count > next.websites.count { websiteIDs.removeLast(websiteIDs.count - next.websites.count) }
        while websiteIDs.count < next.websites.count { websiteIDs.append(UUID()) }
        // A refresh of a clean page moves the baseline with the saved row. While typing, raw field changes still
        // need the discard question even when their normalized website set would not change the vault.
        if resetWebsites || !preserveDraft || next.saveWebsites.lastTry == .done {
            cleanWebsites = next.websites.map(\.text)
        }
        if page != next { page = next }
        if let sending, (try? rules.mayDispatch(sending.attempt)) != true { sending.lease.revoke() }
    }

    private func forgetKey() {
        input.clear()
        hasKeyInput = false
        keyClears &+= 1
    }

    private func perform(_ action: KeyEditRules.Action) {
        switch action {
        case .forgetKey: forgetKey()
        case .forgetSealed: sealed.removeAll()
        case .readAgain: readAgain()
        case let .websites(attempt, _, method, body):
            let gate = startSend(attempt)
            Task { [weak self] in
                guard let operation = FedOperation(rawValue: method), let body = Self.object(body) else {
                    self?.finish(attempt, .notPrepared)
                    return
                }
                self?.dispatch(operation, body: body, attempt: attempt, gate: gate)
            }
        case let .key(attempt, id, method, fields, replaces, aad, material, seal):
            let gate = startSend(attempt)
            Task { [weak self, session, home] in
                let deposit: SealedDeposit?
                switch seal {
                case .theSameBytes:
                    deposit = self?.sealed[id]
                case .anew:
                    guard self?.mayDispatch(attempt) == true else { self?.finish(attempt, .notSent); return }
                    let target = await session.keyEditSeal(memberID: home.memberID)
                    guard self?.mayDispatch(attempt) == true else { self?.finish(attempt, .notSent); return }
                    deposit = target.flatMap { try? self?.input.seal(material, aad: aad, with: $0) }
                    self?.sealed[id] = deposit
                }
                guard let operation = FedOperation(rawValue: method), let deposit,
                      var body = Self.object(fields), let replacement = Self.object(replaces) else {
                    self?.finish(attempt, .notPrepared)
                    return
                }
                body["replaces"] = replacement
                body["enc_b64url"] = Base64URL.encode(deposit.enc)
                body["ciphertext_b64url"] = Base64URL.encode(deposit.ciphertext)
                self?.dispatch(operation, body: body, attempt: attempt, gate: gate)
            }
        }
    }

    private func startSend(_ attempt: UInt64) -> RevocableLease {
        sending?.lease.revoke()
        let gate = RevocableLease()
        sending = (attempt, gate)
        return gate
    }

    private func mayDispatch(_ attempt: UInt64) -> Bool {
        syncAccess()
        return lifetime.isLive && lease?.isLive != false && (try? rules.mayDispatch(attempt)) == true
    }

    private func dispatch(_ operation: FedOperation, body: [String: any Sendable], attempt: UInt64, gate: RevocableLease) {
        Task { [weak self, session, lease] in
            let end = await session.sendKeyEdit(operation, body: body, mayDispatch: { [weak self] in
                self?.mayDispatch(attempt) == true
            }, transportAllowed: { gate.isLive && lease?.isLive != false })
            self?.finish(attempt, end)
        }
    }

    private func finish(_ attempt: UInt64, _ answer: KeyEditRules.Answer) {
        guard lifetime.isLive, sending?.attempt == attempt else { return }
        sending?.lease.revoke()
        sending = nil
        apply(.ended(attempt: attempt, answer: answer))
    }

    private static func object(_ bytes: Data) -> [String: any Sendable]? {
        guard let value = try? JSONSerialization.jsonObject(with: bytes) else { return nil }
        return try? CingulateListReply.sendableJSON(value) as? [String: any Sendable]
    }

    #if DEBUG
    var hasInputForTesting: Bool { !input.isEmpty }
    var hasSealForTesting: Bool { !sealed.isEmpty }
    #endif
}
