import Foundation
import SignedKit
import SubcFed

struct RemoveComputerTarget {
    let id: String
    let name: String
    /// Set when somebody else had added it, as the notice says.
    var notMine: RemovalRules.Words.NotMine?
}

typealias OpenComputerRemoval = (RemoveComputerTarget, @escaping () -> Void) -> Void

/// Runs the work handed out by one rules handle. Only a confirmed result reaches `removed`.
@MainActor
final class RemoveComputerVisit {
    struct Other: Equatable {
        let row: RdvRegistryRow
        let name: String
    }

    struct Work {
        var now: () -> Int64 = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }
        /// Whether the phone has its approval key. It gets one with the first device that it approves.
        var hasKey = true
        var request: (AccountClient.OtherRemovalRequest, String) async -> RemovalRules.Came
        /// Begins the one check of the person in which a phone without a key makes it and then signs.
        var check: (RemoveComputerTarget) -> DeviceApprovalCheck?
        /// `again`: the phone believed that the account knows its key, and the account has just said that it knows none.
        var makeKey: (_ check: DeviceApprovalCheck, _ again: Bool) async -> RemovalRules.Keyed
        var sign: (String, RemoveComputerTarget, DeviceApprovalCheck?) async -> RemovalRules.Signed
        var removed: (RemoveComputerTarget) async -> [RdvRegistryRow]
    }

    struct VaultWork {
        let lists: RemovedComputerKeyLists
        let findHome: (String) async -> SecretCopiesVault.Lookup
        let register: (any ManagementClient) async -> SecretPhoneReadiness
        let isCurrent: () -> Bool
        let isPaired: (String) -> Bool
        var retryPause: () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }
    }

    let target: RemoveComputerTarget
    let losses: [String]
    private let nameForPage: String
    private let work: Work
    private let vault: VaultWork?
    private var rules: RemovalRules?
    private var task: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var namesTask: Task<Void, Never>?
    private var copiesHome: SecretHomeComputer?
    /// The check that made the key. It ends as soon as the page waits for the person again.
    private var check: DeviceApprovalCheck?
    private var believesInItsKey: Bool
    private var closed = false
    private(set) var hasKeptKeyList = false
    private(set) var turn: RemovalRules.Turn
    private(set) var others: [Other] = []
    private(set) var failed = false
    var changed: () -> Void = {}

    var isBusy: Bool { rules != nil && !failed && turn.isBusy }

    #if DEBUG
    var isReadingKeyList: Bool { checkTask != nil || namesTask != nil }
    #endif

    init(target: RemoveComputerTarget, nameForPage: String? = nil, fonsos: [String] = [], losses: [String] = [],
         languages: [String] = Bundle.main.preferredLocalizations, work: Work, vault: VaultWork? = nil) throws {
        let fingerprint = vault == nil ? nil : SecretVaultSession.pairingFingerprint(publicKeyHex: target.id)
        let opened = try RemovalRules(start: .init(device: target.id, hasKey: work.hasKey, now: work.now(),
            words: .init(languages: languages, name: nameForPage ?? target.name, fonsos: fonsos, loses: !losses.isEmpty, notMine: target.notMine),
            fingerprint: fingerprint))
        rules = opened
        turn = opened.firstTurn
        believesInItsKey = work.hasKey
        self.target = target
        self.losses = losses
        self.nameForPage = nameForPage ?? target.name
        self.work = work
        self.vault = vault
    }

    func start() {
        guard !closed else { return }
        run(turn.step)
        startCopiesCheck()
    }

    func press() {
        guard task == nil, !failed, turn.page.button?.works == true else { return }
        advance(.press(now: work.now()))
    }

    @discardableResult
    func close() -> Bool {
        guard !isBusy else { return false }
        closed = true
        endCheck()
        task?.cancel()
        task = nil
        if turn.removed == nil { checkTask?.cancel() }
        releaseRulesIfFinished()
        return true
    }

    private func advance(_ event: RemovalRules.Event) {
        guard let rules else { return }
        let previous = turn.removed
        do { turn = try rules.handle(event) }
        catch {
            failed = true
            changed()
            return
        }
        if previous == nil, turn.removed != nil {
            startCopiesNames()
            // Finish local cleanup even if the person dismisses the result while the list is being read.
            Task { [weak self, work, target] in
                let rows = await work.removed(target)
                self?.showOthers(in: rows)
            }
        }
        changed()
        run(turn.step)
    }

    private func showOthers(in rows: [RdvRegistryRow]) {
        guard !closed, let rules else { return }
        let list = rows.map { RemovalRules.Listed(id: $0.x25519PubkeyHex, platform: $0.platform, serves: $0.servesFed) }
        let ids = (try? rules.othersLeft(list)) ?? []
        let byKey = Dictionary(rows.map { ($0.x25519PubkeyHex, $0) }, uniquingKeysWith: { first, _ in first })
        var known = byKey.mapValues(\.name)
        // The final page still names the removed entry, even when it has already left the list.
        known[target.id] = target.name
        let names = ComputerDisplayNames(names: known, machineIDs: [:])
        others = ids.compactMap { id in byKey[id].map { .init(row: $0, name: names.label(for: id) ?? $0.name) } }
        changed()
    }

    private func endCheck() {
        check?.end()
        check = nil
    }

    private func run(_ step: RemovalRules.Step?) {
        guard let step else { return endCheck() }
        guard task == nil, rules != nil else { return }
        let named = RemoveComputerTarget(id: target.id, name: nameForPage)
        if case .makeKey = step { check = work.check(named) }
        let (check, again) = (check, believesInItsKey)
        task = Task { [weak self, work] in
            let event: RemovalRules.Event
            switch step {
            case let .makeKey(number):
                let keyed = if let check { await work.makeKey(check, again) } else { RemovalRules.Keyed.noPasscode }
                if keyed == .made { self?.believesInItsKey = true }
                event = .keyMade(number: number, keyed: keyed, now: work.now())
            case let .ask(number, body):
                let reply = await work.request(.ask, body)
                event = .came(number: number, came: reply, now: work.now())
            case let .sign(number, challenge):
                let sign = await work.sign(challenge, named, check)
                event = .signed(number: number, signed: sign, now: work.now())
            case let .send(number, body):
                let reply = await work.request(.send, body)
                event = .came(number: number, came: reply, now: work.now())
            }
            guard !Task.isCancelled, let self else { return }
            task = nil
            advance(event)
        }
    }

    private var mayStartCheck: Bool { !closed && !failed && turn.removed == nil && turn.page.button != nil }

    private func startCopiesCheck() {
        guard let vault, let arguments = turn.copiesCheck, checkTask == nil, mayStartCheck else { return }
        checkTask = Task { [self] in
            defer { checkTask = nil; releaseRulesIfFinished() }
            while mayStartCheck, vault.isCurrent(), !Task.isCancelled {
                if copiesHome == nil {
                    switch await vault.findHome(target.id) {
                    case let .home(home): copiesHome = home
                    case .stop: return
                    case .retry: break
                    }
                }
                if let home = copiesHome {
                    let answer = await SecretCopiesVault.ask(.check, arguments: arguments, on: home, register: vault.register) {
                        mayStartCheck && vault.isCurrent() && home.key != target.id && vault.isPaired(home.key)
                    }
                    switch answer {
                    case let .result(result):
                        guard !Task.isCancelled, vault.isCurrent(),
                              let next = try? rules?.handle(.copiesChecked(result: result)) else { return }
                        turn = next
                        startCopiesNames()
                        return
                    case .stop: return
                    case .retry: break
                    }
                }
                guard mayStartCheck else { return }
                do { try await vault.retryPause() } catch { return }
            }
        }
    }

    private func startCopiesNames() {
        guard let vault, let home = copiesHome, let arguments = turn.copiesNames, namesTask == nil else { return }
        // The confirmation belongs to the account, not to the sheet. Keep this read alive even if the sheet closes. After an hour the vault
        // has forgotten what the computer had.
        let end = work.now() + 3_600_000
        namesTask = Task { [self] in
            defer { namesTask = nil; releaseRulesIfFinished() }
            while vault.isCurrent(), !Task.isCancelled, work.now() < end {
                let answer = await SecretCopiesVault.ask(.names, arguments: arguments, on: home, register: vault.register) {
                    vault.isCurrent() && home.key != target.id && vault.isPaired(home.key)
                }
                switch answer {
                case let .result(result):
                    guard vault.isCurrent(), let rules else { return }
                    do {
                        let kept = try vault.lists.kept(target.id)
                        let next = try rules.handle(.copiesNamed(result: result, kept: kept))
                        if let list = next.keyList {
                            try vault.lists.save(list, for: target.id)
                            hasKeptKeyList = true
                            turn = next
                            if !closed { changed() }
                        }
                    } catch {
                        // The unnamed warning stays available if the reply or the local file can't be read or saved.
                    }
                    return
                case .stop: return
                case .retry:
                    do { try await vault.retryPause() } catch { return }
                }
            }
        }
    }

    private func releaseRulesIfFinished() {
        if closed, checkTask == nil, namesTask == nil { rules = nil }
    }
}

@MainActor
enum RemoveComputerOffer {
    static func allowed(in environment: AppEnvironment, client: AccountClient = AccountClient()) -> Bool {
        guard environment.pages.account, let scope = client.removalScope else { return false }
        return client.removalOfferStores.accountRemovalOffers.offered(
            in: scope, canApprove: !environment.deviceApprovals.accountHoldsAnotherKey, isDemo: false)
    }

    static func word(_ offer: RemovalRules.Offer, languages: [String] = Bundle.main.preferredLocalizations) -> PermissionText? {
        guard let sentence = try? RemovalRules.offer(offer, languages: languages) else { return nil }
        return PermissionSays(now: Date())(sentence)
    }
}
