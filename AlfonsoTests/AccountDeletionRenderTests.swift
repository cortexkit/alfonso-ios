import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct AccountDeletionRenderTests {
    @Test func waitingAndSignedOutScreens() async throws {
        guard let pictures = try TestRenders.folder("") else { return }
        let (_, gate, center) = try await Self.waitingCenter()
        defer { center.reset() }
        let account = try Self.approvalScreen()
        try await draw("06-waiting-settings", page: settings(account, center: center), into: pictures)
        try await draw("06-waiting-settings-dark", page: settings(account, center: center), style: .dark, into: pictures)

        // Each of these pages has an app of its own, and the last app made is the
        // one that says "Deletion cancelled."
        try await draw("09-phone-without-computer", page: AccountDeletionTests.pairingPage(center: center, gate: gate), into: pictures)
        try await draw("09-phone-without-computer-dark", page: AccountDeletionTests.pairingPage(center: center, gate: gate),
                       style: .dark, into: pictures)

        let environment = AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true), accountDeletion: center, deletionGate: gate)
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "account-deletion-render")))
        model.order = .newestFirst
        model.tab = .approvals
        let bell = AttentionSheetController(model: model, environment: environment,
            activity: UserActivityMonitor(), sceneState: .foregroundActive, account: account)
        try await draw("07-bell", page: settings(account, center: center), into: pictures) { page in
            await withCheckedContinuation { continuation in
                page.present(bell, animated: false) { continuation.resume() }
            }
        }

        let response = try AccountDeletionVectors.sample("enroll-deletion-pending").http()
        let refusal = try #require(FedPushServiceRefusal.classify(statusCode: response.status, body: response.body))
        let flow = PairingFlowModel(enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), stateStore: InMemoryPairingStateStore(paired: false),
            deviceName: "Harbor")
        flow.continueFromWelcome()
        let login = LoginModel(pendingStorage: EnrollFlowHarness.storage())
        login.setFixtureStep(.code(email: "person@example.com"), message: .failure(.init(refusal, while: .enroll)))
        try await draw("08-join-refused", page: PairingSignInController(model: flow, login: login), into: pictures)

        try await draw("10-deleted", page: AccountDeletedPage(signIn: {}), into: pictures)

        try await draw("11-cancelled-toast", page: settings(account, center: center, showsDeletionRequest: true), into: pictures) { page in
            await center.cancel()
            let host = ToastHostView(toasts: environment.toasts, onOpen: { _ in })
            host.frame = page.view.bounds
            page.view.addSubview(host)
        }
        try #require(environment.toasts.current?.text == "Deletion cancelled.")
    }

    private static func waitingCenter() async throws -> (AccountClient, AccountDeletionGate, AccountDeletionCenter) {
        let pending = try AccountDeletionVectors.sample("device-read-pending").http()
        let cancel = try AccountDeletionVectors.sample("device-cancel-pending").http()
        let gate = try AccountDeletionVectors.gate()
        // The markup is drawn with the approved date, in the simulator's time zone.
        func milliseconds(_ day: Int) -> String {
            let date = Calendar(identifier: .gregorian).date(from: .init(year: 2026, month: 12, day: day, hour: 20, minute: 40))!
            return String(Int64(date.timeIntervalSince1970 * 1_000))
        }
        let body = String(decoding: pending.body, as: UTF8.self)
            .replacingOccurrences(of: "\"coverage_incomplete\"", with: "null")
            .replacingOccurrences(of: "1800000000000", with: milliseconds(7))
            .replacingOccurrences(of: "1800172800000", with: milliseconds(9))
        let renderRead = EnrollFlowSamples.Case(name: pending.name, method: pending.method, path: pending.path,
            authorization: nil, requestBody: nil, status: pending.status, headers: pending.headers, body: Data(body.utf8))
        let (client, _) = AccountDeletionVectors.client(gate: gate, cases: Array(repeating: renderRead, count: 6) + [cancel])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        await center.refresh()
        try #require(center.presentation?.starts == "Deletion starts Wed, Dec 9 at 20:40.")
        return (client, gate, center)
    }

    static func approvalScreen() throws -> DeviceApprovalScreenModel {
        let center = DeviceApprovalHarness.center(service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        return DeviceApprovalScreenModel(center: center)
    }

    func settings(_ approval: DeviceApprovalScreenModel, center: AccountDeletionCenter? = nil,
                  showsDeletionRequest: Bool = false, email: String = "person@example.com") -> SettingsPage {
        SettingsPage(content: .init(email: email, phoneName: "Harbor",
                     build: appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:]), storageTotal: "412 MB"),
                     phoneRemoval: RemoveThisPhoneRow(screen: approval, style: .settingsCard), accountDeletion: center,
                     showsDeletionRequest: showsDeletionRequest)
    }

    func draw(_ name: String, page: UIViewController, style: UIUserInterfaceStyle = .light,
              category: UIContentSizeCategory = .large, into folder: URL,
              prepare: (UIViewController) async throws -> Void = { _ in }) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        page.view.frame = window.bounds
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        try await prepare(page)
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        var drawn = false
        let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drawn, "UIKit did not draw \(name)")
        try bytes.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
