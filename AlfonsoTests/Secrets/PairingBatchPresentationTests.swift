import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct PairingBatchPresentationTests {
    @Test func anOfferOverAnOpenSheetLeavesTheUnderlyingSheetIntact() async throws {
        let host = try Host()
        defer { host.stop() }
        let entry = UITextField(frame: CGRect(x: 24, y: 80, width: 200, height: 44))
        entry.text = "Unsubmitted text"
        let underlying = UIViewController()
        underlying.view.backgroundColor = .systemBackground
        underlying.view.addSubview(entry)
        underlying.modalPresentationStyle = .pageSheet
        host.root.present(underlying, animated: false)
        let id = try await host.offer()
        try #require(await WatchTestSupport.eventually { underlying.presentedViewController is PairingBatchSheet })
        let offer = try #require(underlying.presentedViewController)
        #expect(offer.isModalInPresentation)
        host.rig.batches.decline(id)
        try #require(await WatchTestSupport.eventually { underlying.presentedViewController == nil })
        #expect(host.root.presentedViewController === underlying)
        #expect(entry.text == "Unsubmitted text")
    }

    @Test func anOpenAlertDefersTheOfferUntilItCloses() async throws {
        let host = try Host()
        defer { host.stop() }
        let alert = UIAlertController(title: "Existing alert", message: nil, preferredStyle: .alert)
        alert.addAction(.init(title: "OK", style: .default))
        host.root.present(alert, animated: false)
        _ = try await host.offer()
        host.presentation.refresh()
        #expect(host.root.presentedViewController === alert)
        #expect(alert.presentedViewController == nil)
        alert.dismiss(animated: false)
        try #require(await WatchTestSupport.eventually { host.root.presentedViewController is PairingBatchSheet })
    }

    @Test func lockDefersTheOfferAndUnlockPresentsIt() async throws {
        let host = try Host()
        defer { host.stop() }
        host.locked = true
        _ = try await host.offer()
        host.presentation.refresh()
        #expect(host.root.presentedViewController == nil)
        host.locked = false
        host.presentation.refresh()
        try #require(await WatchTestSupport.eventually { host.root.presentedViewController is PairingBatchSheet })
    }

    @Test func anOfferThatEndsWhileWaitingDoesNotOpen() async throws {
        let host = try Host()
        defer { host.stop() }
        host.locked = true
        let deadline = host.rig.date.addingTimeInterval(120)
        _ = try await host.offer(endsBy: deadline)
        host.rig.date = deadline
        host.locked = false
        host.presentation.refresh()
        #expect(host.rig.batches.current == nil)
        #expect(host.root.presentedViewController == nil)
    }

    @Test func anUnansweredOfferAlreadyOnScreenChangesToTheEndedState() async throws {
        let host = try Host()
        defer { host.stop() }
        let deadline = host.rig.date.addingTimeInterval(120)
        _ = try await host.offer(endsBy: deadline)
        try #require(await WatchTestSupport.eventually { host.root.presentedViewController is PairingBatchSheet })
        host.rig.date = deadline
        host.rig.batches.expirePending()
        #expect(host.rig.batches.current?.snapshot.phase == .ended)
        #expect(host.root.presentedViewController is PairingBatchSheet)
        #expect(await host.peer.accepted.isEmpty)
        try #require(await WatchTestSupport.eventually { await host.peer.declined == ["offer"] })
    }

    @Test func replacingAnApprovalCoverWaitsUntilThePairingOverlayCloses() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        environment.pairingBatches = rig.batches
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { root.dismantle(); rig.stop(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try #require(await WatchTestSupport.eventually { root.router.home != nil })
        let previousHome = root.router.home
        root.showSecurityNotice()
        try #require(await WatchTestSupport.eventually {
            root.presentedViewController?.viewIfLoaded?.window != nil && root.presentedViewController?.isBeingPresented == false
        })
        let approval = try #require(root.presentedViewController)
        try await rig.open(peer)
        await peer.send(PairingBatchTestsHelpers.snapshot("offer"))
        let id = try await rig.currentID("offer")
        try #require(await WatchTestSupport.eventually { approval.presentedViewController is PairingBatchSheet })
        environment.replaceFixtureClientForTesting(FixtureManagementClient())
        try #require(await WatchTestSupport.eventually { root.router.home !== previousHome })
        #expect(root.presentedViewController === approval)
        #expect(approval.presentedViewController is PairingBatchSheet)
        rig.batches.decline(id)
        try #require(await WatchTestSupport.eventually {
            root.presentedViewController != nil && root.presentedViewController !== approval
        })
    }

    @MainActor private final class Host {
        let root = UIViewController()
        let window: UIWindow
        let priorWindow: UIWindow?
        let rig = BatchTestRig()
        let peer = BatchTestPeer()
        var locked = false
        lazy var presentation = RootPairingBatchPresentation(batches: rig.batches, root: root) { [weak self] in
            self?.locked == false
        }

        init() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            priorWindow = scene.keyWindow
            window = UIWindow(windowScene: scene)
            root.view.backgroundColor = PaperPalette.paper
            window.rootViewController = root
            window.makeKeyAndVisible()
            presentation.start()
        }

        func offer(endsBy: Date = .distantFuture) async throws -> PairingBatchCoordinator.ID {
            try await rig.open(peer)
            await peer.send(PairingBatchTestsHelpers.snapshot("offer", endsBy: endsBy))
            return try await rig.currentID("offer")
        }

        func stop() {
            presentation.stop()
            rig.stop()
            window.isHidden = true
            window.rootViewController = nil
            priorWindow?.makeKey()
        }
    }
}
