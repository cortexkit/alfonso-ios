#if DEBUG
import SubcFed
import UIKit

/// Opens synthetic pairing screens without a saved account or a pairing transport.
@MainActor
final class PairingLaunchFixture: UIViewController {
    static let argument = "-pairing-profile-fixture"

    enum Surface: String, CaseIterable {
        case welcome, email, code, enrolling, emailFailed, notificationWarning, signedIn, preparing
        case computers, noComputers, accountFailed, paired, revoked
        case scan, scanDenied, scanAsking, scanPreview, checking, refused, sameName, dialing
        case words, provingWords, confirming, saving, qrPaired, prove, cannotProve, proved, proofDeclined, failed, cancelled
        case remoteEmpty, connecting, compare, waiting, mismatch, retry, checkAgain, noAction, remoteSaving
        case remoteInstructions, addComputer, addComputerEmpty, addComputerFailed

        static let profiled: [Self] = [.welcome, .email, .computers, .scan, .remoteInstructions, .compare, .addComputer, .paired, .revoked]

        @MainActor var contentLabel: String? {
            switch self {
            case .welcome: PairingFlowModel.welcomeTagline
            case .email: "Email me a code"
            case .computers: "Or confirm on another computer"
            case .remoteInstructions: "Confirm on another computer"
            case .scan: "This device has no camera Alfonso can use. Copy and paste the code instead."
            case .compare: "Compare the codes"
            case .addComputer: "On your account"
            case .paired: "This phone and Studio now trust each other. The questions for you are on the way."
            case .revoked: PairingFlowModel.revokedMessage
            default: nil
            }
        }
    }

    private let surface: Surface
    private let hold: Bool
    private var started = false

    init(arguments: [String]) {
        surface = arguments.firstIndex(of: Self.argument)
            .flatMap { arguments.dropFirst($0 + 1).first }.flatMap(Surface.init(rawValue:)) ?? .welcome
        hold = arguments.contains("-pairing-profile-hold")
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = PaperPalette.paper
        if let label = surface.contentLabel {
            Task { await measure(label: label, in: window) }
        } else {
            open()
        }
    }

    private func open() {
        let page = Self.make(surface)
        page.modalPresentationStyle = .fullScreen
        present(page, animated: false)
    }

