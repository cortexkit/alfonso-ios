import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct SettingsMenuTests {
    @Test func appearanceUpdatesOpenWindowsAndAppliesBeforeAWindowBecomesVisible() throws {
        let suite = "appearance-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = AppearancePreference(defaults: defaults)
        #expect(preference.selection == .system)
        let first = UIWindow()
        let second = UIWindow()
        preference.followWindows { [first, second] }
        preference.select(.dark)
        #expect(first.overrideUserInterfaceStyle == .dark)
        #expect(second.overrideUserInterfaceStyle == .dark)
        #expect(AppearancePreference(defaults: defaults).selection == .dark)

        let late = UIWindow()
        NotificationCenter.default.post(name: UIWindow.didBecomeVisibleNotification, object: late)
        #expect(late.overrideUserInterfaceStyle == .dark)
        preference.select(.light)
        #expect([first, second, late].allSatisfy { $0.overrideUserInterfaceStyle == .light })
        preference.select(.system)
        #expect([first, second, late].allSatisfy { $0.overrideUserInterfaceStyle == .unspecified })
    }

    @Test func appearanceAndHapticsRespondToTheirVisibleControls() async throws {
        let suite = "appearance-controls-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = AppearancePreference(defaults: defaults)
        var haptics = true
        let avatars = AgentPageRobotSettings(defaults: defaults)
        let page = LookAndFeelPage(appearance: preference, avatars: avatars,
                                   readHaptics: { haptics }, writeHaptics: { haptics = $0 })
        let window = try mount(page)
        defer { unmount(window) }
        preference.track(window)

        let system = try control("System", in: window)
        #expect(system.accessibilityTraits.contains(.selected))
        try tap("Dark", in: window)
        try await wait { preference.selection == .dark && window.overrideUserInterfaceStyle == .dark }
        try await wait { (try? control("Dark", in: window).accessibilityTraits.contains(.selected)) == true }
        #expect(try !control("System", in: window).accessibilityTraits.contains(.selected))

        let title = "3D avatars, Animate avatars on Board and Details pages."
        let avatarControl = try control(title, in: window)
        #expect(avatarControl.accessibilityTraits.contains(.toggleButton))
        #expect(avatarControl.accessibilityValue == "0")
        try tap(title, in: window)
        #expect(AgentPageRobotSettings(defaults: defaults).isOn)
        #expect(avatarControl.accessibilityValue == "1")
        #expect(haptics)
        try tap("Haptics, Taps when you send, confirm or hold.", in: window)
        #expect(!haptics)
        try tap("System", in: window)
        #expect(window.overrideUserInterfaceStyle == .unspecified)
        try await wait { (try? control("System", in: window).accessibilityTraits.contains(.selected)) == true }
        let restored = try control(title, in: window)
        #expect(restored.accessibilityValue == "1")
        #expect(restored.accessibilityActivate())
        #expect(!avatars.isOn && !haptics)
    }

    /// ALFONSO_APP_ICON_REVIEW=1 also writes pictures of the page.
    @Test func theAppIconFollowsTheTappedColorAndSaysWhenItCouldNot() async throws {
        let suite = "app-icon-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var current: String?, asked: [String?] = [], refuses = false
        let icon = AppIconSetting(isAvailable: { true }, current: { current }, change: { name in
            asked.append(name)
            if refuses { throw CocoaError(.featureUnsupported) }
            current = name
        })
        let page = LookAndFeelPage(appearance: AppearancePreference(defaults: defaults), avatars: AgentPageRobotSettings(defaults: defaults),
                                   readHaptics: { true }, writeHaptics: { _ in }, icon: icon)
        let window = try mount(page)
        defer { unmount(window) }
        func isCurrent(_ name: String) -> Bool { (try? control(name, in: window).accessibilityTraits.contains(.selected)) == true }
        for choice in AppIconChoice.all { #expect(isCurrent(choice.name) == (choice == .automatic)) }
        try tap("Automatic", in: window)
        #expect(asked.isEmpty, "the current icon needs no change")
        try tap("Coral", in: window)
        try await wait { isCurrent("Coral") && !isCurrent("Automatic") }
        #expect(asked == ["AppIcon-coral"])
        if ProcessInfo.processInfo.environment["ALFONSO_APP_ICON_REVIEW"] == "1" { try writeReview(page, window) }
        refuses = true
        try tap("Automatic", in: window)
        let refusal = "The icon couldn’t be changed. Try again."
        try await wait { UIKitComparison.visibleTexts(in: window).contains(refusal) }
        #expect(asked == ["AppIcon-coral", nil] && isCurrent("Coral"))
        refuses = false
        try tap("Automatic", in: window)
        try await wait { isCurrent("Automatic") }
        #expect(!UIKitComparison.visibleTexts(in: window).contains(refusal))
    }

    /// A color without its icon in the app would be refused by iOS, and one without a preview would show nothing.
    @Test func everyIconColorIsInTheApp() throws {
        #expect(AppIconChoice.all.count == 19 && Set(AppIconChoice.all.map(\.name)).count == 19)
        let icons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
        let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
        #expect(Set(alternates.keys) == Set(AppIconChoice.all.compactMap(\.iconName)))
        for choice in AppIconChoice.all { #expect(UIImage(named: choice.previewName) != nil, "\(choice.name)") }
    }

    private func writeReview(_ page: LookAndFeelPage, _ window: UIWindow) throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../.cortexkit/internal-docs/app-icon-review").standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, bottom) in [("top", false), ("bottom", true)] {
            page.scroll.contentOffset.y = bottom ? max(0, page.scroll.contentSize.height + page.scroll.contentInset.bottom - page.scroll.bounds.height) : 0
            for style in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = style
                try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png"))
            }
        }
        window.overrideUserInterfaceStyle = .unspecified
        page.scroll.contentOffset.y = 0
    }

    @Test func permissionActionsRereadSystemStateAndRefreshOnActivation() async throws {
        var statuses: AppPermissionStatuses = [.camera: .allowed, .microphone: .notAsked, .speech: .notAllowed,
                                               .notifications: .quiet, .photos: .limited]
        var reads = 0
        var requests: [AppPermission] = []
        var opens = 0
        let access = AppPermissionAccess(read: {
            reads += 1
            return statuses
        }, request: { permission in
            requests.append(permission)
            statuses[permission] = .allowed
        }, openSettings: { opens += 1 })
        let page = AppPermissionsPage(access: access)
        let window = try mount(page)
        defer { unmount(window) }
        try await wait { page.permissionStatuses == statuses }
        #expect(requests.isEmpty)
        #expect(reads == 1)
        #expect(WindowAccessibilityTree.contains(label: "Notifications, Delivered quietly, Asks, approvals and replies while the app is closed", in: window))
        #expect(WindowAccessibilityTree.contains(label: "Photos, Limited, Sending photos from your library", in: window))
        let settings = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .filter { $0.accessibilityLabel == "Open iOS Settings" }
        try #require(settings.count == 2)
        settings.forEach { $0.sendActions(for: .touchUpInside) }
        #expect(opens == 2)
        #expect(requests.isEmpty)

        try tap("Allow", in: window)
        try await wait { page.permissionStatuses[.microphone] == .allowed }
        #expect(requests == [.microphone])
        #expect(reads == 2)
        #expect(!WindowAccessibilityTree.contains(label: "Allow", in: window))

        page.setSceneState(.background)
        statuses[.speech] = .allowed
        page.setSceneState(.foregroundActive)
        try await wait { page.permissionStatuses[.speech] == .allowed }
        #expect(reads == 3)
        #expect(WindowAccessibilityTree.elements(in: window).filter { $0.accessibilityLabel == "Open iOS Settings" }.count == 1)
    }

    private func mount(_ page: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        page.view.layoutIfNeeded()
        return window
    }

    private func unmount(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func control(_ title: String, in window: UIWindow) throws -> UIControl {
        try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == title })
    }

    private func tap(_ title: String, in window: UIWindow) throws {
        let row = try control(title, in: window)
        window.layoutIfNeeded()
        let center = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: window)
        #expect(window.hitTest(center, with: nil)?.isDescendant(of: row) == true)
        row.sendActions(for: .touchUpInside)
    }

    private func wait(until ready: () -> Bool) async throws {
        for _ in 0..<100 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }
}
