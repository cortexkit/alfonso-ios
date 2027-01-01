import CryptoKit
import Foundation
import Observation
import SignedKit
import SubcFed
import UIKit

/// Keeps each new computer that this phone is adding until it's over, also when its page is closed or the app was ended in between. And it
/// has the notices about those that other devices added, because both can still be taken back from the bell.
@MainActor @Observable
final class AddComputers {
    struct Running: Identifiable {
        let id = UUID()
        let driver: AddComputerDriver
    }

    /// What the bell shows of one new computer: the words of its page, without opening it.
    struct Card: Equatable, Identifiable {
        /// The request by which it was added.
        let id: String
        let page: AddPage.Page
        /// Another device added it.
        let isNotice: Bool
        /// Nothing goes on any more, so the card stands only until somebody has read it.
        let canBePutAway: Bool
    }

    /// What this phone asks and does about computers that it has taken in and that haven't joined the account yet.
    struct Following {
        /// The state of each of the account's requests of the last week. Nil without an answer.
        var states: @MainActor () async -> [String: String]?
        /// Whether the account's signed list has this computer. Nil when it can't be read.
        var isMember: @MainActor (AddComputerRecord) async -> Bool?
        /// Whether it's gone from this phone's list now.
        var takeOut: @MainActor (_ computer: String) async -> Bool
        /// Between two looks while the app is open. A notice can get lost, and for a request that expires there is none.
        var pause: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(300), clock: .continuous) }
    }

    private(set) var running: [Running] = []
    @ObservationIgnored let store: AddComputerStore
    /// The first-run pages wait for a computer to stand in the phone's list.
    @ObservationIgnored var takenIn: (_ name: String) async -> Void = { _ in }
    /// Shows the page of one that the person wanted to take back, because that still needs their check. It can be called while the app isn't
    /// in front.
    @ObservationIgnored var bringBack: (AddComputerDriver) -> Void = { _ in }
    /// The app's own ways to its computers, for a page that has none itself. The first computer's page opens over the pairing pages, and those are
    /// gone by the time that the person wants to see the computer.
    @ObservationIgnored var openComputers: () -> Void = {}
    @ObservationIgnored var openComputer: (_ key: String) -> Void = { _ in }
    /// Opens the page that removes a computer from the account. False when something else stands there or the app isn't in front.
    @ObservationIgnored var openRemoval: (RemoveComputerTarget) -> Bool = { _ in false }
    @ObservationIgnored private var toRemove: RemoveComputerTarget?
    /// Once each time that the app comes to the front: a page that the person has closed again must not keep coming back.
    @ObservationIgnored private var hasBroughtBack = false
    @ObservationIgnored private let account: () -> String?
    /// Nil when this phone can't sign or doesn't know its account's key.
    @ObservationIgnored private let session: (AddComputerRecord?, AddedComputer?) async -> (any AddComputerHands)?
    @ObservationIgnored private let notices: AddedComputers?
    @ObservationIgnored private let following: Following
    @ObservationIgnored private let time: AddComputerDriver.Time
    @ObservationIgnored private let languages: [String]
    @ObservationIgnored private var isResuming = false
    @ObservationIgnored private var look: Task<Void, Never>?
    @ObservationIgnored private var nextLook: Task<Void, Never>?
    /// Something may have changed since the running look began.
    @ObservationIgnored private var hasToLook = false
    /// How many accounts this phone has left. A page that was being opened in one of them doesn't appear any more.
    @ObservationIgnored private var accountsLeft = 0
    /// How often the app has gone into the background.
    @ObservationIgnored private(set) var timesAway = 0
    @ObservationIgnored private var pages: [AddedComputer: AddPage.Page] = [:]

    init(store: AddComputerStore, account: @escaping () -> String?, notices: AddedComputers? = nil, following: Following,
         time: AddComputerDriver.Time = .init(), languages: [String] = Bundle.main.preferredLocalizations,
         session: @escaping (AddComputerRecord?, AddedComputer?) async -> (any AddComputerHands)?) {
        (self.store, self.account, self.notices, self.following, self.session) = (store, account, notices, following, session)
        (self.time, self.languages) = (time, languages)
    }

    private static var isTablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// A new page, or nil if nothing can be added now.
    func begin(camera: Bool = UIImagePickerController.isSourceTypeAvailable(.camera)) async -> AddComputerDriver? {
        guard let hands = await hands(nil, nil) else { return nil }
        return keep(.fresh, hands, camera: camera)
    }

    private func hands(_ record: AddComputerRecord?, _ notice: AddedComputer?) async -> (any AddComputerHands)? {
        let before = accountsLeft, hands = await session(record, notice)
        return accountsLeft == before ? hands : nil
    }

    /// Goes on with what a restart interrupted. It can be called at any time: before the phone's first unlock the files can't be opened yet.
    func resume() async {
        guard !isResuming, account() != nil else { return }
        isResuming = true
        defer { isResuming = false }
        for record in store.load() {
            // The phone can leave the account while one of them is being opened.
            guard let account = account() else { return }
            // One of an earlier account can't be brought to its end any more.
            guard record.account == account else {
                store.remove(record.request)
                continue
            }
            guard let text = record.text, !isRunning(record.request) else { continue }
            guard let hands = await hands(record, nil), !isRunning(record.request) else { continue }
            keep(.kept(text: text), hands)?.hear(.woke)
        }
        await followUp()
        for record in store.load() where record.isWantedBack && record.text == nil && record.account == self.account() && !isRunning(record.request) {
            await page(for: Self.notice(record))?.goesOn(with: .notMe)
        }
        for added in notices?.all ?? [] where added.isWantedBack && !isRunning(added.id) { await page(for: added)?.goesOn(with: .notMe) }
    }

    func wentAway() { timesAway += 1 }

    /// The app is in front again.
    func cameToFront() async {
        hasBroughtBack = false
        await resume()
        offerRemoval()
        if let waiting = running.first(where: { !$0.driver.hasPage && $0.driver.waitsForThePerson }) { bring(waiting.driver) }
    }

    private func offerRemoval() { if let toRemove, openRemoval(toRemove) { self.toRemove = nil } }

    private func bring(_ driver: AddComputerDriver) {
        guard !hasBroughtBack else { return }
        bringBack(driver)
        hasBroughtBack = driver.hasPage
    }

    private func isRunning(_ request: String) -> Bool { running.contains { $0.driver.request == request } }

    // MARK: Until it has joined

    /// A computer in the same network stands in this phone's list right after the yes, but it joins the account only when somebody presses
    /// “Continue” on it. Until then each of the person's devices can take it back, and after a day the account does. This phone has to let go of
    /// it then, too. It may have connected by now: that proves nothing.
    func followUp() async {
        hasToLook = true
        if let look { return await look.value }
        let new = Task {
            while hasToLook {
                hasToLook = false
                await lookAfterThem()
            }
            look = nil
        }
        look = new
        await new.value
    }

    private func lookAfterThem() async {
        nextLook?.cancel()
        let open = unfinished(), hasNotices = notices?.all.isEmpty == false
        let states = hasNotices || open.contains { $0.approval != nil } ? await following.states() : nil
        if let states { notices?.correct(by: states) }
        for record in open {
            let (what, isMember) = await afterwards(record, states)
            // Meanwhile the phone can have left the account, or the same computer was paired anew.
            guard what != .keepLooking, let now = unfinished().first(where: { $0.request == record.request }) else { continue }
            // The earlier entry of the same computer has done its duty once the new one is a member.
            let goes = what == .takeOut ? now.computer : isMember ? now.replaces : nil
            if let goes, await !following.takeOut(goes) { continue }
            store.remove(record.request)
        }
        guard !unfinished().isEmpty else { return }
        nextLook = Task { [weak self, following] in
            guard (try? await following.pause()) != nil else { return }
            await self?.followUp()
        }
    }

    /// Those that this phone has taken in and for which the rules have nothing left to do.
    private func unfinished() -> [AddComputerRecord] {
        let account = account()
        return store.load().filter { $0.text == nil && $0.account == account }
    }

    private func afterwards(_ record: AddComputerRecord, _ states: [String: String]?) async -> (AddPage.Afterwards, isMember: Bool) {
        // One that was in the account before has no row in the list of requests, and nothing but its membership speaks for it.
        guard record.approval != nil else {
            return switch await following.isMember(record) {
            case true?: (.letGo, true)
            case false?: (record.wasPaired ? .letGo : .takeOut, false)
            case nil: (.keepLooking, false)
            }
        }
        guard let states else { return (.keepLooking, false) }
        let now = Int64(time.now().timeIntervalSince1970 * 1_000), ago = UInt64(max(now - (record.takenInAtMs ?? now), 0))
        var state = states[record.request]
        if state == nil, ago >= 86_400_000 {
            // The account lists a request for a week only. After a day it can't be open any more, so its membership says how it ended.
            guard let isMember = await following.isMember(record) else { return (.keepLooking, false) }
            state = isMember ? "joined" : "expired"
        }
        // This phone had it before, and that nobody has pressed “Continue” there takes nothing from that.
        if state == "expired", record.wasPaired { return (.letGo, false) }
        return ((try? AddPage.afterwards(.row(state: state), takenInMsAgo: ago)) ?? .keepLooking, state == "joined")
    }

    /// Whether the computer can still be taken back, as far as this phone knows, because it added it and it hasn't joined the account yet.
    func isOpen(_ computer: String) -> Bool { openRecord(of: computer) != nil }

    private func openRecord(of computer: String) -> AddComputerRecord? {
        let account = account()
        return store.load().first { $0.computer == computer && $0.approval != nil && $0.isTakenIn && $0.account == account }
    }

    // MARK: The bell

    /// The newest first. One whose page is open doesn't need a card.
    var cards: [Card] {
        let own = running.filter { !$0.driver.hasPage && $0.driver.isShown }.compactMap { one in
            one.driver.request.map { Card(id: $0, page: one.driver.page, isNotice: false, canBePutAway: one.driver.isOver) }
        }
        let others = (notices?.all ?? []).filter { added in !running.contains { $0.driver.request == added.id } }.compactMap { added in
            page(of: added).map { Card(id: added.id, page: $0, isNotice: true, canBePutAway: true) }
        }
        return own.reversed() + others
    }

    private func page(of added: AddedComputer) -> AddPage.Page? {
        if let page = pages[added] { return page }
        let page = try? AddPage(Self.what(added), languages: languages, tablet: Self.isTablet, camera: false, now: Date()).first.page
        pages[added] = page
        return page
    }

    private static func what(_ added: AddedComputer) -> AddPage.What {
        .added(request: added.id, name: added.name, by: added.allowedOn.isEmpty ? nil : added.allowedOn, worksAt: nil)
    }

    func putAway(_ card: Card) {
        if card.isNotice { notices?.putAway(card.id) } else { running.removeAll { $0.driver.request == card.id && $0.driver.isOver } }
    }

    /// The page of a card. Nil when it's gone by now.
    func open(_ card: Card.ID) async -> AddComputerDriver? {
        if let own = running.first(where: { $0.driver.request == card }) { return own.driver }
        guard let added = notices?.all.first(where: { $0.id == card }) else { return nil }
        return await page(for: added)
    }

    /// The page that takes back a computer of this phone's own list, which hasn't joined yet. Nil if it has by now, or if that isn't possible at
    /// the moment.
    func open(takingBack computer: String) async -> AddComputerDriver? {
        await resume()
        guard let record = openRecord(of: computer) else { return nil }
        if let own = running.first(where: { $0.driver.request == record.request }) { return own.driver }
        return await page(for: Self.notice(record))
    }

    private static func notice(_ record: AddComputerRecord) -> AddedComputer {
        AddedComputer(id: record.request, account: record.account, device: record.computer, name: record.name, allowedOn: "")
    }

    private func page(for added: AddedComputer) async -> AddComputerDriver? {
        guard let hands = await hands(nil, added), !isRunning(added.id) else { return running.first { $0.driver.request == added.id }?.driver }
        return keep(Self.what(added), hands, hasPage: false)
    }

    @discardableResult
    private func keep(_ what: AddPage.What, _ hands: any AddComputerHands, camera: Bool = false, hasPage: Bool = true) -> AddComputerDriver? {
        guard let driver = try? AddComputerDriver(what, hands: hands, camera: camera, tablet: Self.isTablet, hasPage: hasPage, languages: languages,
                                                  time: time)
        else { return nil }
        running.append(Running(driver: driver))
        driver.onEnd = { [weak self, weak driver] in self?.running.removeAll { $0.driver === driver } }
        driver.onPersonNeeded = { [weak self, weak driver] in if let driver { self?.bring(driver) } }
        driver.onToFollow = { [weak self] in Task { await self?.followUp() } }
        driver.onToRemove = { [weak self] in
            self?.toRemove = $0
            self?.offerRemoval()
        }
        return driver
    }

    // MARK: News

    func networkCameBack() {
        for one in running { one.driver.hear(.online) }
        Task { await followUp() }
    }

    func computersChanged() { for one in running { one.driver.computersChanged() } }

    /// Another device has taken the approval back.
    func removedElsewhere(_ request: String) {
        for one in running { one.driver.hear(.removedElsewhere(request: request)) }
        Task { await followUp() }
    }

    func forget() {
        accountsLeft += 1
        nextLook?.cancel()
        running.forEach { $0.driver.stop() }
        running = []
        store.forget()
    }
}

extension AddComputerSession {
    /// The live parts: the account's key as this phone has pinned it, this phone's keys, and the computers that it has.
    static func live(_ environment: AppEnvironment, record: AddComputerRecord?, notice: AddedComputer? = nil) async -> AddComputerSession? {
        let client = AccountClient(), stores = AppStores.current, pins = FedSettings.load()
        guard let scope = client.removalScope,
              let x25519 = try? await DeviceKeys.x25519PrivateKey(in: stores.keychain),
              let ed25519 = try? await DeviceKeys.ed25519PrivateKey(in: stores.keychain) else { return nil }
        let keyID = pins.accountKeyId.trimmingCharacters(in: .whitespaces), publicKey = pins.accountSigningPubkeyHex.trimmingCharacters(in: .whitespaces).lowercased()
        guard !keyID.isEmpty, HexEncoding.decode(publicKey)?.count == 32 else { return nil }
        let phone = Phone(
            account: .init(id: scope.account, keyID: keyID, publicKey: publicKey),
            device: .init(deviceKey: HexEncoding.encode(x25519.publicKey.rawRepresentation), ed25519: HexEncoding.encode(ed25519.publicKey.rawRepresentation),
                          name: UIDevice.current.name))
        let approvals = environment.deviceApprovals, keys = ConfigConsentKeyStore.using(ConfigConsentKeychain(calls: stores.keychain.calls))
        let parts = Parts(
            phone: phone,
            signing: .live(approvals, computersKey: { (try? keys.load()) as? any ContextualApprovalSigner }),
            accountKey: { (approvals.hasActionKey, approvals.accountHoldsAnotherKey) },
            peers: {
                let key = (try? keys.load()).flatMap { $0 }.flatMap { try? $0.publicKeyX963() }
                return AddComputerPeers.list(PairedComputerList.load(), keyFingerprint: key.map { ConfigConsentKeyStore.fingerprint(publicKey: $0) })
            },
            isInAccount: { [weak environment] enrollment, device in
                await environment?.accountRows().map { $0.have(enrollment, device) }
            },
            isOnNow: { [weak environment] in environment?.answersNow($0) ?? false },
            isReady: { [weak environment] in
                guard let client = environment?.client(of: $0) else { return nil }
                return await AddComputerOthers.isReady(client)
            },
            tell: { [weak environment] in
                guard let client = environment?.client(of: $0) else { return nil }
                return await AddComputerOthers.tell(client, $1)
            },
            connected: { [weak environment] in
                guard let client = environment?.client(of: $0) else { return false }
                return await AddComputerOthers.connected(client)
            },
            isInFront: { UIApplication.shared.applicationState == .active },
            timesAway: { [weak environment] in environment?.addComputers.timesAway ?? 0 },
            prover: { PhoneAppAttestProvider(computerKey: $0) },
            takeIn: { [weak environment] computer, machineID in
                guard let environment else { return false }
                // It can be there already, and then nothing that is known of it may be lost.
                guard !PairedComputerList.load().contains(where: { $0.id == computer.id }) else { return true }
                guard environment.savePairingGrant(computer, accountID: scope.account),
                      PairedComputerList.load().contains(where: { $0.id == computer.id }) else { return false }
                ComputersAwaitingContinue.add(computer.id)
                // Its alerts name it by this id, and they can come before the first connection.
                ComputerMachineIDs.record(machineID, forComputer: computer.id)
                await environment.addComputers.takenIn(computer.name)
                return true
            },
            takeOut: { [weak environment] in await environment?.letGo(of: $0) ?? false },
            putAway: { stores.addedComputers.putAway($0) },
            setWanted: { stores.addedComputers.setWanted($0, $1) },
            reasons: (String(localized: .Pairing.addComputerReason), String(localized: .Pairing.takeComputerBackReason)))
        return AddComputerSession(calls: AddComputerAccount(client: client, scope: scope), store: AddComputerStore(folder: stores.places.addingComputers),
                                  parts: parts, record: record, notice: notice)
    }
}

