import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct PersonalizationPageTests: AsyncPredicateTestWaits {
    @Test func rowsOpenPagesAndEditorsAtTheirVisibleTouchTargets() async throws {
        let folder = try TestRenders.folder("personalization")
        let variants: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = folder == nil
            ? [("light", .light, .large)]
            : [("light", .light, .large), ("dark", .dark, .large), ("ax5", .light, .accessibilityExtraExtraExtraLarge)]
        let snapshot = Data(#"{"token":"u1:render","unchanged":false,"user":{"name":"Robin","addressAs":"Robin","computerSavviness":3,"verbosity":"concise","timeZone":"Europe/Madrid"},"expertise":[{"scope":{"kind":"workspace","id":"studio"},"text":"Comfortable with design and research"},{"scope":{"kind":"project","id":"project"},"text":"Learning Rust and SQLite"}]}"#.utf8)
        let client = ProfileComputer(read: snapshot, operations: [.userGet, .userSet], write: .answer(snapshot))
        let store = UserProfileStore(computers: { [.init(id: "home", client: client)] }, permitsWrites: true)
        store.refresh()
        try #require(await eventually { store.canEdit })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (variant, style, category) in variants {
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            let previous = scene.windows.first(where: \.isKeyWindow)
            let home = UIViewController()
            home.view.backgroundColor = PaperPalette.paper
            let navigation = UINavigationController(rootViewController: home)
            navigation.setNavigationBarHidden(true, animated: false)
            window.rootViewController = navigation
            window.makeKeyAndVisible()
            defer { window.isHidden = true; previous?.makeKey() }

            let navigator = ScreenNavigator(open: { _ in }, close: { [weak navigation] in
                navigation?.popViewController(animated: false)
            })
            let profileRow = UIButton(type: .system)
            profileRow.setTitle("Personalization", for: .normal)
            profileRow.accessibilityLabel = "Personalization"
            home.view.addSubview(profileRow)
            profileRow.frame = CGRect(x: 24, y: 120, width: 230, height: 56)
            profileRow.addAction(UIAction { [weak navigation] _ in
                guard let navigation else { return }
                push("Personalization", variant: variant, in: navigation) {
                    PersonalizationPage(store: store, navigator: navigator, content: .profile {
                        [weak navigation] in
                        guard let navigation else { return }
                        push("What you know", variant: variant, in: navigation) {
                            PersonalizationPage(store: store, navigator: navigator, content: .expertise {
                                [.init(kind: .workspace, id: "studio", name: "Example Studio"),
                                 .init(kind: .project, id: "project", name: "Sample iOS"),
                                 .init(kind: .project, id: "new", name: "Another Project")]
                            })
                        }
                    })
                }
            }, for: .touchUpInside)
            try tap(profileRow, in: window)
            let page = try #require(navigation.topViewController as? PersonalizationPage)
            try render(window, folder: folder, name: "profile-\(variant)")
            for (row, name) in [("What Fonsos call you", "address"), ("How technical you are", "technical"),
                                ("Reply length", "reply-length"), ("Time zone", "time-zone")] {
                let button = try control(row, in: page.view)
                if category.isAccessibilityCategory {
                    reveal(button, in: window)
                    try render(window, folder: folder, name: "profile-\(variant)-\(name)-row")
                }
                try tap(button, in: window)
                try #require(await eventually {
                    page.presentedViewController is ProfileEditSheet && page.presentedViewController?.transitionCoordinator == nil
                })
                let sheet = try #require(page.presentedViewController as? ProfileEditSheet)
                if name == "address" {
                    let input = try #require(descendants(of: sheet.view).compactMap { $0 as? UITextField }.first)
                    #expect(input.isFirstResponder)
                    try render(window, folder: folder, name: "\(name)-\(variant)")
                    input.insertText(" A")
                    #expect(input.text == "Robin A")
                } else {
                    if name == "time-zone" {
                        try tap(try control("Use this phone's time zone", in: sheet.view), in: window)
                    }
                    try render(window, folder: folder, name: "\(name)-\(variant)")
                }
                let changed = sheet.isModalInPresentation
                try tap(try control("Close", in: sheet.view), in: window)
                if changed { try await discard(over: sheet, in: window) }
                try #require(await eventually { page.presentedViewController == nil })
            }
            let expertiseRow = try control("What you know", in: page.view)
            if category.isAccessibilityCategory {
                reveal(expertiseRow, in: window)
                try render(window, folder: folder, name: "profile-\(variant)-expertise-row")
            }
            try tap(expertiseRow, in: window)
            let expertise = try #require(navigation.topViewController as? PersonalizationPage)
            let empty = try control("Another Project", in: expertise.view)
            #expect(empty.accessibilityValue == "Not set")
            try render(window, folder: folder, name: "expertise-\(variant)")
            try tap(try control("Sample iOS", in: expertise.view), in: window)
            try #require(await eventually {
                expertise.presentedViewController is ProfileEditSheet && expertise.presentedViewController?.transitionCoordinator == nil
            })
            let sheet = try #require(expertise.presentedViewController as? ProfileEditSheet)
            let input = try #require(descendants(of: sheet.view).compactMap { $0 as? UITextField }.first)
            #expect(input.text == "Learning Rust and SQLite")
            try render(window, folder: folder, name: "expertise-edit-\(variant)")
            try tap(try control("Close", in: sheet.view), in: window)
            try #require(await eventually { expertise.presentedViewController == nil })
        }
    }

    private func discard(over sheet: UIViewController, in window: UIWindow) async throws {
        try #require(await eventually {
            sheet.presentedViewController is PaperConfirmationController && sheet.presentedViewController?.transitionCoordinator == nil
        })
        try tap(try control("Discard", in: try #require(sheet.presentedViewController).view), in: window)
    }

    @Test(arguments: [false, true])
    func anUnconfirmedSaveKeepsTheSheetOpenWithItsTypedText(readFails: Bool) async throws {
        let held = Data(#"{"token":"u1:held","unchanged":false,"user":{"name":"Ada"},"expertise":[]}"#.utf8)
        let client = ProfileComputer(read: held, operations: [.userGet, .userSet],
                                     write: .loseReplyThenRead(readFails ? Data() : held))
        let store = UserProfileStore(computers: { [.init(id: "home", client: client)] }, permitsWrites: true)
        store.refresh()
        try #require(await eventually { store.canEdit })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let page = PersonalizationPage(store: store, navigator: ScreenNavigator(open: { _ in }, close: {}),
                                       content: .profile(openExpertise: {}))
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        window.layoutIfNeeded()
        try tap(try control("Your name", in: page.view), in: window)
        try #require(await eventually {
            page.presentedViewController is ProfileEditSheet && page.presentedViewController?.transitionCoordinator == nil
        })
        let sheet = try #require(page.presentedViewController as? ProfileEditSheet)
        let input = try #require(descendants(of: sheet.view).compactMap { $0 as? UITextField }.first)
        input.insertText(" Example")
        let save = try #require(descendants(of: sheet.view).compactMap { $0 as? UIButton }.first { $0.currentTitle == "Save" })
        save.sendActions(for: .touchUpInside)
        try #require(await eventually { await client.writes.count == 1 })
        await client.loseReply()
        try #require(await eventually { save.currentTitle == "Save" })
        sheet.view.layoutIfNeeded()

        #expect(page.presentedViewController === sheet && !sheet.isBeingDismissed, "an unconfirmed save closed as if it worked")
        #expect(input.text == "Ada Example" && input.isEnabled)
        let lines = descendants(of: sheet.view).compactMap { $0 as? UILabel }.filter { !$0.isHidden }.compactMap(\.text)
        #expect(lines.contains("This change couldn’t be confirmed."))
        #expect(await client.writes.count == 1)
    }

    private func push(_ name: String, variant: String, in navigation: UINavigationController, make: () -> UIViewController) {
        let start = ProcessInfo.processInfo.systemUptime
        let page = make()
        navigation.pushViewController(page, animated: false)
        navigation.view.layoutIfNeeded()
        page.view.layoutIfNeeded()
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        print("Personalization first open (\(variant)): \(name) \(String(format: "%.2f", elapsed)) ms main thread")
    }

    private func control(_ label: String, in view: UIView) throws -> UIControl {
        try #require(descendants(of: view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == label })
    }

    private func tap(_ control: UIControl, in window: UIWindow) throws {
        reveal(control, in: window)
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = try #require(window.hitTest(point, with: nil), "Nothing under \(control.accessibilityLabel ?? "control")")
        try #require(hit === control || hit.isDescendant(of: control), "\(type(of: hit)) covers \(control.accessibilityLabel ?? "control")")
        control.sendActions(for: .touchUpInside)
    }

    private func reveal(_ control: UIControl, in window: UIWindow) {
        var parent = control.superview
        while let view = parent {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds.insetBy(dx: 0, dy: -4), to: scroll), animated: false)
            }
            parent = view.superview
        }
        window.layoutIfNeeded()
    }

    private func descendants(of view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }

    private func render(_ window: UIWindow, folder: URL?, name: String) throws {
        guard let folder else { return }
        let artifact = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(artifact.png, named: name)
        try artifact.writeAccessibility(to: folder, named: name)
    }
}
