#if DEBUG
import SubcFed
import UIKit

/// Measures static approval surfaces with a model that cannot call an account or access a key.
final class DeviceApprovalLaunchFixture: UIViewController {
    static let argument = "-device-approval-profile-fixture"
    static let codeArgument = "-device-approval-code-fixture"
    static let forgetKeyArgument = "-device-approval-forget-key-fixture"

    private enum Surface: String {
        case bell, settings, notice, joining

        var contentLabel: String {
            switch self {
            case .bell: "Approve"
            case .settings: DeviceApprovalRemovePhonePresentation.rowTitle
            case .notice: DeviceApprovalOpeningPresentation.unavailable
            case .joining: "Your account is changing its settings"
            }
        }
    }

    private let surface: Surface
    private let hold: Bool
    private let codeFixture: DeviceApprovalConfirmation?
    private let forgetKeyFixture: Bool
    private var started = false
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A computer that asked to join twelve minutes before `now`, for the bell
    /// of a phone that has no approval key yet.
    private static let join = """
        {"access_ready":false,"account":"01ARZ3NDEKTSV4RRFFQ69G5FAV","activate_after_ms":"1800169200000",\
        "automatic_hold":null,"created_at_ms":"1799999280000",\
        "device_id":"8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a","device_name":"Office computer",\
        "ed25519_pubkey_hex":"8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394",\
        "enrollment_id":"01ARZ3NDEKTSV4RRFFQ69G5FAW",\
        "fingerprint":"8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9",\
        "installation_acknowledged":false,"platform":"linux","predecessor":null,"projection_failure":null,\
        "roster":"rendezvous","signin_method":"email","state":"pending","state_version":"1",\
        "x25519_pubkey_hex":"8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"}
        """

    init(arguments: [String]) {
        surface = arguments.firstIndex(of: Self.argument)
            .flatMap { arguments.dropFirst($0 + 1).first }
            .flatMap(Surface.init(rawValue:)) ?? .bell
        hold = arguments.contains("-device-approval-profile-hold")
        forgetKeyFixture = arguments.contains(Self.forgetKeyArgument)
        codeFixture = arguments.firstIndex(of: Self.codeArgument)
            .flatMap { arguments.dropFirst($0 + 1).first }
            .flatMap { Data(base64Encoded: $0) }
            .flatMap { try? DeviceApprovalEnrollmentView(json: $0) }
            .flatMap { DeviceApprovalConfirmation.make(.enrollment(.init(view: $0, noticeID: nil, isThisPhone: false)), action: .approve) }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        if forgetKeyFixture {
            let status = UILabel()
            status.text = "Forget callback not called"
            status.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(status)
            NSLayoutConstraint.activate([
                status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                status.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 28),
            ])
            JoiningApprovalScreen.forgetKeyConfirmation { status.text = "Forget callback called" }
                .present(from: self, animated: false)
            return
        }
        if let codeFixture {
            let page = DeviceApprovalCodeCheckSheet(confirmation: codeFixture, confirm: { _ in }, other: {})
            present(page, animated: false)
            return
        }
        Task { await run(in: window) }
    }

    private func run(in window: UIWindow) async {
        let output = URL.documentsDirectory.appendingPathComponent("device-approval-profile-\(surface.rawValue).txt")
        let model = DeviceApprovalModel()
        model.actionKey = .setupNeeded
        if let join = try? DeviceApprovalEnrollmentView(json: Data(Self.join.utf8)) { model.replaceEnrollments([join]) }
        model.pushOpening = .init(kind: "device-approval-v1", noticeID: "fixture", phase: .unavailable)
        let isolated = BlockedApprovalDependencies()
        let center = DeviceApprovalCenter(model: model, calls: .init(transport: isolated, bearer: { nil }),
            signer: isolated, keys: isolated, identity: { throw DeviceApprovalTransportError.notSent },
            forgetTapKey: {}, connectControl: { throw DeviceApprovalTransportError.notSent })
        let screen = DeviceApprovalScreenModel(center: center)
        var lines: [String] = []
        do {
            for index in 1...5 {
                let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: surface.contentLabel) {
                    let page = makePage(screen)
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                lines.append("\(surface.rawValue) open \(index): content \(measurement.contentShows * 1_000) ms; longest iteration \(measurement.longestIteration * 1_000) ms")
                if !hold || index < 5 {
                    await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
                }
            }
        } catch {
            lines.append("\(error)")
        }
        try? lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
    }

    private func makePage(_ screen: DeviceApprovalScreenModel) -> UIViewController {
        switch surface {
        case .bell:
            let fixtureTime = now
            return AttentionListController(model: AttentionModel(), account: .init(count: { screen.shownCount }, makeScreen: { screen }),
                clock: .init(now: { fixtureTime }, sleep: { try await Task.sleep(for: $0) }), open: { _ in }, openAgent: { _ in })
        case .settings:
            return RemoveThisPhoneRow(screen: screen)
        case .notice:
            return DeviceApprovalOpeningSheet(screen: screen, close: {})
        case .joining:
            return JoiningApprovalScreen(presentation: .preparing(retryAt: now.addingTimeInterval(60), clock: .init(now: now)))
        }
    }

    private struct BlockedApprovalDependencies: DeviceApprovalSigning, DeviceApprovalActionKeyStoring, DeviceApprovalTransport {
        func load() throws -> DeviceApprovalStoredActionKey? { nil }
        func save(_ key: DeviceApprovalStoredActionKey) throws { throw DeviceApprovalTransportError.notSent }
        func delete() throws { throw DeviceApprovalTransportError.notSent }
        func createActionKey() throws -> DeviceApprovalActionKey { throw DeviceApprovalTransportError.notSent }
        func restoreActionKey(dataRepresentation: Data) throws -> DeviceApprovalActionKey { throw DeviceApprovalTransportError.notSent }
        func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, reason: String) async throws -> DeviceApprovalDecisionRequest {
            throw DeviceApprovalTransportError.notSent
        }
        func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, check: DeviceApprovalCheck) async throws -> DeviceApprovalDecisionRequest {
            throw DeviceApprovalTransportError.notSent
        }
        func signWithDeviceKey(_ decision: DeviceApprovalDecision, reason: String) async throws -> DeviceApprovalDecisionRequest {
            throw DeviceApprovalTransportError.notSent
        }
        func exchange(method: String, path: String, body: Data?, bearer: String?, provesAccountKey: Bool) async throws -> (body: Data, status: Int) {
            throw DeviceApprovalTransportError.notSent
        }
    }
}
#endif
