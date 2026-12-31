import Dispatch
import Testing
import SwiftUI
import UIKit
import LocalAuthentication
@testable import Alfonso
@testable import AlfonsoTestSupport

struct UserFacingCopyDeviceOwnerCheckTests {
    @Test func detectionUsesOnlyAvailableBiometry() {
        #expect(DeviceOwnerCheck.current(context: CheckContext(.faceID)) == .faceID)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.touchID)) == .touchID)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.none)) == .passcode)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.faceID, available: false)) == .passcode)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.touchID, available: false)) == .passcode)
    }

    @MainActor @Test func openingBellWithAWarmOwnerCheckDoesNotCreateAContext() async {
        let calledOnMain = LockedValue([Bool]())
        let cache = DeviceOwnerCheck.Cache(makeContext: {
            calledOnMain.withLock { $0.append(Thread.isMainThread) }
            return CheckContext(.faceID)
        })
        await DeviceOwnerCheck.$testCache.withValue(cache) {
            await DeviceOwnerCheck.refresh()?.value
            #expect(calledOnMain.withLock { $0 } == [false])

            let approvals = DeviceApprovalModel.shared
            let previous = approvals.actionKey
            approvals.actionKey = .successorRequired
            defer { approvals.actionKey = previous }
            let environment = AppEnvironment(managementClient: ProjectsFixtureClient(), transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            let model = AttentionModel()
            model.tab = .all
            let bell = AttentionSheetController(model: model, environment: environment,
                                                activity: UserActivityMonitor(), sceneState: .foregroundActive)
            bell.loadViewIfNeeded()
            bell.topViewController?.loadViewIfNeeded()
            #expect(bell.topViewController is AttentionListController)
            #expect(environment.hasDeviceApprovalCenterForTesting)
            #expect(environment.deviceApprovalScreen.keyPresentation?.title == "This phone can't approve")
            #expect(calledOnMain.withLock { $0 } == [false])
        }
    }

    @MainActor @Test func refreshReplacesCachedWordingOffTheMainThread() async {
        let kind = LockedValue(LABiometryType.faceID)
        let calledOnMain = LockedValue([Bool]())
        let cache = DeviceOwnerCheck.Cache(makeContext: {
            calledOnMain.withLock { $0.append(Thread.isMainThread) }
            return CheckContext(kind.withLock { $0 })
        })
        await cache.refresh()?.value
        #expect(cache.current() == .faceID)
        kind.withLock { $0 = .touchID }
        #expect(cache.current() == .faceID)
        await cache.refresh()?.value
        #expect(cache.current() == .touchID)
        #expect(calledOnMain.withLock { $0 } == [false, false])
    }

    @MainActor @Test func activationRechecksAfterAnOverlappingLaunchProbe() async throws {
        let launchStarted = AsyncStream<Void>.makeStream()
        defer { launchStarted.continuation.finish() }
        let finishLaunch = DispatchSemaphore(value: 0)
        let calls = LockedValue(0)
        let cache = DeviceOwnerCheck.Cache(makeContext: {
            let call = calls.withLock { $0 += 1; return $0 }
            if call == 1 {
                launchStarted.continuation.yield()
                _ = finishLaunch.wait(timeout: .now() + .seconds(3))
                return CheckContext(.none)
            }
            return CheckContext(.faceID)
        })
        let probing = try #require(cache.refresh())
        for await _ in launchStarted.stream { break }
        #expect(cache.refresh() == nil)
        finishLaunch.signal()
        await probing.value
        #expect(calls.withLock { $0 } == 2)
        #expect(cache.current() == .faceID)
    }

    @MainActor @Test func verificationCopyDoesNotNameTheMechanism() {
        #expect(SecretsViewModel.deleteLine(.cancelled, name: "key", computer: "Studio")
            == "Nothing was deleted. Verifying it’s you didn’t complete.")
        #expect(CommandWording.biometricDeclined == "The command didn’t run. Verifying it’s you didn’t complete.")
        #expect(SecretSigningKeyState.authenticationRefused.sentence
            == "Nothing changed. Verifying it’s you didn’t complete.")
        #expect(SecretsScreen.deleteQuestion(computer: "Studio")
            == "Studio removes it for good, with every grant on it. This phone asks you to verify it’s you.")
        #expect(VerificationWords.accessibilityLabel(for: "Allow until revoked", symbol: DeviceOwnerCheck.passcode.symbol)
            == "Allow until revoked, then verify it’s you")
        #expect(DeviceApprovalCardPresentation.firstAnswerLine
            == "The first time, this phone asks twice: once to let Alfonso approve here, once for this request.")
    }

    @MainActor @Test(arguments: ["faceid", "touchid", "lock", "gear"])
    func checkSymbolsChangeOnlyTheSpokenAction(symbol: String) {
        let spoken = symbol == "gear" ? "Save" : "Save, then verify it’s you"
        let paper = PaperButton("Save", symbol: symbol) {}
        let approval = ApprovalUI.capsule("Save", symbol: symbol, traits: UITraitCollection(), kind: .primary) {}
        let device = DeviceApprovalCapsule("Save", destructive: false, symbol: symbol) {}
        let configuration = ConfigurationViews.button("Save", primary: true, symbol: symbol) {}
        let menu = ConnectionPage.toolMenuAction("Save", symbol: symbol) {}

        func drawnText(_ view: UIView) -> [String] {
            guard !view.isHidden else { return [] }
            return [(view as? UILabel)?.text].compactMap { $0 } + view.subviews.flatMap(drawnText)
        }
        #expect(drawnText(paper) == ["Save"])
        #expect(drawnText(approval) == ["Save"])
        #expect(device.title(for: .normal) == "Save")
        #expect(configuration.configuration?.title == "Save")
        #expect(menu.title == "Save" && menu.subtitle == nil)
        for label in [paper.accessibilityLabel, approval.accessibilityLabel, device.accessibilityLabel,
                      configuration.accessibilityLabel, menu.accessibilityLabel] {
            #expect(label == spoken)
        }

        paper.note = "On this phone"
        #expect(paper.accessibilityLabel == "\(spoken), On this phone")
        let spokenDelete = symbol == "gear" ? "Delete" : "Delete, then verify it’s you"
        paper.title = "Delete"
        #expect(paper.accessibilityLabel == "\(spokenDelete), On this phone")
        paper.note = nil
        #expect(paper.accessibilityLabel == spokenDelete)
    }

    @Test func checkNamesAndSymbols() {
        #expect(DeviceOwnerCheck.faceID.name == "Face ID")
        #expect(DeviceOwnerCheck.faceID.symbol == "faceid")
        #expect(DeviceOwnerCheck.touchID.name == "Touch ID")
        #expect(DeviceOwnerCheck.touchID.symbol == "touchid")
        #expect(DeviceOwnerCheck.passcode.name == "your passcode")
        #expect(DeviceOwnerCheck.passcode.symbol == "lock")
    }
}

private final class CheckContext: LAContext {
    private let kind: LABiometryType
    private let available: Bool

    init(_ kind: LABiometryType, available: Bool = true) {
        self.kind = kind
        self.available = available
        super.init()
    }

    override var biometryType: LABiometryType { kind }

    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
        available
    }
}
