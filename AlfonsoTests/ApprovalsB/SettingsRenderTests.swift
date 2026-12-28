import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Exports the shipped content in both appearances when the caller supplies
/// SETTINGS_RENDER_DIR through TEST_RUNNER_SETTINGS_RENDER_DIR.
@MainActor @Suite(.serialized)
struct SettingsRenderTests {
    private let width: CGFloat = 393
    private var folder: URL? {
        ProcessInfo.processInfo.environment["SETTINGS_RENDER_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test func settingsMenuWithDiagnostics() throws {
        guard folder != nil else { return }
        let center = DeviceApprovalHarness.center(
            service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        let screen = DeviceApprovalScreenModel(center: center)
        try renderNative("settings-diagnostics", height: 852) {
            let content = SettingsPage.Content(
                email: "robin@example.com", phoneName: "Robin's iPhone", build: "Alfonso 1.1 (47)", storageTotal: "412 MB")
            return SettingsPage(content: content, phoneRemoval: RemoveThisPhoneRow(screen: screen, style: .settingsCard),
                                statuses: [.speech: .notAllowed])
        }
    }

    /// As the gear below the setup pages opens it: with the ways off the account, and without what is kept on a computer.
    @Test func settingsBeforeTheFirstComputerLeaveOutWhatNeedsOne() throws {
        let screen = DeviceApprovalScreenModel(center: DeviceApprovalHarness.center(
            service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors()))
        func page(hasComputer: Bool) -> SettingsPage {
            SettingsPage(content: .init(email: "robin@example.com", phoneName: "Robin's iPhone", build: "Alfonso 1.1 (47)", storageTotal: "412 MB"),
                         phoneRemoval: RemoveThisPhoneRow(screen: screen, style: .settingsCard), showsDeletionRequest: true, hasComputer: hasComputer)
        }
        func labels(_ page: SettingsPage) -> [String] {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return page.render(width: width, category: .large).flatMap { all($0.make()) }.compactMap(\.accessibilityLabel)
        }
        let needAComputer = [String(localized: .Settings.profileTitle), String(localized: .Settings.vaultRecoveryRow)]
        let before = labels(page(hasComputer: false)), after = labels(page(hasComputer: true))
        #expect(needAComputer.allSatisfy { after.contains($0) && !before.contains($0) })
        #expect(before.contains(String(localized: .Settings.setDelete)) && before.contains(DeviceApprovalRemovePhonePresentation.rowTitle))
        #expect(before.contains(String(localized: .Settings.setDiagnostics)))
        guard folder != nil else { return }
        try renderNative("settings-before-the-first-computer", height: 852) { page(hasComputer: false) }
    }

    @Test func theComputerPage() throws {
        guard folder != nil else { return }
        try renderNative("computer", height: 852) {
            let model = ComputersModel()
            model.update([.init(key: "workshop", name: "Workshop", state: .answering, agentCount: 2)])
            return ComputerScreen(computerKey: "workshop", model: model, attention: AttentionModel(),
                snapshot: .init(isReady: true, connectedVia: .relay, lanPathUnavailable: true), canRemove: { true })
        }
    }

    @Test func thePhoneRemovalConfirmation() throws {
        guard folder != nil else { return }
        try renderNative("remove-this-phone", height: 300) {
            RemoveThisPhoneSheet(confirm: {}, keep: {})
        }
    }

    @Test func theComputerRemovalConfirmation() throws {
        guard folder != nil else { return }
        try renderNative("remove-computer", height: 340) {
            PaperConfirmationController(.init(
                title: "Remove Workshop from this phone?",
                message: "Its Fonsos, asks, approval cards and rooms leave this phone until you pair it again. "
                    + "Workshop still knows this phone and goes on sending it alerts. To stop that, unpair the phone on Workshop, too.",
                confirmTitle: "Remove"), onConfirm: {})
        }
    }

    private func renderNative(_ name: String, height: CGFloat, make: () -> UIViewController) throws {
        let folder = try #require(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = make()
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try data.write(to: file, options: .atomic)
            #expect(data.count > 10_000, "empty render: \(file.lastPathComponent)")
            print("Settings render: \(file.path)")
        }
    }
}
