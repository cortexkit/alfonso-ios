#if DEBUG
import Security
import UIKit

@MainActor
final class SecretsLaunchFixture: UIViewController {
    static let argument = "-secrets-profile-fixture"
    static let typingArgument = "-secrets-typing-fixture"
    static let swipeArgument = "-secrets-swipe-fixture"
    static let contentLabel = "Secret 001"
    static let clock = Date(timeIntervalSince1970: 1_700_000_000)
    private var started = false

    static func model() -> SecretsViewModel {
        let now = clock
        let session = SecretVaultSession(client: OfflineVault(), keyStore: offlineKeyStore,
            deviceFingerprint: { nil }, clock: { now }, pairedComputers: { [] })
        let home = SecretsHomeModel.fixed(session: session, memberID: "fixture", computerName: "Studio")
        let entries = (1...100).map {
            SecretListEntry(name: String(format: "Secret %03d", $0), kind: "agent_api_key",
                incarnation: String(format: "%032d", $0), state: "active",
                scope: .apiKey(host: "api.example.com", pathPrefix: "/v1", location: "authorization_bearer"),
                grants: [])
        }
        return SecretsViewModel(fixtureHome: home, entries: entries)
    }

    static var offlineKeyStore: SecretPhoneKeyStore {
        .init(keychain: OfflineKeychain(), maker: OfflineApprovalKeyMaker(),
              derivePublicKey: { try? SecretSoftwareSigner(seed: $0).publicKeyX963() })
    }

    static func swipePage() -> UIViewController { SecretEntrySwipeFixture() }

    static func typingPage() -> UIViewController {
        weak var page: SecretsScreen?
        let screen = SecretsScreen(model: model(), onAddActionChanged: { action in
            page?.navigationItem.rightBarButtonItem = action.map { open in
                UIBarButtonItem(title: "Add a secret", primaryAction: UIAction { _ in open() })
            }
        }, sceneState: .foregroundInactive, observesScene: false)
        page = screen
        return SecretsScreen.navigation(screen)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window) }
    }

    private func measure(in window: UIWindow) async {
        let url = URL.documentsDirectory.appendingPathComponent("secrets-profile.txt")
        do {
            var lines: [String] = []
            for index in 1...5 {
                let model = Self.model()
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: Self.contentLabel) {
                    let page = SecretsScreen.navigation(SecretsScreen(model: model, sceneState: .foregroundInactive,
                        clock: MenuPageClock(now: { Self.clock }), observesScene: false))
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                lines.append("secrets open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                if index < 5 {
                    await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
                }
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(15)
            try? "\(error)\nVisible labels: \(labels)".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private struct OfflineVault: ManagementClient {
        func isOperationAvailable(_ method: String) async -> Bool { false }
        func call(method: String, params: [String: any Sendable]) async throws -> Data { throw CancellationError() }
    }

    private struct OfflineKeychain: SecretKeychain {
        func read(service: String, account: String) throws(SecretFault) -> Data? {
            throw .signingKeyUnavailable(.unavailableOnSimulator)
        }
        func addIfAbsent(_ data: Data, service: String, account: String) -> OSStatus { errSecNotAvailable }
    }

    private struct OfflineApprovalKeyMaker: SecretApprovalKeyMaker {
        func makeKey() throws(SecretFault) -> (keyData: Data, publicKey: Data) {
            let seed = Data(repeating: 7, count: 32)
            return (seed, try SecretSoftwareSigner(seed: seed).publicKeyX963())
        }

        func signer(keyData: Data, publicKey: Data) -> any SecretApprovalSigner { OfflineSigner(seed: keyData) }
    }

    private struct OfflineSigner: SecretApprovalSigner {
        let seed: Data

        func publicKeyX963() throws(SecretFault) -> Data {
            try SecretSoftwareSigner(seed: seed).publicKeyX963()
        }

        func sign(_ bytes: Data, reason: String) async throws(SecretFault) -> Data {
            try await SecretSoftwareSigner(seed: seed).sign(bytes, reason: reason)
        }
    }
}

/// Holds the dismissed sheet's native fields so a simulator swipe can prove
/// they were emptied, not just removed from the window.
private final class SecretEntrySwipeFixture: UIViewController {
    private var started = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let session = SecretsLaunchFixture.model().session else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        let model = SecretEntryModel(session: session, computerName: "Studio")
        model.kind = .siteLogin
        model.apiKey = "example-key"
        model.password = "example-password"
        model.otpauth = "example-code"
        let sheet = SecretEntryScreen(model: model, shield: .never)
        present(sheet, animated: false) {
            Task { [weak self] in await self?.recordDismissal(of: sheet, model: model) }
        }
    }

    private func recordDismissal(of sheet: SecretEntryScreen, model: SecretEntryModel) async {
        func secureFields(in view: UIView) -> [UITextField] {
            if let field = view as? UITextField, field.isSecureTextEntry { return [field] }
            return view.subviews.flatMap { secureFields(in: $0) }
        }
        let url = URL.documentsDirectory.appendingPathComponent("secrets-swipe.txt")
        let fields = secureFields(in: sheet.view)
        let mounted = fields.count == 2 && fields.allSatisfy { $0.text?.isEmpty == false }
        try? "ready: \(mounted)\n".write(to: url, atomically: true, encoding: .utf8)
        for _ in 0..<200 where presentedViewController != nil { try? await Task.sleep(for: .milliseconds(100)) }
        let dismissed = presentedViewController == nil && sheet.view.window == nil
        let wipedModel = model.apiKey.isEmpty && model.password.isEmpty && model.otpauth.isEmpty
        let wipedFields = fields.allSatisfy { $0.text?.isEmpty != false }
        let result = "mounted: \(mounted)\ndismissed: \(dismissed)\nmodel wiped: \(wipedModel)\nfields wiped: \(wipedFields)\n"
        try? result.write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