extension AppEnvironment {
    /// The account's signed list of devices. Nil when it can't be read.
    func accountRows() async -> [RdvRegistryRow]? {
        try? await FedManagementClient.accountDevices(account: FedSettings.load(), link: linkForPairing())
    }

    /// A new computer that was taken back, or an entry that a new one has replaced. What the phone has read from it can stay. False if it's still
    /// in the phone's list, or if that can't be read.
    fileprivate func letGo(of computer: String) async -> Bool {
        guard let saved = PairedComputerList.savedComputerIDs() else { return false }
        guard saved.contains(computer) else {
            if let key = HexEncoding.decode(computer) { try? PhoneAppAttestKeys.current.delete(computerKey: key) }
            return true
        }
        return await !removePairedComputer(key: computer, clearsCopies: false).contains { $0.id == computer }
    }

    func makeAddComputers() -> AddComputers {
        let made = AddComputers(
            store: AddComputerStore(folder: AppStores.current.places.addingComputers), account: { AccountClient().removalScope?.account },
            notices: AppStores.current.addedComputers,
            following: .init(states: {
                let client = AccountClient()
                guard let scope = client.removalScope,
                      case let .done(adds) = await AddComputerAccount(client: client, scope: scope).send(DeviceAdds.list()) else { return nil }
                return Dictionary(adds.map { ($0.requestID.rawValue, $0.state) }) { newest, _ in newest }
            }, isMember: { [weak self] record in await self?.accountRows().map { $0.have(record.enrollment, record.keys) } },
            takeOut: { [weak self] in await self?.letGo(of: $0) ?? false }),
            session: { [weak self] record, notice in
                guard let self else { return nil }
                return await AddComputerSession.live(self, record: record, notice: notice)
            })
        AppStores.current.addedComputers.takenBack = { [weak made] in made?.removedElsewhere($0) }
        return made
    }
}

private extension [RdvRegistryRow] {
    func have(_ enrollment: String, _ device: AddComputerMember) -> Bool {
        contains {
            $0.enrollmentID == enrollment && $0.x25519PubkeyHex.lowercased() == device.deviceKey && $0.ed25519PubkeyHex.lowercased() == device.ed25519
        }
    }
}
