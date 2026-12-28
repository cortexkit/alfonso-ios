import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A paired computer that answers, but hasn't confirmed that this phone runs
/// the genuine Alfonso app, offers it nothing. These tests hold when the app
/// says so instead of "isn't answering", over a real session with an in-memory
/// computer and its recorded answers to `callosum.own_proof_read`.
@MainActor
@Suite(.serialized)
struct UnconfirmedComputerTests {
    private func manager(_ peer: ProofLoopbackPeer, mayDial: @escaping @Sendable () -> Bool = { true })
        throws -> FedManagementClient {
        try FedManagementClient(
            computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "studio"),
            account: FedSettings(),
            dialOverride: {
                guard mayDial() else { throw FedFailure.disconnected }
                return try await peer.openSession()
            },
            handshakePacer: HandshakePacer(), connectionLog: OwnProofTestsHelpers.quietLog())
    }

    private func proofRead(_ manager: FedManagementClient, times: Int = 1) async -> Bool {
        await WatchTestSupport.eventually { await manager.ownProofReadsCompletedForTesting == times }
    }

    // MARK: Detecting whether the computer has confirmed the app

    @Test(arguments: [
        ("no_proof", true), ("accepted_session_without_proof", true), ("accepted", false), ("waiting", false),
    ])
    func aMissingListMeansUnconfirmedOnlyWithoutTheProof(sample: String, unconfirmed: Bool) async throws {
        let peer = ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                                     fallback: try OwnProofTestsHelpers.sampleReplyData(sample))
        let manager = try manager(peer)
        defer { Task { await manager.disconnect() } }
        let fleet = AgentFleetStore(clients: [manager])

        _ = try? await fleet.fetch()
        try #require(await proofRead(manager))
        #expect(fleet.unconfirmed == (unconfirmed ? [0] : []))
        #expect(fleet.unreachable.isEmpty, "a computer with a live session isn't silent")

        for _ in 0..<3 { _ = try? await fleet.fetch() }
        #expect(fleet.unconfirmed == (unconfirmed ? [0] : []))
        #expect(await peer.proofCallList().count == 1, "the proof is asked about once in each session")
    }

    @Test func aComputerThatDoesNotServeTheProofReadStaysAsItWas() async throws {
        let peer = ProofLoopbackPeer(offersOwnProof: false, byConnection: [:], fallback: Data())
        let manager = try manager(peer)
        defer { Task { await manager.disconnect() } }
        let fleet = AgentFleetStore(clients: [manager])

        _ = try? await fleet.fetch()
        try #require(await proofRead(manager))
        #expect(fleet.unconfirmed.isEmpty)
        #expect(fleet.unreachable.isEmpty)
        #expect(await peer.proofCallList().isEmpty)
    }

    @Test func aFailedConnectionIsNotAnsweringAndAsksNothing() async throws {
        let peer = ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                                     fallback: try OwnProofTestsHelpers.sampleReplyData("no_proof"))
        let mayDial = LockedValue(false)
        let reach: @Sendable () -> Bool = { mayDial.withLock { $0 } }
        let manager = try manager(peer, mayDial: reach)
        defer { Task { await manager.disconnect() } }
        let fleet = AgentFleetStore(clients: [manager])

        _ = try? await fleet.fetch()
        #expect(fleet.unreachable == [0])
        #expect(fleet.unconfirmed.isEmpty)
        #expect(await peer.proofCallList().isEmpty)

        // An unconfirmed computer that goes away is silent like any other.
        mayDial.withLock { $0 = true }
        _ = try? await fleet.fetch()
        try #require(await proofRead(manager))
        #expect(fleet.unconfirmed == [0])
        mayDial.withLock { $0 = false }
        await manager.disconnect()
        _ = try? await fleet.fetch()
        #expect(fleet.unreachable == [0])
        #expect(fleet.unconfirmed.isEmpty)
        #expect(await peer.proofCallList().count == 1)
    }

    @Test func theStateGoesByItselfWhenTheListIsOffered() async throws {
        let peer = ProofLoopbackPeer(offersOwnProof: true,
            byConnection: [2: [try OwnProofTestsHelpers.sampleReplyData("accepted")]],
            fallback: try OwnProofTestsHelpers.sampleReplyData("no_proof"))
        let manager = try manager(peer)
        defer { Task { await manager.disconnect() } }
        let fleet = AgentFleetStore(clients: [manager])
        _ = try? await fleet.fetch()
        try #require(await proofRead(manager))
        #expect(fleet.unconfirmed == [0])

        await peer.offerFleet()
        await manager.disconnect()
        let snapshot = try await fleet.fetch()
        #expect(!snapshot.rows.isEmpty)
        #expect(fleet.unconfirmed.isEmpty)
        #expect(fleet.unreachable.isEmpty)
        try #require(await proofRead(manager, times: 2))
        #expect(await peer.proofCallList().map(\.connection) == [1, 2])
    }

    /// A live session, no list on offer and no proof: the case in which Home
    /// used to say "No Fonsos yet." and Computers "Connected".
    @Test func homeComputersAndTheBellSayItOverALiveSession() async throws {
        let peer = ProofLoopbackPeer(offersOwnProof: true, byConnection: [:],
                                     fallback: try OwnProofTestsHelpers.sampleReplyData("no_proof"))
        let manager = try manager(peer)
        let coordinator = HomeShellLiveCoordinator(client: manager, computerNames: ["studio"], fleetCache: nil, filterStore: nil)
        let controller = HomeViewController(pageProvider: coordinator)
        controller.loadViewIfNeeded()
        coordinator.attach(to: controller)
        defer { coordinator.stopPolling(); Task { await manager.disconnect() } }

        await coordinator.pollOnce()
        // The proof's answer can arrive after the poll. Home follows it without another poll.
        #expect(await WatchTestSupport.eventually {
            controller.emptyState == .unconfirmed(computers: ["studio"])
        })
        #expect(manager.reachabilitySnapshot.state == .ready)
        #expect(coordinator.unreachableComputers.isEmpty)
        #expect(coordinator.unconfirmedComputers == [0])
        #expect(coordinator.computersList.computers.map(\.state) == [.unconfirmed])
        #expect(coordinator.computersList.computers.first?.line(alertsOff: false, now: Date()) == "Hasn't confirmed this app")
        #expect(coordinator.attentionList.problems.map(\.title) == ["studio hasn't confirmed this app yet"])

        await peer.offerFleet()
        await manager.disconnect()
        await coordinator.pollOnce()
        #expect(controller.emptyState == nil)
        #expect(coordinator.unconfirmedComputers.isEmpty)
        #expect(coordinator.computersList.computers.map(\.state) == [.answering])
        #expect(coordinator.attentionList.problems.isEmpty)
    }

    // MARK: Computers

    @Test func theRowCountsOnlyFonsosThePhoneStillHolds() {
        func line(_ agents: Int, alertsOff: Bool = false) -> String {
            ComputerStatus(key: "studio", name: "studio", state: .unconfirmed, agentCount: agents)
                .line(alertsOff: alertsOff, now: Date())
        }
        #expect(line(0) == "Hasn't confirmed this app")
        #expect(line(2) == "Hasn't confirmed this app · 2 Fonsos")
        #expect(line(1, alertsOff: true) == "Hasn't confirmed this app · 1 Fonso · Alerts off")

        let states = ComputerStatus.statuses(
            computers: [(key: "a", name: "A"), (key: "b", name: "B"), (key: "c", name: "C")], polled: true,
            unreachable: [0], unconfirmed: [1], lastAnswered: [:], holders: [:]).map(\.state)
        #expect(states == [.notAnswering(lastAnswered: nil), .unconfirmed, .answering])
    }

    private func page(agents: Int, state: ComputerStatus.State = .unconfirmed,
                      proof: OwnProofAnswer? = nil) throws -> ComputerScreen {
        let model = ComputersModel()
        model.update([.init(key: "studio", name: "studio", state: state, agentCount: agents)])
        return ComputerScreen(
            computerKey: "studio", model: model, attention: AttentionModel(defaults: try defaults()),
            canRemove: { false }, proof: OwnProofVisit(computerName: "studio", client: nil, answer: proof),
            appAttestSupported: true, phoneFingerprint: "0123456789abcdef0123456789abcdef")
    }

    @Test func thePageOffersNothingToTryAgain() async throws {
        for (agents, holds) in [(0, false), (2, true)] {
            let window = try host(page(agents: agents))
            defer { close(window) }
            try await settle(window)
            let labels = labels(in: window)
            #expect(labels.contains { $0.hasPrefix("Hasn't confirmed this app") })
            #expect(!labels.contains("Try again"))
            #expect(labels.contains("Its Fonsos show what it last sent.") == holds)
        }
    }

    @Test func theCardSaysThatEverythingIsMissing() async throws {
        let everything = "Until then, this phone gets nothing from it: no Fonsos, no chats, no questions. Open Alfonso on studio and choose Computers, then Check this phone again. Scan the code it shows."
        let some = "Some approvals, such as running a command outside its sandbox, only count from a confirmed Alfonso app. Open Alfonso on studio and choose Computers, then Check this phone again. Scan the code it shows."
        let missing = OwnProofAnswer(state: "none", sessionProven: false)
        let unproven = OwnProofAnswer(state: "accepted", sessionProven: false)
        for (state, answer, body) in [
            (ComputerStatus.State.unconfirmed, missing, everything), (.unconfirmed, unproven, everything),
            (.answering, missing, some),
        ] {
            let window = try host(page(agents: 0, state: state, proof: answer))
            defer { close(window) }
            try await settle(window)
            #expect(labels(in: window).contains(body))
        }
    }

    // MARK: The bell

    private func problems(
        unreachable: Set<Int> = [], unconfirmed: Set<Int>, asksStale: [Int: Bool] = [:],
        holders: [String: Int] = [:], previous: [ComputerProblem] = [], now: Date = Date()
    ) -> [ComputerProblem] {
        ComputerProblem.problems(
            computers: [(key: "studio", name: "studio"), (key: "laptop", name: "laptop"), (key: "blank", name: " ")],
            unreachable: unreachable, unconfirmed: unconfirmed, asksStale: asksStale, approvalsStale: asksStale,
            holders: holders, previous: previous, now: now)
    }

    @Test func theBellListsTheComputerOnce() {
        let found = problems(unreachable: [1], unconfirmed: [0, 2], asksStale: [0: true, 1: true, 2: false], holders: ["ada": 0])
        #expect(found.map(\.title) == [
            "laptop isn't answering", "studio hasn't confirmed this app yet", "The computer hasn't confirmed this app yet",
        ])
        #expect(found.map(\.detail) == [
            "Its Fonsos show what it last sent.", "Its Fonsos show what it last sent.", nil,
        ])
        let first = Date(timeIntervalSince1970: 1_000)
        let earlier = problems(unconfirmed: [0], now: first)
        #expect(problems(unconfirmed: [0], previous: earlier).map(\.since) == [first])
    }

    @Test func theSwitchSilencesItButHidingASilentComputerDoesNot() throws {
        let list = AttentionModel(defaults: try defaults())
        list.update(problems: problems(unreachable: [0], unconfirmed: []))
        list.hideUntilBack("studio")
        #expect(list.visibleProblems.isEmpty)
        list.update(problems: problems(unconfirmed: [0]))
        #expect(list.visibleProblems.map(\.kind) == [.unconfirmed], "the computer is back, and says something new")
        list.setMuted(true, computerKey: "studio")
        #expect(list.visibleProblems.isEmpty)
        #expect(list.badgeCount == 0)
    }

    @Test func theRowLeadsToTheComputersPage() async throws {
        let list = AttentionModel(defaults: try defaults())
        list.tab = .all
        list.update(problems: problems(unconfirmed: [0]))
        var opened: [String] = []
        list.onOpenComputer = { opened.append($0) }
        let window = try host(AttentionListController(model: list, open: { _ in }, openAgent: { _ in }))
        defer { close(window) }
        try await settle(window)

        let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
        #expect(labels.contains("studio hasn't confirmed this app yet"))
        #expect(labels.contains { $0.hasPrefix("Since ") })
        #expect(!labels.contains("Try again"))
        #expect(!labels.contains("Hide until it's back"))
        let button = try #require(descendants(window)
            .compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Open Computers" })
        button.sendActions(for: .touchUpInside)
        #expect(opened == ["studio"])
    }

    // MARK: Other pages

    @Test func onlyAMissingOperationOfAnUnconfirmedComputerCounts() {
        let absent = FedFailure.catalogTargetUnavailable
        let unconfirmed = StandInComputer(reading: .noProof)
        #expect(unconfirmed.hasNotConfirmedApp(after: absent))
        #expect(unconfirmed.hasNotConfirmedApp(after: UndispatchedCallError(absent)))
        #expect(!unconfirmed.hasNotConfirmedApp(after: FedFailure.disconnected))
        #expect(StandInComputer(reading: .accepted(sessionProven: false)).hasNotConfirmedApp(after: absent))
        for reading in [nil, .unknown, .accepted(sessionProven: nil), .accepted(sessionProven: true)]
            as [OwnProofAnswer.Reading?] {
            #expect(!StandInComputer(reading: reading).hasNotConfirmedApp(after: absent))
        }
    }

    @Test func anAskAndAnApprovalOpenedByIDNameTheReason() async {
        let unconfirmed = StandInComputer(reading: .noProof)
        let unoffered = StandInComputer(reading: .accepted(sessionProven: true))
        guard case .unconfirmed(computer: 0) = await AskListViewModel(clients: [unconfirmed]).openRecord(requestID: "ask_a") else {
            Issue.record("the ask's computer wasn't reported as unconfirmed")
            return
        }
        guard case .unreachable(computer: 0) = await AskListViewModel(clients: [unoffered]).openRecord(requestID: "ask_a") else {
            Issue.record("an ask list that isn't offered for another reason changed its words")
            return
        }
        guard case .unconfirmed(computer: 0) = await ElicitationStore(clients: [unconfirmed]).openRecord(id: "el_1") else {
            Issue.record("the approval was called gone, though its computer said nothing about it")
            return
        }
        guard case .gone(computer: 0) = await ElicitationStore(clients: [unoffered]).openRecord(id: "el_1") else {
            Issue.record("an approval that isn't offered for another reason changed its words")
            return
        }
        #expect(RecordOpenProblem.unconfirmedDetail(.ask) == "This ask opens once the computer has confirmed this app.")
        #expect(RecordOpenProblem.unconfirmedDetail(.approval) == "This approval opens once the computer has confirmed this app.")
    }

    @Test func roomsSayItForOneAndForEveryComputer() async {
        let studio = StandInComputer(reading: .noProof)
        let home = StandInComputer(reading: .accepted(sessionProven: true), rooms: Data(#"{"rooms":[]}"#.utf8))
        let mixed = RoomsViewModel(clients: [home, studio], computerNames: ["home", "studio"], sleep: { _ in })
        await mixed.refreshRooms()
        #expect(mixed.unreachableNote == nil)
        #expect(mixed.unconfirmedList == nil)
        #expect(mixed.unconfirmedNotes == [.init(title: "studio hasn't confirmed this app yet",
            detail: "Its rooms show as they were last seen.", symbol: "exclamationmark.triangle")])

        let alone = RoomsViewModel(clients: [studio], computerNames: ["studio"], sleep: { _ in })
        await alone.refreshRooms()
        #expect(alone.status.message == "studio hasn't confirmed this app yet.")
        #expect(alone.unconfirmedList?.title == "studio hasn't confirmed this app yet")
        #expect(alone.unconfirmedList?.detail == "Your rooms show here as soon as it has.")
        #expect(alone.unconfirmedNotes.isEmpty)
    }

    @Test func theRemainingSentences() {
        #expect(AgentQuietWords.refusal(AgentQuietWriteProblem.appNotConfirmed(computer: "studio"), kind: .sleep, name: "Ada")
            == "studio hasn't confirmed this app yet.")
        #expect(ReviewOpening.sentence(for: FedFailure.catalogTargetUnavailable, computerName: "studio", appNotConfirmed: true)
            == "Couldn't open that review. studio hasn't confirmed this app yet.")
        #expect(UnconfirmedAppWords.sentence(nil) == "The computer hasn't confirmed this app yet.")
    }

    // MARK: Pictures

    /// The bell's row, the Computers list and the computer's page with and
    /// without the card, in light and dark. Home's picture is among those of
    /// `DockFilterKeptTests`.
    @Test func picturesWhenRequested() async throws {
        guard let folder = try TestRenders.folder("unconfirmed-computer") else { return }
        let now = Date(timeIntervalSince1970: 1_766_505_600)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let model = ComputersModel()
            model.update([
                .init(key: "studio", name: "studio", state: .unconfirmed, agentCount: 0),
                .init(key: "laptop", name: "laptop", state: .unconfirmed, agentCount: 2),
                .init(key: "cloud", name: "cloud", state: .notAnswering(lastAnswered: nil), agentCount: 1),
            ])
            let bell = AttentionModel(defaults: try defaults())
            bell.tab = .all
            bell.update(problems: problems(unreachable: [1], unconfirmed: [0], now: now))
            let pages: [(String, UIViewController)] = [
                ("bell", AttentionListController(model: bell, open: { _ in }, openAgent: { _ in })),
                ("computers", ComputersController(model: model, attention: bell)),
                ("page", try page(agents: 0)),
                ("page-with-fonsos", try page(agents: 2)),
                ("page-card", try page(agents: 0, proof: .init(state: "none", sessionProven: false))),
            ]
            for (name, page) in pages {
                let window = try host(page, style: style)
                defer { close(window) }
                try await settle(window)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try png.write(to: folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png"))
            }
        }
    }

    // MARK: Helpers

    private func defaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "unconfirmed-\(UUID().uuidString)"))
    }

    private func host(_ page: UIViewController, style: UIUserInterfaceStyle = .light) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = style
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

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func labels(in window: UIWindow) -> [String] {
        WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
    }
}

/// A computer that offers nothing, or only its rooms, and has said `reading`
/// about this phone's proof.
private struct StandInComputer: ManagementClient {
    let reading: OwnProofAnswer.Reading?
    var rooms: Data?

    var ownProofReading: OwnProofAnswer.Reading? { reading }

    func isOperationAvailable(_ method: String) async -> Bool { rooms != nil && method == FedOperation.roomsListForUser.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard let rooms, method == FedOperation.roomsListForUser.rawValue else { throw FedFailure.catalogTargetUnavailable }
        return rooms
    }
}
