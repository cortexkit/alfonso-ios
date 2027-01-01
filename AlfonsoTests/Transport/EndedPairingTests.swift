import Foundation
import Network
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer that has unpaired this phone says so with the goodbye that ends
/// its session, or, to a phone that was away, in the place of its hello. These
/// tests hold what the app makes of it, the first over a real session with an
/// in-memory computer.
@MainActor
@Suite(.serialized)
struct EndedPairingTests {
    private nonisolated static let studio = PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "Studio")

    /// Whether the computer takes a connection, and what the account answers.
    private final class World: Sendable {
        let connects = LockedValue(true)
        let stillInAccount = LockedValue(false)
        let questions = LockedValue(0)

        func ask() -> Bool {
            questions.withLock { $0 += 1 }
            return stillInAccount.withLock { $0 }
        }
    }

    private func client(_ peer: ProofLoopbackPeer, _ world: World) throws -> FedManagementClient {
        try FedManagementClient(
            computer: Self.studio, account: FedSettings(),
            dialOverride: {
                guard world.connects.withLock({ $0 }) else { throw FedFailure.disconnected }
                return try await peer.openSession()
            },
            handshakePacer: HandshakePacer(), connectionLog: OwnProofTestsHelpers.quietLog(),
            isStillInAccount: { world.ask() })
    }

    private func home(_ client: FedManagementClient) -> (coordinator: HomeShellLiveCoordinator, page: HomeViewController) {
        let coordinator = HomeShellLiveCoordinator(client: client, computerNames: ["Studio"], fleetCache: nil, filterStore: nil)
        let page = HomeViewController(pageProvider: coordinator)
        page.loadViewIfNeeded()
        coordinator.attach(to: page)
        return (coordinator, page)
    }

    private func withStores(_ body: @MainActor (AppStores) async throws -> Void) async throws {
        try await withTemporaryFolder { folder in
            try await withOwnStoresInUse {
                let stores = AppStores(temporaryFolder: folder)
                AppStores.use(stores)
                try await body(stores)
            }
        }
    }

    // MARK: From the goodbye to the pages

    @Test func theGoodbyeCountsOnceTheAccountKnowsThePhoneAndUntilASessionIsUpAgain() async throws {
        try await withStores { stores in
            let peer = ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data())
            await peer.offerFleet()
            let world = World()
            let client = try self.client(peer, world)
            let (first, firstPage) = home(client)
            defer { withExtendedLifetime(firstPage) {}; first.stopPolling(); Task { await client.disconnect() } }
            await first.pollOnce()
            try #require(first.computersList.computers.map(\.state) == [.answering])

            // The account can't be asked: nothing is claimed.
            world.connects.withLock { $0 = false }
            try await peer.sayGoodbye("fed_tombstoned")
            // A connection that fails meanwhile asks once more.
            try #require(await WatchTestSupport.eventually { world.questions.withLock { $0 } >= 1 })
            await first.pollOnce()
            #expect(EndedPairings.computers().isEmpty)
            #expect(first.computersList.computers.first?.state != .unpaired)

            // A failed connection asks again, and now the account says yes.
            world.stillInAccount.withLock { $0 = true }
            #expect(await WatchTestSupport.eventually {
                await first.pollOnce()
                return first.computersList.computers.map(\.state) == [.unpaired]
            })
            #expect(first.computersList.computers.first?.line(alertsOff: false, now: Date()).hasPrefix("Doesn't know this phone any more") == true)
            #expect(first.attentionList.problems.map(\.title) == ["Studio has ended the pairing with this phone"])
            #expect(client.computerID.map { EndedPairings.computers() == [$0] } == true)

            // The app starts again, and the computer closes without a word.
            AppStores.use(AppStores(relaunching: stores))
            let relaunched = try self.client(peer, world)
            let (second, secondPage) = home(relaunched)
            defer { withExtendedLifetime(secondPage) {}; second.stopPolling(); Task { await relaunched.disconnect() } }
            #expect(second.computersList.computers.map(\.state) == [.unpaired], "forgotten with the app")
            await second.pollOnce()
            #expect(second.computersList.computers.map(\.state) == [.unpaired])

            // Paired again: the computer takes a session.
            world.connects.withLock { $0 = true }
            await second.pollOnce()
            #expect(await WatchTestSupport.eventually {
                second.computersList.computers.map(\.state) == [.answering]
            })
            #expect(EndedPairings.computers().isEmpty && second.attentionList.problems.isEmpty)
        }
    }

    @Test func anotherGoodbyeSaysNothingAboutThePairing() async throws {
        try await withStores { _ in
            let peer = ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data())
            let world = World()
            world.stillInAccount.withLock { $0 = true }
            let client = try self.client(peer, world)
            defer { Task { await client.disconnect() } }
            _ = try await client.ensureClientForTesting()
            world.connects.withLock { $0 = false }
            try await peer.sayGoodbye("fed_shutdown")
            try #require(await WatchTestSupport.eventually { client.reachabilitySnapshot.state == .closed })
            _ = try? await client.ensureClientForTesting()
            await WatchTestSupport.settle()
            #expect(world.questions.withLock { $0 } == 0)
            #expect(EndedPairings.computers().isEmpty)
        }
    }

    // MARK: What is kept

    @Test func aRemovedComputerIsForgottenAndTheOthersStay() async throws {
        try await withStores { _ in
            let other = PairedComputer(peerPublicKeyHex: String(repeating: "08", count: 32), name: "Laptop")
            PairedComputerList.save([Self.studio, other])
            for id in [Self.studio.id, other.id] {
                #expect(!EndedPairings.confirm(id), "nothing to confirm without a goodbye")
                EndedPairings.saidGoodbye(id)
                #expect(EndedPairings.awaitsAccount(id))
                EndedPairings.confirm(id)
            }
            #expect(EndedPairings.computers() == [Self.studio.id, other.id])
            PairedComputerList.save([other])
            #expect(EndedPairings.computers() == [other.id])
        }
    }

    /// The new pairing takes the old one's place, and the computer's machine
    /// ID starts anew with it.
    @Test func pairingAgainReplacesTheEntry() async throws {
        try await withStores { _ in
            let others = ["08", "09"].map { PairedComputer(peerPublicKeyHex: String(repeating: $0, count: 32), name: $0) }
            PairedComputerList.save([others[0], Self.studio, others[1]])
            for computer in [Self.studio, others[0]] { ComputerMachineIDs.record("machine-\(computer.name)", forComputer: computer.id) }
            EndedPairings.saidGoodbye(Self.studio.id)
            EndedPairings.confirm(Self.studio.id)
            let environment = AppEnvironment(
                managementClient: FixtureManagementClient(), transportDescription: "test",
                enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
                pairingStateStore: InMemoryPairingStateStore())
            var anew = Self.studio
            anew.name = "Studio upstairs"

            #expect(await environment.addPairedComputer(anew) == [others[0], anew, others[1]])

            #expect(EndedPairings.computers().isEmpty)
            #expect(ComputerMachineIDs.load() == [others[0].id: "machine-08"])
            #expect(environment.computerClients.map(\.computer) == [others[0], anew, others[1]])
        }
    }

    // MARK: A computer that says nothing

    /// What a computer's own address and the account do, in place of the network.
    private final class Silence: Sendable {
        let address = LockedValue(CandidateTransportFailureKind.connectionRefused)
        /// The computer's row in the account's list: `[]` when it's there and names no address, nil when it's gone.
        let row = LockedValue<Result<[RdvCandidate]?, FedRendezvousError>>(.success([]))
        /// It answers, and says goodbye with this code in the place of its hello.
        let goodbye = LockedValue<String?>(nil)
    }

    private func client(_ silence: Silence, _ world: World = World()) throws -> FedManagementClient {
        try FedManagementClient(
            computer: Self.studio, account: FedSettings(), handshakePacer: HandshakePacer(),
            dialSeams: .init(
                learnedAddresses: { ["192.168.7.10:7841"] },
                observedNetwork: {
                    let mine = IPv4Address("192.168.7.20").flatMap { try? FedObservedPrivateSubnet(ipv4: $0, prefixLength: 24) }
                    return FedObservedNetworkSnapshot(subnets: mine.map { [$0] } ?? [])
                },
                firstToAnswer: { $0.first },
                connect: { profile, _ in
                    if let code = silence.goodbye.withLock({ $0 }) { throw FedFailure.protocolViolation(byeCode: code) }
                    let kind = silence.address.withLock { $0 }
                    throw FedFailure.allCandidatesFailed(profile.candidates.map {
                        CandidateFailure(candidateID: $0.candidateID, stage: .carrierConnect, reason: .transport(kind))
                    })
                },
                browseLocalNetwork: { _ in [] }, pathIdentity: { "home" },
                mirrorCandidates: { try silence.row.withLock { $0 }.get() }, mintRelayGrant: { nil }),
            connectionLog: OwnProofTestsHelpers.quietLog(), isStillInAccount: { world.ask() })
    }

    private func absence(_ client: FedManagementClient, afterDials count: Int) async -> ComputerAbsence {
        for _ in 0..<count { _ = try? await client.ensureClientForTesting() }
        return client.reachabilitySnapshot.absence
    }

    @Test func aComputerThatClosesEveryConnectionMayHaveUnpairedThePhone() async throws {
        try await withStores { _ in
            let silence = Silence()
            let client = try self.client(silence)
            #expect(await absence(client, afterDials: 4) == .silent, "nothing answers at its address")
            silence.address.withLock { $0 = .eof }
            #expect(await absence(client, afterDials: 2) == .silent, "said too early")
            #expect(await absence(client, afterDials: 1) == .closesUnanswered)
            silence.address.withLock { $0 = .connectionRefused }
            #expect(await absence(client, afterDials: 1) == .silent)
        }
    }

    @Test func aPhoneThatWasAwayHearsTheGoodbyeOnItsNextConnection() async throws {
        try await withStores { _ in
            let silence = Silence(), world = World()
            let client = try self.client(silence, world)
            func dial() async { _ = try? await client.ensureClientForTesting() }

            silence.goodbye.withLock { $0 = "fed_shutdown" }
            await dial()
            #expect(world.questions.withLock { $0 } == 0, "a computer that restarts has unpaired nobody")

            silence.goodbye.withLock { $0 = "fed_tombstoned" }
            await dial()
            #expect(await WatchTestSupport.eventually { world.questions.withLock { $0 } >= 1 })
            #expect(EndedPairings.computers().isEmpty, "the account hasn't said that this phone is still in it")

            world.stillInAccount.withLock { $0 = true }
            await dial()
            #expect(await WatchTestSupport.eventually { EndedPairings.computers() == [Self.studio.id] })

            // The same goodbye ends every later connection, and there's nothing left to ask.
            let asked = world.questions.withLock { $0 }
            for _ in 0..<3 { await dial() }
            #expect(world.questions.withLock { $0 } == asked)
        }
    }

    @Test func onlyAComputerThatTheAccountHasListedCanBeMissedThere() async throws {
        try await withStores { _ in
            let silence = Silence()
            silence.row.withLock { $0 = .success(nil) }
            let client = try self.client(silence)
            #expect(await absence(client, afterDials: 1) == .silent, "it was paired by its code and is in no list")
            silence.row.withLock { $0 = .success([]) }
            #expect(await absence(client, afterDials: 1) == .silent)
            silence.row.withLock { $0 = .success(nil) }
            #expect(await absence(client, afterDials: 1) == .notInAccount)

            // The app starts again, and still knows that it was listed.
            let relaunched = try self.client(silence)
            #expect(await absence(relaunched, afterDials: 1) == .notInAccount)
            AccountListedComputers.retain(only: [])
            let pairedAnew = try self.client(silence)
            #expect(await absence(pairedAnew, afterDials: 1) == .silent)
        }
    }

    @Test func anAccountThatCantBeAskedIsNamed() async throws {
        try await withStores { _ in
            let silence = Silence()
            silence.row.withLock { $0 = .failure(.closedBeforeHelloChallenge) }
            let client = try self.client(silence)
            #expect(await absence(client, afterDials: 1) == .accountUnreachable)
        }
    }

    /// Only what helps is offered: a computer that still may know the phone can be tried again, and one that seems to
    /// have forgotten it can be paired again.
    @Test(arguments: [
        (ComputerAbsence.silent, "Not answering · 1 Fonso", nil, false),
        (.accountUnreachable, "Not answering · 1 Fonso",
         "Couldn't ask for the way to Studio. Your account can't be reached right now.", false),
        (.closesUnanswered, "Not answering · 1 Fonso", "Somebody may have removed this phone there.", true),
        (.notInAccount, "Isn't in your account any more · 1 Fonso", "If you don't use it any more, remove it below.", false),
    ] as [(ComputerAbsence, String, String?, Bool)])
    func thePageSaysWhyAComputerIsntThere(_ absence: ComputerAbsence, line: String, why: String?, pairsAgain: Bool) async throws {
        let window = try host(page(.notAnswering(lastAnswered: nil, absence: absence)))
        defer { close(window) }
        try await settle(window)
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.contains(line), "\(labels)")
        if let why { #expect(labels.contains(why), "\(labels)") }
        #expect(labels.contains("Try again"))
        #expect(labels.contains("Pair again") == pairsAgain)
        if let folder = try TestRenders.folder("computer-absence") {
            let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try picture.pngData()?.write(to: folder.appendingPathComponent("\(absence).png"))
        }
    }

    // MARK: Words and pages

    /// A computer that this phone has just added connects with nobody before somebody has pressed “Continue” on it. That's no fault of it.
    @Test func aNewComputerWaitsForContinueUntilItsFirstConnection() async throws {
        let waiting = ComputerStatus.State.notAnswering(lastAnswered: nil, absence: .awaitsContinue)
        let studio = ComputerStatus(key: "a", name: "Studio", state: waiting, agentCount: 0)
        #expect(studio.line(alertsOff: false, now: Date()) == "Press Continue there")
        #expect(HomeEmptyState(computers: [studio])?.message == "Now press Continue on “Studio”.")
        let laptop = ComputerStatus(key: "b", name: "Laptop", state: .notAnswering(lastAnswered: nil), agentCount: 0)
        #expect(HomeEmptyState(computers: [studio, laptop])?.message == "Laptop isn't answering.", "the one with Fonsos comes first")
        #expect(ComputerProblem.problems(
            computers: [(key: "a", name: "Studio"), (key: "b", name: "Laptop")], unreachable: [0, 1], awaitsContinue: [0],
            asksStale: [0: true], approvalsStale: [0: true], previous: [], now: Date()).map(\.title) == ["Laptop isn't answering"])

        let window = try host(page(waiting))
        defer { close(window) }
        try await settle(window)
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.contains("Press Continue there · 1 Fonso") && !labels.contains("Try again"), "\(labels)")

        let settings = try #require(UserDefaults(suiteName: UUID().uuidString))
        ComputersAwaitingContinue.add("a", defaults: settings)
        ComputersAwaitingContinue.add("b", defaults: settings)
        ComputersAwaitingContinue.hasConnected("a", defaults: settings)
        #expect(ComputersAwaitingContinue.load(settings) == ["b"])
        ComputersAwaitingContinue.retain(only: ["a"], defaults: settings)
        #expect(ComputersAwaitingContinue.load(settings).isEmpty)
    }

    @Test func theStateWinsOverSilenceEverywhere() {
        func states(polled: Bool) -> [ComputerStatus.State] {
            ComputerStatus.statuses(
                computers: [(key: "a", name: "A"), (key: "b", name: "B")], polled: polled,
                unreachable: [0, 1], unpaired: [0], lastAnswered: [:], holders: [:]).map(\.state)
        }
        #expect(states(polled: false) == [.unpaired, .checking])
        #expect(states(polled: true) == [.unpaired, .notAnswering(lastAnswered: nil)])

        func line(_ agents: Int) -> String {
            ComputerStatus(key: "a", name: "A", state: .unpaired, agentCount: agents).line(alertsOff: false, now: Date())
        }
        #expect(line(0) == "Doesn't know this phone any more")
        #expect(line(2) == "Doesn't know this phone any more · 2 Fonsos")
        #expect(DiagnosticsStatus.unpaired.title == "Unpaired")

        let problems = ComputerProblem.problems(
            computers: [(key: "a", name: "Studio"), (key: "b", name: "Laptop"), (key: "c", name: "")],
            unreachable: [0, 1], unpaired: [0, 2], asksStale: [0: true], approvalsStale: [0: true],
            holders: ["ada": 0], previous: [], now: Date())
        #expect(problems.map(\.title) == [
            "Laptop isn't answering", "Studio has ended the pairing with this phone", "The computer has ended the pairing with this phone",
        ])
        #expect(problems.map(\.detail) == ["Its Fonsos show what it last sent.", "Its Fonsos show what it last sent.", nil])

        let alone = HomeEmptyState(computers: [.init(key: "a", name: "Studio", state: .unpaired, agentCount: 0)])
        #expect(alone?.message == "Studio has ended the pairing with this phone.")
        #expect(alone?.detail == "To see your Fonsos here again, pair it again.")
        #expect(alone?.action == .openComputers)
        let several = HomeEmptyState.unpaired(computers: ["Studio", "Laptop"])
        #expect(several.message == "2 computers have ended the pairing with this phone.")
        #expect(several.detail == "To see your Fonsos here again, pair them again.")
    }

    private func page(_ state: ComputerStatus.State, pairAgain: @escaping () -> Void = {}) throws -> ComputerScreen {
        let model = ComputersModel()
        model.update([.init(key: "studio", name: "Studio", state: state, agentCount: 1)])
        return ComputerScreen(
            computerKey: "studio", model: model, attention: AttentionModel(defaults: try defaults()),
            canRemove: { true }, pairAgain: pairAgain,
            proof: OwnProofVisit(computerName: "Studio", client: nil, answer: OwnProofAnswer(state: "none", sessionProven: false)),
            appAttestSupported: true, phoneFingerprint: "0123456789abcdef0123456789abcdef", hasNewIdentity: { true })
    }

    @Test func thePageOffersToPairAgainAndNothingToTryAgain() async throws {
        var pressed = 0
        let window = try host(page(.unpaired) { pressed += 1 })
        defer { close(window) }
        try await settle(window)
        let elements = WindowAccessibilityTree.elements(in: window)
        let labels = elements.compactMap(\.accessibilityLabel)
        #expect(labels.contains("Doesn't know this phone any more · 1 Fonso"))
        #expect(labels.contains("Studio has ended the pairing with this phone. To use it here again, pair it again."))
        #expect(!labels.contains("Try again") && !labels.contains("Scan the code"))
        #expect(!labels.contains { $0.contains("Remove it below") }, "pairing again takes the identity anew")
        let button = try #require(elements.first { $0.accessibilityLabel == "Pair again" } as? UIControl)
        button.sendActions(for: .touchUpInside)
        #expect(pressed == 1)
    }

    @Test(arguments: [true, false])
    func aRemovalSaysWhatTheComputerDoesNotHear(unpaired: Bool) async throws {
        let page = try self.page(unpaired ? .unpaired : .notAnswering(lastAnswered: nil))
        let window = try host(page)
        defer { close(window) }
        try await settle(window)
        page.confirmRemoval(animated: false)
        let leaves = "Its Fonsos, asks, approval cards and rooms leave this phone until you pair it again."
        let knows = " Studio still knows this phone and goes on sending it alerts. To stop that, unpair the phone on Studio, too."
        #expect(await WatchTestSupport.eventually {
            WindowAccessibilityTree.elements(in: window).contains {
                $0.accessibilityLabel == (unpaired ? leaves : leaves + knows)
            }
        })
        page.dismiss(animated: false)
    }

    @Test func theBellLeadsToTheComputersPage() async throws {
        let list = AttentionModel(defaults: try defaults())
        list.tab = .all
        func update(unreachable: Set<Int>, unpaired: Set<Int>) {
            list.update(problems: ComputerProblem.problems(
                computers: [(key: "studio", name: "Studio")], unreachable: unreachable, unpaired: unpaired,
                asksStale: [:], approvalsStale: [:], previous: list.problems, now: Date()))
        }
        // Hidden while it was only silent. That it unpaired the phone is news.
        update(unreachable: [0], unpaired: [])
        list.hideUntilBack("studio")
        update(unreachable: [0], unpaired: [0])
        #expect(list.visibleProblems.map(\.kind) == [.unpaired])

        let window = try host(AttentionListController(model: list, open: { _ in }, openAgent: { _ in }))
        defer { close(window) }
        try await settle(window)
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        #expect(labels.contains("Studio has ended the pairing with this phone"))
        #expect(labels.contains("Open Computers"))
        #expect(!labels.contains("Try again") && !labels.contains("Hide until it's back"))
    }

    // MARK: Support

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ended-pairing-\(UUID().uuidString)"))
    }

    private func host(_ page: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_400)
        window.rootViewController = page
        window.makeKeyAndVisible()
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        return window
    }

    private func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }
}
