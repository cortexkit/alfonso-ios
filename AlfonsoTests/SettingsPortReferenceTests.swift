import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct SettingsPortReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/settings", isDirectory: true)
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "settings").folder

    private enum SettingsState: String, CaseIterable {
        case menu, lookAndFeel, appPermissions

        var referenceName: String { self == .menu ? "menuWithDiagnosticsLink" : rawValue }

        var title: String {
            switch self {
            case .menu: "Settings"
            case .lookAndFeel: "Look & Feel"
            case .appPermissions: "App Permissions"
            }
        }
    }

    private var requestedStates: [String] {
        ProcessInfo.processInfo.environment["ALFONSO_SETTINGS_REPLAY_STATES"]?
            .split(separator: ",").map(String.init) ?? []
    }

    @Test func settingsMenuAndPagesMatchTheReferences() async throws {
        let scene = try activeScene()
        let size = try geometry(in: scene)
        let suite = "settings-reference-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = AppearancePreference(defaults: defaults)
        appearance.select(.light)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for state in SettingsState.allCases where requestedStates.isEmpty || requestedStates.contains(state.rawValue) {
                for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let sizeSuffix = category == .large ? "" : "-axxxl"
                    let name = "settings-\(state.referenceName)-402x874-\(theme(style))\(sizeSuffix)"
                    let page = try makeSettingsSurface(state, appearance: appearance, defaults: defaults)
                    let navigation = RootNavigationController()
                    navigation.setViewControllers([UIViewController(), page], animated: false)
                    navigation.setNavigationBarHidden(true, animated: false)
                    try await compareSettings(
                        navigation, name: name, referenceFolder: Self.references, style: style, category: category,
                        scene: scene, size: size, check: state.title)
                }
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    func diagnosticsOverviewKeepsItsReadingOrderAndFits(paired: Bool, sheet: Bool) async throws {
        let scene = try activeScene()
        let size = try geometry(in: scene)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                try await compareOverview(paired: paired, sheet: sheet, style: style, category: category,
                                          scene: scene, size: size)
            }
        }
    }

    private func compareOverview(paired: Bool, sheet: Bool, style: UIUserInterfaceStyle,
                                 category: UIContentSizeCategory, scene: UIWindowScene, size: CGSize) async throws {
        let fixture = try DiagnosticsRoutingFixture(paired: paired)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        let page: ConnectionSettingsView
        if sheet {
            let host = ConnectionSettingsContainer(factory: fixture.factory, sceneState: .foregroundActive)
            page = try #require(host.viewControllers.first as? ConnectionSettingsView)
            let presenter = UIViewController()
            presenter.view.backgroundColor = PaperPalette.paper
            window.rootViewController = presenter
            window.makeKeyAndVisible()
            presenter.present(host, animated: false)
        } else {
            page = fixture.factory.makeOverview(sceneState: .foregroundActive, isPushed: true,
                onNavigate: { _ in }, onBack: {})
            let host = RootNavigationController()
            host.setViewControllers([UIViewController(), page], animated: false)
            host.setNavigationBarHidden(true, animated: false)
            window.rootViewController = host
            window.makeKeyAndVisible()
        }
        try await wait("Diagnostics overview snapshot") {
            window.layoutIfNeeded()
            let elements = WindowAccessibilityTree.elements(in: window)
            return page.viewIfLoaded?.window === window
                && elements.contains { $0.accessibilityLabel == "Notifications" && $0.accessibilityValue == AppPermissionStatus.notAsked.title }
                && (!paired || elements.contains { $0.accessibilityLabel == "Studio" && $0.accessibilityValue == "Local network" })
        }
        let snapshot = try UIKitComparison.capture(window)
        let footer = "\(appBuildPresentation(infoDictionary: Bundle.main.infoDictionary ?? [:]))  ·  iOS \(UIDevice.current.systemVersion)"
        let computerRows = paired ? ["Studio", "Laptop"] : ["Not paired"]
        let links = ["Account", "Notifications", "Messages and files", "Avatars", "Connection log", "Repair options"]
        let body = ["Computers"] + computerRows + ["On this phone"] + Array(links.prefix(4))
            + ["Support"] + Array(links.suffix(2)) + [footer]
        let expected = sheet ? body + ["Diagnostics", "Done"] : ["Back", "Diagnostics"] + body
        let labels = snapshot.accessibility.compactMap(\.label)
        #expect(labels.filter { expected.contains($0) } == expected, "Unexpected Diagnostics reading order: \(labels)")
        for label in links + (paired ? computerRows : []) + [sheet ? "Done" : "Back"] {
            let row = try #require(snapshot.accessibility.first { $0.label == label })
            let traits = UIAccessibilityTraits(rawValue: row.traits)
            #expect(traits.contains(.button) && !traits.contains(.notEnabled), "\(label) must be an enabled action")
        }
        if paired {
            #expect(snapshot.accessibility.first { $0.label == "Laptop" }?.value == "Not answering")
        } else {
            #expect(!labels.contains("Studio") && !labels.contains("Laptop"))
        }
        #expect(page.cadence == nil)
        expectNoPrivateDiagnosticsControls(page, in: window)
        #expect(fixture.explicitActions.recorded.isEmpty)

        let name = "overview-\(sheet ? "setup" : "settings")-\(paired ? "paired" : "unpaired")-\(geometry(size))-\(theme(style))"
            + (category == .large ? "" : "-axxxl")
        try checkOverviewLayout(snapshot, page: page, in: window, named: name)
        let scroll = page.scroll
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        if bottom > 0 {
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            window.layoutIfNeeded()
            let lower = try UIKitComparison.capture(window)
            let footerFrame = try #require(lower.accessibility.first { $0.label == footer }?.frame)
            #expect(scroll.convert(scroll.bounds, to: window).contains(footerFrame))
            try checkOverviewLayout(lower, page: page, in: window, named: "\(name)-bottom")
        }
    }

    private func checkOverviewLayout(_ snapshot: UIKitComparison.Capture, page: ConnectionSettingsView,
                                     in window: UIWindow, named name: String) throws {
        let cut = UIKitComparison.truncations(in: window)
        #expect(cut.isEmpty, "\(name): \(cut.map(\.description))")
        checkTaps(in: page.view, window: window, name: name)
        if let folder = try TestRenders.folder("s4d-retire-old-page") {
            let review = UIKitComparison.ReviewArtifacts(folder: folder)
            try review.writeReferencePNG(snapshot.png, named: name)
            try snapshot.writeAccessibility(to: folder, named: name)
        }
    }

    private func expectNoPrivateDiagnosticsControls(_ page: ConnectionSettingsView, in window: UIWindow) {
        let retired = ["Copy public key", "Show push sealing key", "Copy sealing key", "Show push address",
                       "Copy both", "Push sealing key", "Copy timing", "Account signing key ID", "Account signing pubkey",
                       "Restore account key", "Live account login", "Treat unstamped replies as rich", "Save & reconnect",
                       "Verify enrollment (device record)", "WAN preflight", "Poll cadence"]
        let spoken = UIKitComparison.accessibility(in: window).flatMap { [$0.label, $0.value].compactMap { $0 } }
        for text in UIKitComparison.visibleTexts(in: page.view) + spoken {
            #expect(!retired.contains(where: { text.localizedCaseInsensitiveContains($0) }), "Retired Diagnostics content: \(text)")
        }
    }

    @Test func unchangedStaticFixturesDoNotReconfigure() async throws {
        let scene = try activeScene()
        let size = try geometry(in: scene)
        let settings = try makeSettings()
        let diagnostics = try makeOverview()
        for page in [settings, diagnostics] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            // The page reads a few things after it's there. Its counts stand still once it has drawn all of them.
            var counts = (page.snapshotsApplied, page.viewsConfigured), quiet = 0
            for _ in 0..<200 where quiet < 6 {
                try await Task.sleep(for: .milliseconds(20))
                let now = (page.snapshotsApplied, page.viewsConfigured)
                quiet = now == counts && now.0 > 0 && now.1 > 0 ? quiet + 1 : 0
                counts = now
            }
            try #require(quiet == 6)
            for _ in 0..<3 {
                page.refresh()
                page.view.setNeedsLayout()
                page.view.layoutIfNeeded()
            }
            #expect((page.snapshotsApplied, page.viewsConfigured) == counts)
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @Test func releasedSettingsAndDiagnosticsPagesDeallocate() async throws {
        let scene = try activeScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { previous?.makeKey() }

        func showAndDetach(_ page: MenuScrollPage) async throws {
            defer { window.isHidden = true; window.rootViewController = nil }
            try await AppearanceProbe().show(page, in: window)
            try await wait("mounted page rows") {
                page.viewIfLoaded?.window === window && page.snapshotsApplied > 0 && page.viewsConfigured > 0
            }
        }

        weak var settings: SettingsPage?
        do {
            let page = try makeSettings()
            settings = page
            try await showAndDetach(page)
        }

        weak var diagnostics: ConnectionSettingsView?
        do {
            let page = try makeOverview()
            diagnostics = page
            try await showAndDetach(page)
        }

        // UIKit can keep temporary references until pending layout and appearance work finishes.
        try? await wait("release of both pages") { settings == nil && diagnostics == nil }
        #expect(settings == nil, "Settings must release the wrapped account title and embedded removal rows")
        #expect(diagnostics == nil, "Diagnostics must release its row factories and actions")
    }

    @Test func scrollingContentReachesTheBottomEdge() async throws {
        let scene = try activeScene()
        let size = try geometry(in: scene)
        let settings = try makeSettings(content: .init(email: "robin@example.com",
            phoneName: String(repeating: "A deliberately long device name ", count: 24),
            build: "Alfonso 1.1 (47)"))
        let diagnostics = try makeOverview()
        for page in [settings, diagnostics] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: CGSize(width: size.width, height: min(size.height, 700)))
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            #expect(page.scroll.contentSize.height > page.scroll.bounds.height)
            #expect(abs(page.scroll.frame.maxY - page.view.bounds.maxY) <= 0.5)
            #expect(page.scroll.adjustedContentInset.bottom == page.view.safeAreaInsets.bottom)
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @Test func shownSettingsRelayoutWhenContentSizeChanges() async throws {
        let scene = try activeScene()
        let size = try geometry(in: scene)
        let page = try makeSettings(content: .init(email: "reader@example.com",
            phoneName: "Reader's phone with a deliberately long device name", build: "Alfonso 1.1 (47)"))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = page
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let label = try #require(findLabel("Reader's phone with a deliberately long device name", in: page.view))
        let before = label.font.pointSize
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        page.view.setNeedsLayout()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        window.layoutIfNeeded()
        let after = try #require(findLabel("Reader's phone with a deliberately long device name", in: page.view))
        #expect(after.font.pointSize > before)
        #expect(window.rootViewController === page)
        window.isHidden = true
        window.rootViewController = nil
    }

    @Test func typingDoesNotLeaveOverlappingOrStaleDeveloperEditorRows() async throws {
        let scene = try activeScene()
        let page = DiagnosticsDeveloperFixtureEditor()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: try geometry(in: scene))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await wait("account fields") {
            firstField(placeholder: "Account signing key ID", in: page.view) != nil
                && firstField(placeholder: "Account signing pubkey (64 hex)", in: page.view) != nil
        }
        var issues: [String] = []
        for placeholder in ["Account signing key ID", "Account signing pubkey (64 hex)"] {
            let field = try #require(firstField(placeholder: placeholder, in: page.view))
            #expect(field.becomeFirstResponder())
            for character in "Ab 1" {
                let previousRoots = page.scroll.subviews
                field.insertText(String(character))
                field.sendActions(for: .editingChanged)
                page.refresh()
                page.view.layoutIfNeeded()
                page.scroll.layoutIfNeeded()
                #expect(firstField(placeholder: placeholder, in: page.view) === field)
                #expect(field.isFirstResponder)
                let currentFields = ["Account signing key ID", "Account signing pubkey (64 hex)"]
                    .compactMap { firstField(placeholder: $0, in: page.view) }
                for old in previousRoots where old.superview === page.scroll
                    && !String(describing: type(of: old)).hasPrefix("_")
                    && !currentFields.contains(where: { $0.isDescendant(of: old) }) {
                    issues.append("Old row survives \(placeholder) after \(character): \(type(of: old)) \(old.frame)")
                }
                let visible = visibleRowElements(in: page.view, window: window)
                let labels = visible.map(\.label)
                for label in ["Restore account key (dev recovery)", "Treat unstamped replies as rich", "Live account login"] {
                    if labels.filter({ $0 == label }).count > 1 {
                        issues.append("Duplicate visible \(label) after \(placeholder) typed \(character)")
                    }
                }
                for (index, left) in visible.enumerated() {
                    for right in visible.dropFirst(index + 1) {
                        let overlap = left.frame.intersection(right.frame)
                        if overlap.width > 0.5 && overlap.height > 0.5 {
                            issues.append("Overlap after \(placeholder) typed \(character): \(left.label) \(left.frame) / \(right.label) \(right.frame)")
                        }
                    }
                }
            }
        }
        #expect(issues.isEmpty, "\(Array(issues.prefix(20)).joined(separator: "\n"))")
    }

    @Test func typingNeverReplacesAFocusedDeveloperEditorField() async throws {
        let scene = try activeScene()
        let page = DiagnosticsDeveloperFixtureEditor()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: try geometry(in: scene))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await wait("account fields") {
            firstField(placeholder: "Account signing key ID", in: page.view) != nil
                && firstField(placeholder: "Account signing pubkey (64 hex)", in: page.view) != nil
        }
        for placeholder in ["Account signing key ID", "Account signing pubkey (64 hex)"] {
            let field = try #require(firstField(placeholder: placeholder, in: page.view))
            #expect(field.becomeFirstResponder())
            for character in "Ab 1" {
                field.insertText(String(character))
                field.sendActions(for: .editingChanged)
                page.refresh()
                page.view.layoutIfNeeded()
                #expect(firstField(placeholder: placeholder, in: page.view) === field)
                #expect(field.isFirstResponder, "\(placeholder) resigned after typing \(character)")
            }
        }
    }

    @Test func repairSignInKeepsItsEmailFieldFocusedAcrossPageRefreshes() async throws {
        let rig = try ReturningSignInRig()
        try await rig.withDiagnostics { navigation, _, _ in
            try await rig.openChoices(in: navigation)
            try await rig.openEmail(in: navigation)
            let page = try #require(navigation.topViewController as? PhoneSignInPage)
            let field = try rig.field(in: navigation)
            #expect(field.becomeFirstResponder())
            field.text = ""
            field.sendActions(for: .editingChanged)
            rig.login.code = "12345678"
            var typed = ""
            for character in "a@b.co" {
                typed.append(character)
                field.insertText(String(character))
                field.sendActions(for: .editingChanged)
                page.refresh()
                page.view.layoutIfNeeded()
                #expect(try rig.field(in: navigation) === field)
                #expect(field.isFirstResponder)
                #expect(rig.login.email == typed && field.text == typed)
                #expect(rig.login.code.isEmpty)
            }
            #expect(rig.fixture.sent.isEmpty)
        }
    }

    @Test func closingDiagnosticsBeforeVerificationCannotEnroll() async throws {
        let rig = try ReturningSignInRig()
        let fixture = rig.fixture
        let login = rig.login
        fixture.script([.emailStart, rig.verification])
        let previousCredential = fixture.store.snapshot.credential
        EnrollFlowStub.holdNextReply(fixture.host, path: rig.verification.path)
        defer { EnrollFlowStub.releaseReply(fixture.host) }

        try await rig.withDiagnostics(asSheet: true) { navigation, _, _ in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            try await wait("verification request") { EnrollFlowStub.hasHeldReply(fixture.host) }
            await withCheckedContinuation { done in navigation.dismiss(animated: false) { done.resume() } }
            try #require(navigation.presentingViewController == nil)
            EnrollFlowStub.releaseReply(fixture.host)
            try await wait("verification to finish") { !login.isBusy }

            #expect(login.step == .methods)
            #expect(fixture.sent.map(\.path) == [EnrollFlowSamples.Case.emailStart.path, rig.verification.path])
            #expect(fixture.store.snapshot.credential == previousCredential)
            #expect(!fixture.events.contains(.credentialChanged))
            #expect(fixture.storage.load() == nil)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func connectionSheetOwnsItsStackAndDoneDismissesIt() async throws {
        let scene = try activeScene()
        let fixture = try DiagnosticsRoutingFixture(paired: false)
        let sheet = ConnectionSettingsContainer(factory: fixture.factory, sceneState: .foregroundActive)
        let page = try #require(sheet.viewControllers.first as? ConnectionSettingsView)
        let root = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        root.present(sheet, animated: false)
        try await wait("connection sheet") { sheet.presentingViewController != nil && page.view.window != nil }
        #expect(sheet.viewControllers == [page])
        let done = try #require(WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "Done" })
        #expect(done.accessibilityActivate())
        try await wait("dismissed connection sheet") { root.presentedViewController == nil }
    }

    @Test(arguments: [false, true])
    func setupDoneStaysOnOneLineInsideTheBar(largestText: Bool) async throws {
        let scene = try activeScene()
        let category: UIContentSizeCategory = largestText ? .accessibilityExtraExtraExtraLarge : .large
        let fixture = try DiagnosticsRoutingFixture(paired: false)
        let sheet = ConnectionSettingsContainer(factory: fixture.factory, sceneState: .foregroundActive)
        let page = try #require(sheet.viewControllers.first as? ConnectionSettingsView)
        try await AppearanceProbe.withWindow(in: scene, category: category, make: { UIViewController() }) { window, _ in
            let presenter = try #require(window.rootViewController as? AppearanceProbe)
            var shown = false
            presenter.present(sheet, animated: false) { shown = true }
            try await wait("setup Diagnostics presentation completed") {
                shown && presenter.presentedViewController === sheet && page.viewIfLoaded?.window === window
            }
            window.layoutIfNeeded()

            let bar = try #require(page.view.subviews.compactMap { $0 as? PaperPageTopBar }.first)
            let done = try #require(bar.subviews.compactMap { $0 as? PaperButton }.first { $0.accessibilityLabel == "Done" })
            let title = try #require(bar.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Diagnostics" })
            let label = try #require(done.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Done" })
            let font = try #require(label.font)
            let oneLineWidth = ("Done" as NSString).size(withAttributes: [.font: font]).width
            let fitted = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            let center = done.convert(CGPoint(x: done.bounds.midX, y: done.bounds.midY), to: window)

            #expect(page.traitCollection.preferredContentSizeCategory == category)
            #expect(!label.isHidden && label.alpha > 0.01)
            #expect(oneLineWidth <= label.bounds.width + 0.5, "Done must fit on one line")
            #expect(fitted.height <= label.bounds.height + 0.5, "The label must not clip")
            #expect(done.bounds.contains(label.frame))
            #expect(bar.bounds.contains(done.frame))
            #expect(!title.frame.intersects(done.frame))
            #expect(done.bounds.width >= 44 && done.bounds.height >= 44)
            #expect(window.hitTest(center, with: nil)?.isDescendant(of: done) == true)
            #expect(done.accessibilityActivate())
            try await wait("Done dismissed the sheet") {
                presenter.presentedViewController == nil && presenter.transitionCoordinator == nil
            }
        }
    }

    private func compareSettings(
        _ host: UIViewController, name: String, referenceFolder: URL, style: UIUserInterfaceStyle,
        category: UIContentSizeCategory, scene: UIWindowScene, size: CGSize, check: String
    ) async throws {
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(100))
        try await wait("content \(name)") { WindowAccessibilityTree.contains(label: check, in: window) }
        window.layoutIfNeeded()
        let snapshot = try UIKitComparison.capture(window)
        let labels = snapshot.accessibility.compactMap(\.label)
        #expect(labels.contains(where: { $0.contains(check) }), "Wrong or unready \(name): \(labels.prefix(20))")
        if ProcessInfo.processInfo.environment["ALFONSO_WRITE_SETTINGS_RENDERS"] == "1" {
            let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try after.writeReferencePNG(snapshot.png, named: name)
            try snapshot.writeAccessibility(to: after.folder, named: name)
        }
        let recording = ProcessInfo.processInfo.environment["ALFONSO_RECORD_SETTINGS_MENU_REFERENCES"] == "1"
        if recording {
            try #require(geometry(size) == "402x874", "Record the Settings menu on the reference phone")
            let cut = UIKitComparison.truncations(in: window)
            try #require(cut.isEmpty, "\(name): \(cut.map(\.description))")
            try snapshot.writeAccessibility(to: referenceFolder, named: name)
        } else {
            let review = UIKitComparison.ReviewArtifacts(
                folder: Self.artifacts.appendingPathComponent("diff"),
                referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
            let raw = try UIKitComparison.compare(
                window, referenceIn: referenceFolder, named: name, review: review, capture: snapshot)
            if geometry(size) != "402x874" {
                let expected = try UIKitComparison.readAccessibility(from: referenceFolder, named: name)
                var differences = semanticDifferences(actual: snapshot.accessibility, reference: expected)
                differences += raw.filter { $0.hasPrefix("Truncated native text") }
                #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
            } else {
                #expect(raw.isEmpty, "\(name): \(raw.joined(separator: "; "))")
            }
        }
        checkTaps(in: host.view, window: window, name: name)
    }

    private func semanticDifferences(
        actual: [UIKitComparison.Element], reference: [UIKitComparison.Element]
    ) -> [String] {
        var differences: [String] = []
        var previous = -1
        for element in reference {
            let match = actual.indices.first { index in
                index > previous && actual[index].label == element.label
                    && actual[index].value == element.value
                    && actual[index].traits == element.traits
                    && actual[index].customActions == element.customActions
                    && actual[index].accessibilityIdentifier == element.accessibilityIdentifier
            }
            if let match { previous = match }
            else { differences.append("Missing or out of order: \(element.label ?? element.value ?? "unlabelled")") }
        }
        return differences
    }

    private func checkTaps(in root: UIView, window: UIWindow, name: String) {
        func walk(_ view: UIView, clip: CGRect) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            if let control = view as? UIControl, control.isEnabled, let label = control.accessibilityLabel, !visible.isEmpty {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if visible.contains(center) {
                    window.layoutIfNeeded()
                    let hit = window.hitTest(center, with: nil)
                    func chain(_ view: UIView?) -> String {
                        var names: [String] = []
                        var current = view
                        while let view = current {
                            names.append("\(type(of: view)):\(view.accessibilityLabel ?? "-")")
                            current = view.superview
                        }
                        return names.joined(separator: " < ")
                    }
                    #expect(hit?.isDescendant(of: control) == true,
                            "\(name) doesn't hit \(label) at \(center), frame \(frame); control \(chain(control)); hit \(chain(hit)); hit frame \(String(describing: hit?.frame))")
                }
            }
            let childClip = view.clipsToBounds ? visible : clip
            if !childClip.isEmpty { for child in view.subviews { walk(child, clip: childClip) } }
        }
        walk(root, clip: window.bounds)
    }

    private func activeScene() throws -> UIWindowScene {
        try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func geometry(in scene: UIWindowScene) throws -> CGSize {
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry(size)))
        if let expected = ProcessInfo.processInfo.environment["ALFONSO_SETTINGS_EXPECT_GEOMETRY"] {
            #expect(geometry(size) == expected, "The simulator changed geometry before native replay")
        }
        return size
    }

    private func geometry(_ size: CGSize) -> String { "\(Int(size.width))x\(Int(size.height))" }
    private func theme(_ style: UIUserInterfaceStyle) -> String { style == .light ? "light" : "dark" }

    private func scroll(to label: String, page: MenuScrollPage, in window: UIWindow) async throws {
        for _ in 0..<40 {
            window.layoutIfNeeded()
            if let element = WindowAccessibilityTree.elements(in: window).first(where: { $0.accessibilityLabel == label }) {
                let frame = window.screen.coordinateSpace.convert(element.accessibilityFrame, to: window)
                if window.bounds.intersects(frame) { return }
            }
            let scroll = page.scroll
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.65)
            if next == scroll.contentOffset.y { break }
            scroll.setContentOffset(CGPoint(x: 0, y: next), animated: false)
            page.view.setNeedsLayout()
            page.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ManagementCallError(message: "Could not scroll to \(label)")
    }

    private func scroll(toField placeholder: String, page: MenuScrollPage, in window: UIWindow) async throws {
        for _ in 0..<40 {
            window.layoutIfNeeded()
            if firstField(placeholder: placeholder, in: page.view) != nil { return }
            let scroll = page.scroll
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let next = min(bottom, scroll.contentOffset.y + scroll.bounds.height * 0.65)
            if next == scroll.contentOffset.y { break }
            scroll.setContentOffset(CGPoint(x: 0, y: next), animated: false)
            page.view.setNeedsLayout()
            page.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
        }
        let labels = WindowAccessibilityTree.elements(in: window).map { $0.accessibilityLabel ?? $0.accessibilityValue ?? "unlabelled" }
        if let snapshot = try? UIKitComparison.capture(window) {
            let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try? review.writeReferencePNG(snapshot.png, named: "diagnostics-live-login-\(Int(window.bounds.width))x\(Int(window.bounds.height))")
        }
        throw ManagementCallError(message: "Could not mount field \(placeholder): \(labels)")
    }

    private func visibleRowElements(in root: UIView, window: UIWindow) -> [(label: String, frame: CGRect)] {
        var result: [(label: String, frame: CGRect)] = []
        func visit(_ view: UIView, clip: CGRect, insideControl: Bool) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            guard !visible.isEmpty else { return }
            let nextClip = view.clipsToBounds ? visible : clip
            if let control = view as? UIControl, !control.accessibilityElementsHidden {
                let label = control.accessibilityLabel ?? control.accessibilityValue
                if let label, !label.isEmpty { result.append((label, visible)) }
                return
            }
            if let label = view as? UILabel, !insideControl, let text = label.text, !text.isEmpty {
                result.append((text, visible))
            }
            for child in view.subviews { visit(child, clip: nextClip, insideControl: insideControl) }
        }
        visit(root, clip: window.bounds, insideControl: false)
        return result
    }

    private func firstField(placeholder: String, in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.placeholder == placeholder { return field }
        return view.subviews.lazy.compactMap { firstField(placeholder: placeholder, in: $0) }.first
    }

    private func findLabel(_ text: String, in view: UIView) -> UILabel? {
        if let label = view as? UILabel, label.text == text { return label }
        return view.subviews.lazy.compactMap { findLabel(text, in: $0) }.first
    }

    private func wait(_ description: String, until ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw ManagementCallError(message: "Not ready: \(description)")
    }
}
extension SettingsPortReferenceTests {
    private func makeSettingsSurface(_ state: SettingsState, appearance: AppearancePreference,
                                     defaults: UserDefaults) throws -> SettingsMenuSurfacePage {
        switch state {
        case .menu:
            return try makeSettings()
        case .lookAndFeel:
            let avatars = AgentPageRobotSettings(defaults: defaults)
            return LookAndFeelPage(appearance: appearance, avatars: avatars, readHaptics: { true }, writeHaptics: { _ in },
                                   icon: AppIconSetting(isAvailable: { false }))
        case .appPermissions:
            return AppPermissionsPage(statuses: [.notifications: .allowed, .camera: .allowed, .microphone: .notAsked,
                                                  .speech: .notAllowed, .photos: .limited])
        }
    }

