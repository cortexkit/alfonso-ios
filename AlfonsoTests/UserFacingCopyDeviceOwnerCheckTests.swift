import Dispatch
import Testing
import SwiftUI
import UIKit
import LocalAuthentication
import Synchronization
@testable import Alfonso

struct UserFacingCopyDeviceOwnerCheckTests {
    @Test func detectionUsesOnlyAvailableBiometry() {
        #expect(DeviceOwnerCheck.current(context: CheckContext(.faceID)) == .faceID)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.touchID)) == .touchID)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.none)) == .passcode)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.faceID, available: false)) == .passcode)
        #expect(DeviceOwnerCheck.current(context: CheckContext(.touchID, available: false)) == .passcode)
    }

    @MainActor @Test func openingBellWithAWarmOwnerCheckDoesNotCreateAContext() async {
        let calledOnMain = Mutex([Bool]())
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
        let kind = Mutex(LABiometryType.faceID)
        let calledOnMain = Mutex([Bool]())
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
        let calls = Mutex(0)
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
        #expect(ApprovalUI.choiceLabel(SecretUseCard.permanentChoice, check: .passcode, inline: true)
            == "Allow until revoked, then verify it’s you")
        #expect(DeviceApprovalCardPresentation.firstAnswerLine
            == "The first time, this phone asks twice: once to let Alfonso approve here, once for this request.")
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

@MainActor @Suite(.serialized)
struct UserFacingCopyDeviceCheckRenderTests {
    @Test(arguments: [DeviceOwnerCheck.faceID, .touchID, .passcode])
    func secretCardUsesTheSameVerificationCopy(_ check: DeviceOwnerCheck) async throws {
        let expected = (button: "Verify it’s you to approve", cancelled: "Nothing was sent. Verifying it’s you didn’t complete.")
        let fixture = SecretSessionFixture()
        fixture.maker.signingRefusal = .authenticationRefused
        let expiry = Int64(Date().timeIntervalSince1970 * 1_000) + 600_000
        let statement = try SecretUseSamples.statement { $0["request_expires_at_ms"] = expiry }
        var object = try SecretUseSamples.recordObject(items: [(SecretUseSamples.firstID, statement)])
        object["expiresAtMs"] = expiry
        let record = try ElicitationRecord(wire: object)
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = store.secretUseModel(for: record)
        model.ownerCheck = check
        model.chosenDuration = .hour
        let window = try host(record: record, store: store)
        defer { window.isHidden = true }
        #expect(await WatchTestSupport.eventually {
            SecretUseSamples.accessibilityLabels(in: window).contains(expected.button)
        })
        await model.allow(record, store: store, computer: "Studio")
        #expect(model.notice == expected.cancelled)
        #expect(await WatchTestSupport.eventually {
            SecretUseSamples.accessibilityLabels(in: window).contains(expected.cancelled)
        })
        #expect(await fixture.vault.calls(.secretApprove).isEmpty)
    }

    @Test(arguments: [DeviceOwnerCheck.faceID, .touchID, .passcode])
    func settingsCardUsesTheSameVerificationCopy(_ check: DeviceOwnerCheck) async throws {
        let expected = (button: "Verify it’s you to approve", cancelled: "Nothing was approved. Verifying it’s you didn’t complete.")
        let harness = try await ConfigPlanCardTests.harness()
        let expiry = Int64(Date().timeIntervalSince1970 * 1_000) + 600_000
        let record = try ConfigPlanCardTests.show(ConfigConsentSamples.typedCard { $0["expiresAtMs"] = expiry }, in: harness)
        let model = harness.store.configPlanModel(for: record)
        model.ownerCheck = check
        harness.maker.signingRefusal = .authenticationRefused
        let window = try host(record: record, store: harness.store, clock: { harness.clock.date })
        defer { window.isHidden = true }
        #expect(await WatchTestSupport.eventually {
            SecretUseSamples.accessibilityLabels(in: window).contains(expected.button)
        })
        await harness.client.script(.consentGet, try ConfigPlanCardTests.served { $0["expiresAtMs"] = expiry })
        await model.approve(record, store: harness.store)
        #expect(model.notice == expected.cancelled)
        #expect(await WatchTestSupport.eventually {
            SecretUseSamples.accessibilityLabels(in: window).contains(expected.cancelled)
        })
        #expect(await harness.client.calls(.consentAnswer).isEmpty)
    }

    private func host(
        record: ElicitationRecord, store: ElicitationStore, clock: (() -> Date)? = nil
    ) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 1_900)
        window.rootViewController = ElicitationScreen(
            elicitationID: record.id, store: store, computerNames: ["Studio"], clock: clock,
            sceneState: .foregroundInactive,
            sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
        window.makeKeyAndVisible()
        return window
    }
}
