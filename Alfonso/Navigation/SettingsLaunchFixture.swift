#if DEBUG
import UIKit

/// Opens the static Settings fixtures through the same presentation path before
/// and after their UIKit port, and records five first-content measurements.
@MainActor
final class SettingsLaunchFixture: UIViewController {
    static let argument = "-settings-profile-fixture"
    static let staticArgument = "-settings-static-fixture"

    enum Surface: String, CaseIterable {
        case settings, lookAndFeel, appPermissions, diagnostics

        var contentLabel: String {
            switch self {
            case .settings: "Look & Feel"
            case .lookAndFeel: "System"
            case .appPermissions: "Local network, Finding paired computers on Wi-Fi"
            case .diagnostics: DiagnosticsStatus.notPaired.title
            }
        }
    }

    private let app: PushAppDelegate
    private let sceneState: UIScene.ActivationState
    private let surface: Surface
    private let presentsStatic: Bool
    private let diagnostics: SettingsDiagnosticsFixture
    private let contentLabel: String
    private var started = false

    init(arguments: [String], app: PushAppDelegate, sceneState: UIScene.ActivationState) {
        presentsStatic = arguments.contains(Self.staticArgument)
        let fixtureArgument = presentsStatic ? Self.staticArgument : Self.argument
        let parameters = arguments.firstIndex(of: fixtureArgument).map { arguments.dropFirst($0 + 1) } ?? []
        surface = parameters.first.flatMap(Surface.init(rawValue:)) ?? .settings
        let scenario = parameters.dropFirst().first.flatMap(SettingsDiagnosticsFixture.Scenario.init(rawValue:)) ?? .empty
        diagnostics = SettingsDiagnosticsFixture(scenario)
        contentLabel = surface == .diagnostics && scenario != .empty ? "Studio" : surface.contentLabel
        self.app = app
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = PaperPalette.paper
        if presentsStatic {
            present(makePage(), animated: false)
            return
        }
        Task { await measure(in: window) }
    }

    private func measure(in window: UIWindow) async {
        let output = URL.documentsDirectory.appendingPathComponent("settings-profile-\(surface.rawValue).txt")
        var lines: [String] = []
        do {
            for index in 1...5 {
                let result = try await ScreenOpenProbe.measure(in: window, contentLabel: contentLabel) {
                    present(makePage(), animated: false)
                }
                lines.append("\(surface.rawValue) open \(index): content \(result.contentShows * 1_000) ms; longest iteration \(result.longestIteration * 1_000) ms")
                try lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
                await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
            }
        } catch {
            lines.append("\(error)")
            lines.append("Visible labels: \(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(20))")
            try? lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
        }
    }

    private func makePage() -> UIViewController {
        let navigator = ScreenNavigator(open: { _ in }, close: {})
        let page: UIViewController
        switch surface {
        case .settings:
            page = SettingsPage(content: .init(email: "reader@example.invalid", phoneName: "Settings profile",
                build: appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:]), storageTotal: "412 MB"),
                phoneRemoval: UIViewController(), access: diagnostics.factory.permissions, sceneState: sceneState,
                navigator: navigator, diagnosticsVisibility: app.environment.diagnosticsVisibility)
        case .lookAndFeel:
            page = LookAndFeelPage(appearance: AppearancePreference(defaults: diagnostics.defaults),
                avatars: AgentPageRobotSettings(defaults: diagnostics.defaults), readHaptics: { true }, writeHaptics: { _ in })
        case .appPermissions:
            page = AppPermissionsPage(access: diagnostics.factory.permissions, sceneState: sceneState)
        case .diagnostics:
            return ConnectionSettingsContainer(factory: diagnostics.factory, sceneState: sceneState)
        }
        page.modalPresentationStyle = .fullScreen
        return page
    }
}
#endif
