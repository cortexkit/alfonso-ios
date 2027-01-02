import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

/// What happens to a new computer after its page is closed: in the bell, at the next start, and until it has joined the account.
@MainActor @Suite(.serialized) struct AddComputersTests {
    private typealias Service = AddComputerService
    private static let newKey = Service.keys["agreement"]!, oldKey = String(repeating: "6", count: 64)

    @MainActor private final class Account {
        var states: [String: String]? = [:], joined: Bool? = false, canTakeOut = true
        private(set) var asked = 0, takenOut: [String] = []
        /// Happens after the account has answered and before the phone has the answer.
        var onTheWay: () async -> Void = {}
        func read() async -> [String: String]? {
            asked += 1
            let states = states
            await onTheWay()
            return states
        }
        func takeOut(_ key: String) -> Bool {
            takenOut.append(key)
            return canTakeOut
        }
    }

    private func additions(_ rig: AddComputerRig, _ account: Account = Account(), notices: AddedComputers? = nil,
                           whileOpening: @escaping () async -> Void = {}) -> AddComputers {
        AddComputers(store: rig.store, account: { Service.account }, notices: notices,
                     following: .init(states: { await account.read() }, isMember: { _ in account.joined }, takeOut: { account.takeOut($0) }),
                     time: rig.time, languages: ["en"], session: {
                         await whileOpening()
                         return rig.session($0, $1)
                     })
    }

    /// Adds the computer and closes the page. In the same network nothing is left to do then.
    private func added(_ additions: AddComputers, _ rig: AddComputerRig) async throws -> AddComputerDriver {
        let driver = try #require(await additions.begin(camera: false))
        try await rig.asked(driver)
        driver.press(driver.page.main)
        if driver.page.ground == .warning { driver.press(driver.page.main) }
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" && rig.service.asked.contains("statement") })
        await driver.settleOwn()
        driver.hear(.closed)
        return driver
    }

    /// The new computer joins only when somebody presses “Continue” there. Until then another device can take it back, and then this phone must
    /// not stay paired with it.
    @Test func aComputerThatIsTakenBackElsewhereLeavesThePhoneToo() async throws {
        for end in ["cancelled", "expired"] {
            let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
            _ = try await added(additions, rig)
            #expect(additions.running.isEmpty && additions.cards.isEmpty)
            #expect(additions.isOpen(Self.newKey))

            // Also when the account has no row for it: one that can't be read is left out.
            for states in [[Service.request: "ready"], nil, [:]] as [[String: String]?] {
                account.states = states
                await additions.followUp()
                #expect(account.takenOut.isEmpty && additions.isOpen(Self.newKey), "nothing is known yet: \(String(describing: states))")
            }
            account.states = [Service.request: end]
            additions.removedElsewhere(Service.request)
            try #require(await WatchTestSupport.eventually { rig.store.load().isEmpty })
            #expect(account.takenOut == [Self.newKey], "\(end)")
        }
    }

    @Test func aComputerThatHasJoinedStaysAndItsEarlierEntryGoes() async throws {
        for isListed in [true, false] {
            let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
            let machine = String(repeating: "7", count: 32)
            rig.peers.append(AddComputerPeer(id: Self.oldKey, name: "Juniper studio", statement: .init(machineID: machine, pairingID: "pair:2")))
            ComputerMachineIDs.record(machine, forComputer: Self.oldKey)
            _ = try await added(additions, rig)
            #expect(rig.exchange.decisions.last?.replaces == Self.oldKey && rig.exchange.decisions.last?.computers.count == 1)
            #expect(rig.takenOut.isEmpty && account.takenOut.isEmpty, "the earlier entry stays until the new one is really there")
            // After a week the account doesn't list the request any more, but its list of devices has the computer.
            (account.states, account.joined) = (isListed ? [Service.request: "joined"] : [:], true)
            if !isListed { rig.store.edit(Service.request) { $0.takenInAtMs = Service.now - 8 * 86_400_000 } }
            await additions.followUp()
            #expect(account.takenOut == [Self.oldKey] && rig.store.load().isEmpty)
            let asked = account.asked
            await additions.followUp()
            #expect(account.asked == asked, "nothing is left to ask about")
        }
    }