    private func measure(label: String, in window: UIWindow) async {
        let output = URL.documentsDirectory.appendingPathComponent("pairing-profile-\(surface.rawValue).txt")
        var lines: [String] = []
        do {
            for index in 1...5 {
                let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: label) { self.open() }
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

    static func make(_ surface: Surface) -> UIViewController {
        let environment = environment(login(surface))
        switch surface {
        case .welcome, .paired, .revoked, .email, .code, .enrolling, .emailFailed, .notificationWarning, .signedIn, .preparing,
             .computers, .noComputers, .accountFailed:
            let state: PairingFlowModel.State = switch surface {
            case .welcome: .welcome
            case .paired: .paired
            case .revoked: .revoked
            case .computers, .noComputers, .accountFailed: .pairComputer
            default: .signIn
            }
            return PairingFlowController(model: flow(state, environment: environment), environment: environment,
                sceneState: .foregroundInactive, openDiagnostics: {}, lookAround: {}, fixtureComputers: computers(surface))
        case .addComputer, .addComputerEmpty, .addComputerFailed:
            return AddComputerSheet(environment: environment, fixtureComputers: computers(surface))
        case .remoteInstructions:
            return RemotePairingInstructions(target: remoteTarget(), model: remote(.remoteEmpty), phoneFingerprint: fingerprint)
        case .remoteEmpty, .connecting, .compare, .waiting, .mismatch, .retry, .checkAgain, .noAction, .remoteSaving:
            return RemotePairingScreen(model: remote(surface), onGranted: {})
        default:
            let camera: CameraAccess = switch surface {
            case .scanDenied: .denied
            case .scanAsking: .notAsked
            default: .allowed
            }
            return QRPairingController(model: qr(surface), fixtureCamera: camera, fixturePreview: surface == .scanPreview)
        }
    }

    static let phoneKey = String(repeating: "1", count: 64)
    static let fingerprint = "aa:bb:cc:dd"
    static let studio = AccountComputer(key: String(repeating: "3", count: 64), name: "Studio", online: true)
    static let words = ["cable", "fern", "orbit", "stone"]
    static let refused = "That code isn't from a computer on your account."
    static let failed = "Couldn't connect to Studio. It may have closed its pairing window."

    static func environment(_ login: LoginModel? = nil) -> AppEnvironment {
        AppEnvironment(managementClient: FixtureManagementClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(), loginModel: login)
    }

    static func flow(_ state: PairingFlowModel.State, environment: AppEnvironment) -> PairingFlowModel {
        let model = PairingFlowModel(enrollmentService: environment.enrollmentService,
            localNetworkWarmer: environment.localNetworkWarmer, stateStore: environment.pairingStateStore,
            deviceName: "Robin's phone")
        model.setFixtureState(state, name: state == .paired ? studio.name : nil)
        return model
    }

    static func login(_ surface: Surface) -> LoginModel {
        let blocked = URLSessionConfiguration.ephemeral
        blocked.protocolClasses = [PairingFixtureBlockedURLProtocol.self]
        let login = LoginModel(client: AccountClient(session: URLSession(configuration: blocked)),
            pendingStorage: .init(file: .init(url: URL.documentsDirectory.appendingPathComponent(UUID().uuidString)),
                                  tokens: .init(account: "pairing-fixture")))
        switch surface {
        case .code: login.setFixtureStep(.code(email: "you@example.com"))
        case .enrolling: login.setFixtureStep(.enrolling)
        case .emailFailed:
            login.email = "you@example.com"
            login.setFixtureStep(.email, message: .failure(.init(EnrollmentError.refused(code: "rate_limited", message: "Try again later."), while: .sendCode)))
        case .notificationWarning:
            login.setFixtureStep(.done, warning: .init(EnrollmentError.server("No notification token"), while: .setUpNotifications))
        case .signedIn: login.setFixtureStep(.done)
        case .preparing: login.setFixtureStep(.accountPreparing)
        default: break
        }
        return login
    }

    static func computers(_ surface: Surface, extraRows: Int = 0, remoteAvailable: Bool = true) -> PairingComputerList.Fixture {
        let failed = surface == .accountFailed || surface == .addComputerFailed
        let empty = surface == .noComputers || surface == .addComputerEmpty
        let rows = [row(studio), row(.init(key: String(repeating: "4", count: 64), name: "Workshop", online: false))] +
            (0..<extraRows).map { row(.init(key: String(format: "%064x", $0 + 1), name: "Computer \($0 + 1)", online: true)) }
        let account = AddComputerModel {
            if failed { throw URLError(.notConnectedToInternet) }
            if empty { return [] }
            return rows
        }
        return .init(account: account, remotePairing: remoteAvailable ? remote(.remoteEmpty) : nil)
    }

    nonisolated private static func row(_ computer: AccountComputer) -> RdvRegistryRow {
        RdvRegistryRow(x25519PubkeyHex: computer.key, ed25519PubkeyHex: String(repeating: "f", count: 64),
            name: computer.name, platform: "linux", candidates: [], lastSeenMs: "1", online: computer.online,
            reenrolledAfterTombstone: false, capabilities: ["fed-serve"])
    }

    static func remoteTarget() -> RemotePairingTarget { .init(computer: studio, registryRow: row(studio)) }

    static func qr(_ surface: Surface) -> QRPairingModel {
        let computer = QRPairingModel.Computer(key: studio.key, computerName: studio.name, token: UUID())
        var proving = computer
        proving.proving = true
        let step: QRPairingModel.Step = switch surface {
        case .checking: .checking
        case .refused: .refused(refused)
        case .sameName: .sameName(computer)
        case .dialing: .dialing(computer)
        case .words: .words(computer, words)
        case .provingWords: .words(proving, words)
        case .confirming: .confirming(computer, words)
        case .saving: .saving(computer)
        case .qrPaired: .paired(computer)
        case .prove: .prove(proving)
        case .cannotProve: .cannotProve(proving)
        case .proved: .proved(proving)
        case .proofDeclined: .proofDeclined(proving)
        case .failed: .failed(failed)
        case .cancelled: .cancelled
        default: .scanning
        }
        let model = QRPairingModel(dialer: BlockedDialer(), accountRows: { [] }, paired: { [] }, save: { _ in }, appAttestSupported: false)
        model.setFixtureStep(step)
        return model
    }

    static func remote(_ surface: Surface) -> RemotePairingModel {
        let step: RemotePairingModel.Step? = switch surface {
        case .connecting: .connecting(studio.name)
        case .compare: .compare(code: "123 456", target: studio.name, confirmer: "Workshop")
        case .waiting: .waiting(target: studio.name, confirmer: "Workshop")
        case .mismatch: .message(.mismatch)
        case .retry: .message(.notGranted(studio.name))
        case .checkAgain: .message(.answerLost(studio.name))
        case .noAction: .message(.failure(.refused(code: "fed_not_allowed"), target: studio.name)!)
        case .remoteSaving: .saving
        default: nil
        }
        let model = RemotePairingModel(owner: .init(dialer: BlockedDialer()), hints: .init(read: { nil }, write: { _ in })) { _ in }
        model.setFixtureStep(step)
        return model
    }

    private struct BlockedDialer: QRPairingDialer, RemotePairingDialer {
        nonisolated func dial(_ code: FedPairingQR) async throws -> any QRPairingAttempt { throw URLError(.notConnectedToInternet) }
        func pair(_ target: RdvRegistryRow) async throws -> any RemotePairingAttempt { throw FedRemotePairingError.unavailable }
        func hasReceipt() async throws -> Bool { false }
        func checkStatus() async throws -> RemotePairingOutcome { .notGranted }
        func cancelOperation() async {}
    }
}

private final class PairingFixtureBlockedURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif
