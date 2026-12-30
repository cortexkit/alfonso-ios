import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A device that asks to join the account before this phone has a computer.
@MainActor struct ApprovalsBeforePairingTests {
    @MainActor private final class Rig {
        var waiting: [DeviceApprovalSubject] = []
        var taps: [NotificationTapRouting] = []
        var canShow = true
        var reads = 0
        var shown: [DeviceApprovalPushOpening] = []
        /// What happens while the account's list is being read.
        var whileReading: () -> Void = {}

        lazy var approvals = ApprovalsBeforePairing(work: .init(
            refresh: { [unowned self] in
                reads += 1
                whileReading()
            },
            waiting: { [unowned self] in waiting }, takeTaps: { [unowned self] in defer { taps = [] }; return taps },
            canShow: { [unowned self] in canShow }, show: { [unowned self] in shown.append($0) }))

        var shownIDs: [String] {
            shown.map { if case let .verified(cardID) = $0.phase { cardID?.operationID ?? "none" } else { "unverified" } }
        }
    }

    private static func request(_ id: String, notice: String = "01ARZ3NDEKTSV4RRFFQ69G5FAX") throws -> DeviceApprovalSubject {
        .enrollment(.init(view: try DeviceApprovalScreenSamples.enrollmentView { $0["enrollment_id"] = id }, noticeID: notice, isThisPhone: false))
    }

    private static let first = "01ARZ3NDEKTSV4RRFFQ69G5FA1", second = "01ARZ3NDEKTSV4RRFFQ69G5FA2"

    @Test func eachRequestOpensOnceUntilThePersonComesBack() async throws {
        let rig = Rig()
        await rig.approvals.look()
        #expect(rig.reads == 1 && rig.shown.isEmpty)
        rig.waiting = [try Self.request(Self.first), try Self.request(Self.second, notice: "01ARZ3NDEKTSV4RRFFQ69G5FAY")]
        for _ in 0..<3 { await rig.approvals.look() }
        #expect(rig.shownIDs == [Self.first, Self.second])
        rig.approvals.enteredBackground()
        await rig.approvals.look()
        #expect(rig.shownIDs == [Self.first, Self.second, Self.first])
    }

    @Test func aTappedAlertOpensItsOwnRequestAgain() async throws {
        let rig = Rig()
        let notice = "01ARZ3NDEKTSV4RRFFQ69G5FAY"
        rig.waiting = [try Self.request(Self.first), try Self.request(Self.second, notice: notice)]
        for _ in 0..<2 { await rig.approvals.look() }
        let alert = Data(#"{"aps":{"alert":"A security action is waiting for review"},"kind":"device-approval-v1","notice_id":"\#(notice)"}"#.utf8)
        rig.taps = [.init(claim: .securityNotice(try DeviceApprovalPush(json: alert)))]
        await rig.approvals.look()
        #expect(rig.shownIDs == [Self.first, Self.second, Self.second])
        #expect(rig.taps.isEmpty)
    }

    @Test func nothingIsReadOrShownBehindAnotherPage() async throws {
        let rig = Rig()
        rig.waiting = [try Self.request(Self.first)]
        rig.canShow = false
        await rig.approvals.look()
        #expect(rig.reads == 0 && rig.shown.isEmpty)
        rig.canShow = true
        rig.whileReading = { rig.canShow = false }
        await rig.approvals.look()
        #expect(rig.reads == 1 && rig.shown.isEmpty)
    }

    /// The whole way through the app's root, which stands on the pairing page.
    @Test func theRequestStandsOverThePairingPage() async throws {
        try await withOwnStoresInUse { try await showOverPairing() }
    }

    private func showOverPairing() async throws {
        let environment = AppEnvironment(managementClient: ProjectsFixtureClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore())
        environment.deviceApprovalScreen.model.replaceEnrollments([try DeviceApprovalScreenSamples.enrollmentView()])
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive,
                                      pushReport: PushRegistrationReport())
        root.isOnAccount = { true }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { root }) { _, _ in
            try await readTestProgress("the request didn't open") { root.presentedViewController is DeviceApprovalOpeningSheet }
            #expect(root.currentCover == .securityNotice && root.router.home == nil)
            root.dismiss(animated: false)
        }
    }
}