    /// News can come while the phone still waits for an older answer.
    @Test func whatComesDuringALookIsNotMissed() async throws {
        let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
        _ = try await added(additions, rig)
        account.states = [Service.request: "ready"]
        account.onTheWay = {
            account.onTheWay = {}
            account.states = [Service.request: "cancelled"]
            additions.removedElsewhere(Service.request)
            await WatchTestSupport.settle()
        }
        await additions.followUp()
        try #require(await WatchTestSupport.eventually { account.takenOut == [Self.newKey] })
        #expect(rig.store.load().isEmpty)
    }

    @Test func aComputerThatCantBeTakenOutIsTriedAgain() async throws {
        let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
        _ = try await added(additions, rig)
        (account.states, account.canTakeOut) = ([Service.request: "cancelled"], false)
        await additions.followUp()
        #expect(account.takenOut == [Self.newKey] && rig.store.load().count == 1)
        account.canTakeOut = true
        await additions.followUp()
        #expect(account.takenOut == [Self.newKey, Self.newKey] && rig.store.load().isEmpty)
    }

    /// The account lists a request for a week, and a phone can be off for longer.
    @Test func afterAWeekOnlyTheMembershipCounts() async throws {
        let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
        _ = try await added(additions, rig)
        rig.store.edit(Service.request) { $0.takenInAtMs = Service.now - 8 * 86_400_000 }
        (account.states, account.joined) = ([:], nil)
        await additions.followUp()
        #expect(account.takenOut.isEmpty && additions.isOpen(Self.newKey))
        account.joined = false
        await additions.followUp()
        #expect(account.takenOut == [Self.newKey] && rig.store.load().isEmpty)
    }

    /// What becomes of an older request can't touch a pairing that was made after it, or one from before it.
    @Test func aPairingThatTheRequestDidntMakeStays() async throws {
        let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
        account.states = [Service.request: "ready"]
        _ = try await added(additions, rig)
        rig.store.isPairedAnew(Self.newKey, by: nil)
        account.states = [Service.request: "cancelled"]
        await additions.followUp()
        #expect(account.takenOut.isEmpty && rig.store.load().isEmpty)

        let second = AddComputerRig(), before = Account(), again = self.additions(second, before)
        second.peers.append(AddComputerPeer(id: Self.newKey, name: "Juniper studio", statement: nil))
        before.states = [Service.request: "ready"]
        _ = try await added(again, second)
        before.states = [Service.request: "expired"]
        await again.followUp()
        #expect(before.takenOut.isEmpty && second.store.load().isEmpty, "nobody has pressed “Continue” there, and the phone had it before")
    }

    /// Its page takes back a computer that hasn't joined yet, and that has to go on after the app was ended.
    @Test func aRemovalFromTheComputersPageSurvivesARestart() async throws {
        let rig = AddComputerRig(), account = Account(), additions = additions(rig, account)
        account.states = [Service.request: "ready"]
        _ = try await added(additions, rig)
        rig.service.isNeverReached(with: "list")
        let driver = try #require(await additions.open(takingBack: Self.newKey))
        driver.opens()
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { rig.store.load().first?.isWantedBack == true })
        driver.hear(.closed)
        #expect(rig.look.looks == 1)

        let later = AddComputerRig(sharing: rig), next = self.additions(later, account)
        later.isInFront = false
        await next.resume()
        try #require(await WatchTestSupport.eventually { next.running.first?.driver.waitsForThePerson == true })
        #expect(later.look.looks == 0 && next.cards.first?.buttons.first?.press == .notMe)
        later.isInFront = true
        next.bringBack = { $0.opens() }
        await next.cameToFront()
        try #require(await WatchTestSupport.eventually { later.takenOut == [Self.newKey] })
        try #require(await WatchTestSupport.eventually { later.store.load().isEmpty })
        #expect(later.look.looks == 1)
    }

    private func notices(_ rig: AddComputerRig, _ added: [AddedComputer]) throws -> AddedComputers {
        try JSONEncoder().encode(added).write(to: Self.file(rig))
        return AddedComputers(file: Self.file(rig), account: { Service.account })
    }

    /// Beside the folder of the additions, which has nothing else in it.
    private static func file(_ rig: AddComputerRig) -> URL {
        rig.folder.deletingLastPathComponent().appending(path: rig.folder.lastPathComponent + ".notices", directoryHint: .notDirectory)
    }

    private static let notice = AddedComputer(id: Service.request, account: Service.account, device: newKey, name: "Test Mac", allowedOn: "Juniper’s iPad")

    /// The press is kept until somebody has said what came of it. If the computer has joined meanwhile, only the account can remove it.
    @Test func thePressOnANoticeSurvivesARestart() async throws {
        let rig = AddComputerRig(), notices = try notices(rig, [Self.notice])
        rig.notices = notices
        rig.service.isNeverReached(with: "list")
        let first = additions(rig, notices: notices), card = try #require(first.cards.first)
        await first.press(try #require(card.buttons.first), on: card, openComputers: {}) {
            $0.opens()
            return true
        }
        try #require(await WatchTestSupport.eventually { notices.all.first?.isWantedBack == true })
        #expect(rig.look.looks == 0)

        let later = AddComputerRig(sharing: rig)
        let kept = AddedComputers(file: Self.file(rig), account: { Service.account })
        later.notices = kept
        later.service.setAddState("joined")
        let next = additions(later, notices: kept)
        var offered: [RemoveComputerTarget] = [], isFree = false
        next.openRemoval = {
            if isFree { offered.append($0) }
            return isFree
        }
        await next.resume()
        try #require(await WatchTestSupport.eventually { later.service.asked.contains("list") && kept.all.first?.isWantedBack == false })
        await WatchTestSupport.settle()
        #expect(offered.isEmpty && later.look.looks == 0)
        isFree = true
        await next.cameToFront()
        #expect(offered.map(\.id) == [Self.newKey])
        // The page doesn't speak of a computer that somebody has lost.
        #expect(offered.first?.notMine == .init(by: "Juniper’s iPad"))
        let visit = try RemovalRules(start: .init(device: Self.newKey, now: 0, words: .init(languages: ["en"], name: "Test Mac", fonsos: [], loses: false,
                                                                                         notMine: offered.first?.notMine)))
        #expect(visit.firstTurn.page.text?.plain == "It was added to your account, allowed on Juniper’s iPad.")
        await next.cameToFront()
        #expect(offered.count == 1)
    }

    /// The account sends no notice when nobody has pressed “Continue” for a day, so its list has to say it.
    @Test func aNoticeGoesWhenItsRequestIsOver() async throws {
        for (state, stays) in [("ready", true), ("joined", true), (nil, true), ("expired", false), ("cancelled", false)] as [(String?, Bool)] {
            let rig = AddComputerRig(), account = Account(), notices = try notices(rig, [Self.notice]), additions = additions(rig, account, notices: notices)
            account.states = state.map { [Service.request: $0] } ?? [:]
            await additions.followUp()
            #expect(!additions.cards.isEmpty == stays && account.takenOut.isEmpty, "\(state ?? "not listed")")
        }
    }

    /// A button can be pressed after its page has changed.
    @Test func aPressOnAnOldCardOnlyOpensThePage() async throws {
        let rig = AddComputerRig(), additions = additions(rig)
        rig.service.isElsewhere("Frankfurt am Main", "DE")
        rig.service.setAddState("waiting")
        let driver = try #require(await additions.begin(camera: false))
        try await rig.asked(driver)
        let old = try #require(driver.page.main)
        driver.press(old)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" })
        driver.hear(.closed)
        let asked = rig.service.asked.count
        var opened = 0
        await additions.press(old, on: try #require(additions.cards.first), openComputers: {}) {
            $0.opens()
            opened += 1
            return true
        }
        await WatchTestSupport.settle()
        #expect(opened == 1 && rig.service.asked.count == asked && rig.look.looks == 1)
    }

    /// A computer from another network can be taken back for ten minutes, also after its page is closed.
    @Test func theBellLeadsBackToAnAdditionThatCanStillBeTakenBack() async throws {
        let rig = AddComputerRig(), additions = additions(rig)
        rig.service.isElsewhere("Frankfurt am Main", "DE")
        rig.service.setAddState("waiting")
        let driver = try await added(additions, rig)
        let card = try #require(additions.cards.first)
        #expect(additions.cards.count == 1 && card.id == Service.request && card.page.title.plain == "“Juniper studio” is added")
        #expect(card.buttons.map(\.label.plain) == ["Remove"] && !card.canBePutAway)
        #expect(rig.takenIn.isEmpty)

        // The page of the bell's card is the one from before.
        var opened: [AddComputerDriver] = []
        rig.service.answer("list", with: .notSent)
        await additions.press(try #require(card.buttons.first), on: card, openComputers: {}) {
            $0.opens()
            opened.append($0)
            return true
        }
        #expect(opened.count == 1 && opened.first === driver && additions.cards.isEmpty)
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("list") })
        #expect(rig.look.looks == 1, "without the account nobody is asked to confirm anything")
        // The failed answer can still be on its way. Then the next try waits for a second of a clock that stands still here.
        try #require(await WatchTestSupport.eventually {
            driver.hear(.online)
            return driver.title == "“Juniper studio” was removed"
        })
        await driver.settleOwn()
        #expect(rig.takenOut == [Self.newKey] && rig.look.looks == 2 && rig.store.load().isEmpty)
    }

    /// The first computer is added over the pairing pages. Those know no way to it and are gone once it's there.
    @Test func thePageOfTheFirstComputerLeadsToItThroughTheApp() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let rig = AddComputerRig(), window = UIWindow(windowScene: scene), under = UIViewController()
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore())
        var opened: [String] = []
        environment.addComputers.openComputer = { opened.append($0) }
        window.rootViewController = under
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let driver = try await rig.asked(rig.driver())
        AddComputerOpening(environment: environment, olderScanner: { _ in }).present(driver, over: under)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { driver.title == "“Juniper studio” is added" })
        await driver.settleOwn()
        driver.press(driver.page.second)
        try #require(await WatchTestSupport.eventually { !opened.isEmpty })
        #expect(opened == [Self.newKey] && under.presentedViewController == nil)
    }

    /// Taking back needs the person's check, and that may only come up where somebody has the page in front of them.
    @Test func aRemovalWaitsForThePersonAndIsNeverForgotten() async throws {
        let rig = AddComputerRig(), additions = additions(rig)
        rig.service.isElsewhere("Frankfurt am Main", "DE")
        rig.service.setAddState("waiting")
        let driver = try await added(additions, rig)
        driver.opens()
        rig.isInFront = false
        driver.press(driver.page.second)
        try #require(await WatchTestSupport.eventually { driver.waitsForThePerson })
        driver.hear(.closed)
        #expect(rig.look.looks == 1 && additions.cards.count == 1)
        let record = try #require(rig.store.load().first)
        #expect(record.text != nil)

        // After a restart nobody stands before the phone either.
        let next = self.additions(rig)
        await next.resume()
        try #require(await WatchTestSupport.eventually { next.running.first?.driver.waitsForThePerson == true })
        #expect(rig.look.looks == 1 && rig.store.load().count == 1 && next.cards.count == 1)
        await next.resume()
        #expect(next.running.count == 1, "one that goes on isn't begun twice")

        // The app comes to the front, and the account answers only after that.
        rig.isInFront = true
        var back: [AddComputerDriver] = []
        next.bringBack = {
            back.append($0)
            $0.opens()
        }
        await next.cameToFront()
        try #require(back.count == 1)
        try #require(await WatchTestSupport.eventually { back.first?.title == "“Juniper studio” was removed" })
        await back.first?.settleOwn()
        #expect(rig.look.looks == 2 && rig.takenOut == [Self.newKey])
    }

    @Test func aNoticeStandsInTheBellUntilItIsPutAwayOrTakenBack() async throws {
        let rig = AddComputerRig(), file = rig.folder.appending(path: "notices.json")
        let added = AddedComputer(id: Service.request, account: Service.account, device: Self.newKey, name: "Test Mac", allowedOn: "Juniper’s iPad")
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([added]).write(to: file)
        let notices = AddedComputers(file: file, account: { Service.account }), additions = additions(rig, notices: notices)
        let card = try #require(additions.cards.first)
        #expect(card.isNotice && card.page.title.plain == "A computer was added")
        #expect(card.page.texts.first?.plain == "“Test Mac” is in your account, allowed on Juniper’s iPad.")
        #expect(card.buttons.count == 2 && card.buttons.first?.look == .red)

        let model = AttentionModel(defaults: rig.settings)
        #expect(!model.hasAnything)
        model.newComputers = additions
        #expect(model.hasAnything && model.badgeCount == 1 && model.count(for: .all) == 1 && model.count(for: .approvals) == 0)

        // Another page is in the way, so nothing may be taken back, and nobody is asked for anything.
        await additions.press(try #require(card.buttons.first), on: card, openComputers: {}) { _ in false }
        await WatchTestSupport.settle()
        #expect(rig.service.asked.isEmpty && additions.running.isEmpty && additions.cards.count == 1)

        await additions.press(try #require(card.buttons.last), on: card, openComputers: {}) { _ in
            Issue.record("Putting it away needs no page")
            return false
        }
        #expect(additions.cards.isEmpty && !model.hasAnything && AddedComputers(file: file, account: { Service.account }).all.isEmpty)
    }

    /// Nothing that another device or the new computer calls itself may push a button out of the card.
    @Test(arguments: [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                      ("largest", .light, .accessibilityExtraExtraExtraLarge)])
    func theBellShowsBothKindsOfNewComputers(_ looks: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory) async throws {
        let rig = AddComputerRig(), file = rig.folder.appending(path: "notices.json")
        rig.service.isElsewhere("Frankfurt am Main", "DE")
        rig.service.setAddState("waiting")
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([
            AddedComputer(id: "01ARZ3NDEKTSV4RRFFQ69G5FB1", account: Service.account, device: Self.oldKey, name: "Test Mac", allowedOn: "Juniper’s iPad"),
        ]).write(to: file)
        let additions = additions(rig, notices: AddedComputers(file: file, account: { Service.account }))
        _ = try await added(additions, rig)
        let model = AttentionModel(defaults: rig.settings)
        model.newComputers = additions
        let list = AttentionListController(model: model, open: { _ in }, openAgent: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = list
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        if let folder = try TestRenders.folder("bell-new-computers") {
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: looks)
        }
        let texts = UIKitComparison.visibleTexts(in: window)
        #expect(texts.contains("“Juniper studio” is added"), "\(texts)")
        let cut = UIKitComparison.truncations(in: window)
        #expect(cut.isEmpty, "\(cut.map(\.text))")
        guard looks != "largest" else { return }
        #expect(texts.contains("A computer was added") && texts.contains("That wasn’t me: remove it") && texts.contains("Remove"), "\(texts)")
    }

    /// Leaving can fall into anything that the page waits for. A request that's on its way may still arrive, but no other one goes out.
    @Test func leavingTheAccountStopsEverything() async throws {
        let rig = AddComputerRig(), additions = additions(rig), gate = AddComputerGate()
        rig.service.isNeverReached(with: "read/3")
        rig.service.beforeEachAnswer { if $0 == "read/3" { await gate.pass() } }
        let driver = try #require(await additions.begin(camera: false))
        try await rig.asked(driver)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { await gate.waiting == 1 && rig.service.asked.contains("messages/3") })
        additions.forget()
        await gate.open()
        try #require(await WatchTestSupport.eventually { rig.service.asked.contains("read/3") })
        await WatchTestSupport.settle()
        #expect(rig.service.asked.filter { $0 == "read/3" }.count == 1)
        #expect(additions.running.isEmpty && rig.store.load().isEmpty)
        #expect(!rig.service.asked.contains("approve"))
    }

    @Test func nothingIsWrittenAfterLeavingTheAccount() async throws {
        let rig = AddComputerRig(), additions = additions(rig), gate = AddComputerGate()
        rig.whileTakingIn = { await gate.pass() }
        let driver = try #require(await additions.begin(camera: false))
        try await rig.asked(driver)
        driver.press(driver.page.main)
        try #require(await WatchTestSupport.eventually { await gate.waiting == 1 })
        #expect(rig.store.load().count == 1)
        additions.forget()
        await gate.open()
        await driver.settleOwn()
        #expect(rig.store.load().isEmpty)
    }

    @Test func aPageThatIsJustOpeningDoesntOutliveTheAccount() async throws {
        let gate = AddComputerGate(), additions = additions(AddComputerRig(), whileOpening: { await gate.pass() })
        let opening = Task { await additions.begin(camera: false) }
        try #require(await WatchTestSupport.eventually { await gate.waiting == 1 })
        additions.forget()
        await gate.open()
        #expect(await opening.value == nil && additions.running.isEmpty)
    }
}