    private func makeSettings(content override: SettingsPage.Content? = nil) throws -> SettingsPage {
        let center = DeviceApprovalHarness.center(
            service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        let removal = DeviceApprovalScreenModel(center: center)
        return SettingsPage(
            content: override ?? .init(email: "robin@example.com", phoneName: "Robin's iPhone",
                 build: "Alfonso 1.1 (47)", storageTotal: "412 MB"),
            phoneRemoval: RemoveThisPhoneRow(screen: removal, style: .settingsCard),
             statuses: [.speech: .notAllowed], clock: Self.fixedClock)
    }

    private func makeOverview() throws -> ConnectionSettingsView {
        try DiagnosticsRoutingFixture(paired: true).factory.makeOverview(sceneState: .foregroundActive,
            isPushed: true, onNavigate: { _ in }, onBack: {})
    }

    private static let fixedClock = MenuPageClock(
        now: { Date(timeIntervalSince1970: 1_795_000_000) },
        sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
}

#if DEBUG
/// Exercises field reuse without reading or persisting the phone's settings.
@MainActor
private final class DiagnosticsDeveloperFixtureEditor: DiagnosticsMenuPage {
    private var keyID = ""
    private var publicKey = ""
    private var liveLogin = false
    private var richReplies = false
    private weak var keyField: UITextField?
    private weak var publicKeyField: UITextField?

    init() { super.init(title: "Developer controls", onBack: {}) }
    required init?(coder: NSCoder) { nil }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let menu = DiagnosticsMenu(width: width, category: category)
        let rows = [
            toggle("Live account login", isOn: liveLogin, width: width, category: category) { [weak self] in self?.liveLogin = $0 },
            field("Account signing key ID", isKeyID: true, width: width, category: category),
            field("Account signing pubkey (64 hex)", isKeyID: false, width: width, category: category),
            menu.action("Restore account key (dev recovery)") { [weak self] in
                guard let self else { return }
                keyID = "fixture-key-id"
                publicKey = String(repeating: "ab", count: 32)
                keyField?.text = keyID
                publicKeyField?.text = publicKey
                keyField?.accessibilityValue = keyID
                publicKeyField?.accessibilityValue = publicKey
                refresh()
            },
        ]
        return menu.section("Account pins (dev provisioning)", rows) + [menu.gap]
            + menu.section("Rich UI (debug)", [toggle("Treat unstamped replies as rich", isOn: richReplies,
                width: width, category: category) { [weak self] in self?.richReplies = $0 }])
    }

    private func field(_ title: String, isKeyID: Bool, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let inset = SettingsRows.inset
        let size = CGSize(width: width - 2 * inset, height: PaperSecretField.height(category: category))
        let value = isKeyID ? keyID : publicKey
        return MenuBox(size: size) { [weak self] in
            let field = PaperSecretField(placeholder: title, secure: false)
            field.field.text = value
            field.field.autocorrectionType = .no
            field.field.autocapitalizationType = .none
            field.field.accessibilityValue = value.isEmpty ? title : value
            field.field.addAction(UIAction { [weak self] action in
                guard let input = action.sender as? UITextField else { return }
                let entered = input.text ?? ""
                input.accessibilityValue = entered.isEmpty ? title : entered
                if isKeyID { self?.keyID = entered } else { self?.publicKey = entered }
            }, for: .editingChanged)
            if isKeyID { self?.keyField = field.field } else { self?.publicKeyField = field.field }
            return field
        }.inset(x: inset, top: 4, bottom: 4, width: width).retainingView(for: title)
    }

    private func toggle(_ title: String, isOn: Bool, width: CGFloat, category: UIContentSizeCategory,
                        onChange: @escaping (Bool) -> Void) -> MenuBox {
        let inset = SettingsRows.inset
        let inner = width - 2 * inset
        let label = SettingsRows.text(title, font: SettingsRows.valueFont(category), color: PaperPalette.ink, width: inner - 64)
        let size = CGSize(width: inner, height: max(32, label.size.height))
        return MenuBox(size: size) {
            DiagnosticsSwitch(title: title, titleBox: label, isOn: isOn, size: size, onChange: onChange)
        }.inset(x: inset, top: 12, bottom: 12, width: width)
    }
}
#endif

/// Timing and lifecycle checks for the Settings reader.
@MainActor @Suite(.serialized)
struct SettingsControllerTests {
    @Test func settingsReadsPermissionsOnlyOnOpenAndActiveReturn() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var permissionReads = 0
        let content = SettingsPage.Content(
            email: "", phoneName: "Fixture", build: "Alfonso 1.1 (47)")
        let removal = UIViewController()
        removal.preferredContentSize = CGSize(width: 100, height: 42)
        let access = AppPermissionAccess(read: {
            permissionReads += 1
            return [.notifications: permissionReads == 1 ? .notAllowed : .allowed, .photos: .limited]
        }, request: { _ in Issue.record("Opening Settings must not ask for permissions") }, openSettings: {})
        let page = SettingsPage(
            content: content, phoneRemoval: removal, access: access, clock: Self.fixedClock, readStorage: { "412 MB" })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func permissionRow() -> NSObject? {
            WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "App Permissions" }
        }
        try await wait("initial read and denied count") { permissionReads == 1 && permissionRow()?.accessibilityValue == "1 not allowed" }
        try await wait("asynchronous storage total") {
            WindowAccessibilityTree.elements(in: window).contains {
                $0.accessibilityLabel == "Storage" && $0.accessibilityValue == "412 MB"
            }
        }
        page.setSceneState(.foregroundInactive)
        page.setSceneState(.foregroundActive)
        try await wait("active return") { permissionReads == 2 && permissionRow() != nil && permissionRow()?.accessibilityValue == nil }
        page.setSceneState(.foregroundActive)
        await Task.yield()
        #expect(permissionReads == 2)
    }

    @Test func diagnosticsStaysVisibleAndOnlyTheFifthFooterTapRevealsExperiments() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let content = SettingsPage.Content(
            email: "", phoneName: "Fixture", build: "Alfonso 1.1 (47)")
        let removal = UIViewController()
        removal.preferredContentSize = CGSize(width: 100, height: 42)
        var routes: [ScreenRoute] = []
        var pages: [URL] = []
        var probes = 0
        let visibility = DiagnosticsVisibility(build: .release, readReceipt: {
            probes += 1
            return .sandbox
        })
        let page = SettingsPage(content: content, phoneRemoval: removal, clock: Self.fixedClock,
            navigator: ScreenNavigator(open: { routes.append($0) }, close: {}), diagnosticsVisibility: visibility,
            openWeb: { pages.append($0) })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        let row = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "Diagnostics" })
        let center = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: window)
        try #require(window.hitTest(center, with: nil)?.isDescendant(of: row) == true)
        row.sendActions(for: .touchUpInside)
        #expect(routes == [.settings(.diagnostics)])
        await Task.yield()
        #expect(probes == 0)
        #expect(!WindowAccessibilityTree.contains(label: "Experiments", in: window))
        func finalLinks() -> [String] {
            WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
                .filter { ["Diagnostics", "Experiments", "Privacy policy", "Terms", "Licenses"].contains($0) }
        }
        #expect(finalLinks() == ["Diagnostics", "Privacy policy", "Terms", "Licenses"])
        let scroll = page.scroll
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height
            + scroll.adjustedContentInset.bottom)), animated: false)
        window.layoutIfNeeded()
        let about = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == content.build })
        #expect(about.accessibilityTraits.contains(.button))
        let target = about.convert(CGPoint(x: about.bounds.midX, y: about.bounds.midY), to: window)
        try #require(window.hitTest(target, with: nil)?.isDescendant(of: about) == true)
        for tap in 1...4 {
            #expect(about.accessibilityActivate())
            #expect(visibility.tapCount == tap)
            #expect(!WindowAccessibilityTree.contains(label: "Experiments", in: window))
        }
        #expect(probes == 0)
        about.sendActions(for: .touchUpInside)
        try await wait("fifth tap reveals Experiments") {
            WindowAccessibilityTree.contains(label: "Experiments", in: window)
        }
        #expect(probes == 1)
        #expect(!WindowAccessibilityTree.contains(label: "Diagnostics shown", in: window))
        #expect(routes == [.settings(.diagnostics)])
        let experiments = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "Experiments" })
        experiments.sendActions(for: .touchUpInside)
        #expect(routes == [.settings(.diagnostics), .settings(.experiments)])
        #expect(finalLinks() == ["Diagnostics", "Experiments", "Privacy policy", "Terms", "Licenses"])
        for title in ["Privacy policy", "Terms"] {
            let link = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == title })
            link.sendActions(for: .touchUpInside)
        }
        #expect(pages == [SettingsPage.privacyPolicy, SettingsPage.terms])
        let licenses = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "Licenses" })
        licenses.sendActions(for: .touchUpInside)
        #expect(routes.last == .settings(.licenses))
    }

    @Test func detachedDefaultsWritesRefreshLiveSettingsOnTheMainActor() async throws {
        let defaults = UserDefaults.standard
        let previousEmail = defaults.string(forKey: AccountEmailStore.key)
        defer {
            if let previousEmail { defaults.set(previousEmail, forKey: AccountEmailStore.key) }
            else { defaults.removeObject(forKey: AccountEmailStore.key) }
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = SettingsPage(environment: makeLiveEnvironment(), sceneState: .foregroundActive,
            navigator: ScreenNavigator(open: { _ in }, close: {}))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let before = page.snapshotsApplied
        let email = "detached-\(UUID().uuidString)@example.com"
        await Task.detached {
            UserDefaults.standard.set(email, forKey: AccountEmailStore.key)
        }.value
        try await wait("main-actor Settings refresh") {
            page.snapshotsApplied > before && WindowAccessibilityTree.contains(label: email, in: window)
        }
        #expect(await MainActor.run { Thread.isMainThread })
    }

    private func makeLiveEnvironment() -> AppEnvironment {
        AppEnvironment(
            managementClient: ProjectsFixtureClient(), transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
    }

    private static let fixedClock = MenuPageClock(
        now: { Date(timeIntervalSince1970: 1_795_000_000) },
        sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })

    private func wait(_ description: String, until ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ManagementCallError(message: "Not ready: \(description)")
    }
}
