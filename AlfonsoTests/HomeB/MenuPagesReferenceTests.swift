import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct MenuPagesReferenceTests {
    private static let references = TestFolders.fixtures
        .appendingPathComponent("uikit-port/menus")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "menus").folder

    @Test func longMenuListsScrollUnderTheHomeIndicator() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for state in [MenuPagesLaunchFixture.State.computers, .flows, .permissions] {
            let input = try await MenuPagesLaunchFixture.Input(state: state, minimum: true)
            if state == .computers {
                input.computers.update((1...25).map { index in
                    ComputerStatus(key: "computer-\(index)", name: "Computer \(index)", state: .answering, agentCount: 1)
                })
            }
            let page = MenuPagesLaunchFixture.page(input)
            window.rootViewController = page
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(75))
            window.layoutIfNeeded()
            let scroll = page.scroll
            try #require(scroll.contentSize.height > scroll.bounds.height, "\(state) needs enough rows to scroll")
            let bottom = page.view.safeAreaInsets.bottom
            try #require(bottom > 0)
            #expect(abs(scroll.frame.maxY - page.view.bounds.maxY) <= 0.5, "\(state) clips rows at the safe area")
            #expect(scroll.adjustedContentInset.bottom == bottom, "\(state) must keep the last row reachable above the indicator")
        }
    }

    @Test func unchangedMinimumFixturesDoNotApplyOrConfigureRows() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for state in [MenuPagesLaunchFixture.State.computers, .flows, .shellLines, .permissions] {
            let input = try await MenuPagesLaunchFixture.Input(state: state, minimum: true)
            switch state {
            case .computers: #expect(input.computers.computers.count == 10)
            case .flows: #expect(input.flows.lists.flatMap(\.flows).count == 50)
            case .shellLines: #expect(input.shells.rows.count == 30)
            case .permissions:
                let roster = try #require(input.permissions.page())
                let rows = roster.holders.flatMap { input.permissions.holder($0.key)?.rows ?? [] }
                #expect(rows.count == 100)
            default: Issue.record("Unexpected minimum fixture")
            }
            let time = ManualMenuTime(Date(timeIntervalSince1970: 1_788_000_020))
            defer { time.finish() }
            let page = MenuPagesLaunchFixture.page(input, clock: time.clock)
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            let counts = (page.snapshotsApplied, page.viewsConfigured)
            try #require(counts.0 > 0 && counts.1 > 0)
            for _ in 0..<3 {
                page.refresh()
                page.view.setNeedsLayout()
                page.view.layoutIfNeeded()
            }
            #expect((page.snapshotsApplied, page.viewsConfigured) == counts, "\(state) reconfigured stable content")
        }
    }

    @Test func reentrantRowLayoutCannotOrphanAnEarlierRow() {
        let scroll = MenuRowScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let first = MenuBox(size: CGSize(width: 200, height: 20)) {
            let row = MenuReentrantRow()
            row.onAttach = { scroll.layoutIfNeeded() }
            return row
        }
        let second = MenuBox(size: CGSize(width: 200, height: 20)) { MenuReentrantRow() }
        scroll.apply([first, second], width: 200, sides: 0, top: 0, bottom: 0)
        scroll.layoutIfNeeded()
        #expect(scroll.subviews.filter { $0 is MenuReentrantRow }.count == 2)
        #expect(scroll.viewsConfigured == 2)

        let sharedA = MenuBox(size: CGSize(width: 200, height: 20)) { MenuReentrantRow() }
            .retainingView(for: "shared")
        let sharedB = MenuBox(size: CGSize(width: 200, height: 20)) { MenuReentrantRow() }
            .retainingView(for: "shared")
        scroll.apply([sharedA, sharedB], width: 200, sides: 0, top: 0, bottom: 0)
        scroll.apply([sharedA, sharedB], width: 200, sides: 0, top: 0, bottom: 0)
        #expect(scroll.subviews.filter { $0 is MenuReentrantRow }.count == 2)
        #expect(scroll.viewsConfigured == 5)
    }

    @Test func flowsRedrawAtTheWallClockMinuteNotAtOpenPlusSixtySeconds() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let boundary = Date(timeIntervalSince1970: 120)
        let time = ManualMenuTime(boundary.addingTimeInterval(-20))
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey(); time.finish() }
        let model = FlowsModel(computers: [.init(id: "clock", name: "Studio", client: TimedFlowClient(outcome: "failed"))])
        await model.refresh()
        let page = FlowsPage(model: model, sceneState: .foregroundInactive, clock: time.clock)
        window.rootViewController = page
        window.makeKeyAndVisible()
        try #require(await WatchTestSupport.eventually { time.deadline != nil })
        window.layoutIfNeeded()
        try #require(time.deadline == boundary)
        let before = UIKitComparison.accessibility(in: window).compactMap(\.label)
        #expect(before.contains { $0.contains("just now") })
        let snapshots = page.snapshotsApplied
        time.advance(to: boundary.addingTimeInterval(-1))
        await Task.yield()
        #expect(page.clockRedraws == 0)
        #expect(page.snapshotsApplied == snapshots)
        time.advance(to: boundary)
        try #require(await WatchTestSupport.eventually { page.clockRedraws > 0 })
        window.layoutIfNeeded()
        #expect(page.clockRedraws == 1)
        #expect(page.snapshotsApplied == snapshots + 1)
        #expect(UIKitComparison.accessibility(in: window).compactMap(\.label).contains { $0.contains("1 min ago") })
        #expect(time.deadline == boundary.addingTimeInterval(60))
        time.advance(to: boundary.addingTimeInterval(40))
        await Task.yield()
        #expect(page.clockRedraws == 1)
        #expect(page.snapshotsApplied == snapshots + 1)
    }

    /// The list of two hundred automations would otherwise be laid out anew every minute.
    @Test func aNewMinuteDrawsNoAutomationsWhileItChangesNoWord() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        let time = ManualMenuTime(Date(timeIntervalSince1970: 100))
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey(); time.finish() }
        let model = FlowsModel(computers: [.init(id: "clock", name: "Studio", client: TimedFlowClient(outcome: "succeeded"))])
        await model.refresh()
        let page = FlowsPage(model: model, sceneState: .foregroundInactive, clock: time.clock)
        window.rootViewController = page
        window.makeKeyAndVisible()
        try await readTestProgress("the page's clock didn't start") { time.deadline != nil }
        window.layoutIfNeeded()
        let snapshots = page.snapshotsApplied
        time.advance(to: Date(timeIntervalSince1970: 120))
        try await readTestProgress("the minute didn't reach the page") { page.clockRedraws == 1 }
        window.layoutIfNeeded()
        #expect(page.snapshotsApplied == snapshots)
    }

    @Test func secretGrantAgesUseAnOpenRelativeThirtySecondClock() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let opened = Date(timeIntervalSince1970: 1_700_000_035)
        let time = ManualMenuTime(opened)
        let expiry = Int64(opened.addingTimeInterval(120).timeIntervalSince1970 * 1_000)
        let vault = SecretSessionFixture()
        await vault.vault.always(.secretList, .body("""
            {"secrets":[{"name":"clock-demo","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef",
            "state":"active","host":"example.org","location":"authorization_bearer","grants":[
            {"grant_id":"01HF7YB0000000000000000001","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},
            "coverage":"scope","duration":"hour","expires_at_ms":\(expiry)}]}]}
            """))
        let model = SecretsViewModel(home: .fixed(session: vault.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        let page = SecretsScreen(model: model, sceneState: .foregroundInactive, clock: time.clock)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { time.finish(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try #require(await WatchTestSupport.eventually { time.deadline != nil })
        window.layoutIfNeeded()
        try #require(model.entries.first?.grants.count == 1)
        let initial = page.snapshotsApplied
        #expect(time.deadline == opened.addingTimeInterval(30))
        time.advance(to: opened.addingTimeInterval(5))
        await Task.yield()
        #expect(page.snapshotsApplied == initial && page.clockRedraws == 0)
        time.advance(to: opened.addingTimeInterval(29))
        await Task.yield()
        #expect(page.snapshotsApplied == initial && page.clockRedraws == 0)
        time.advance(to: opened.addingTimeInterval(30))
        try #require(await WatchTestSupport.eventually { page.clockRedraws > 0 })
        #expect(page.snapshotsApplied == initial + 1 && page.clockRedraws == 1)
        #expect(time.deadline == opened.addingTimeInterval(60))
    }

    @Test func secretGrantControlsKeepIdentityAndDispatchTheSelectedTarget() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let opened = Date(timeIntervalSince1970: 1_700_000_035)
        let time = ManualMenuTime(opened)
        let expires = Int64(opened.addingTimeInterval(120).timeIntervalSince1970 * 1_000)
        let firstID = "01HF7YB0000000000000000001"
        let secondID = "01HF7YB0000000000000000002"
        func list(grantIDs: [String]) -> String {
            let grants = grantIDs.map { id in
                """
                {"grant_id":"\(id)","scope":{"owner":"reserved:prefrontal","kind":"head","ref":"H"},
                "coverage":"scope","duration":"hour","expires_at_ms":\(expires)}
                """
            }.joined(separator: ",")
            return """
                {"secrets":[{"name":"first-key","kind":"agent_api_key","incarnation":"0123456789abcdef0123456789abcdef",
                "state":"active","host":"example.org","location":"authorization_bearer","grants":[\(grants)]},
                {"name":"second-key","kind":"agent_api_key","incarnation":"fedcba9876543210fedcba9876543210",
                "state":"active","host":"example.org","location":"authorization_bearer","grants":[]}]}
                """
        }

        let vault = SecretSessionFixture()
        await vault.vault.always(.secretList, .body(list(grantIDs: [firstID, secondID])))
        await vault.vault.always(.secretRevokeGrant, .body(#"{"outcome":"revoked"}"#))
        await vault.vault.always(.secretDelete, .refusal("secret_missing", "permanent"))
        let model = SecretsViewModel(home: .fixed(session: vault.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"),
                                     ownerCheck: .passcode)
        await model.reload()
        let page = SecretsScreen(model: model, sceneState: .foregroundInactive, clock: time.clock)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { time.finish(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        func revokes() -> [SecretActionButton] {
            WindowAccessibilityTree.elements(in: window).compactMap { $0 as? SecretActionButton }
                .filter { $0.accessibilityLabel == "Revoke" }
        }
        func deletion(named name: String) -> SecretActionButton? {
            WindowAccessibilityTree.elements(in: window).compactMap { $0 as? SecretActionButton }
                .first { $0.accessibilityLabel == "Delete \(name)" }
        }
        func confirm(_ label: String) async throws {
            let sheet = try #require(page.presentedViewController as? PaperConfirmationController)
            let control = try #require(controls(in: sheet.view).first { $0.accessibilityLabel == label })
            control.sendActions(for: .touchUpInside)
        }

        try #require(await WatchTestSupport.eventually { time.deadline != nil })
        window.layoutIfNeeded()
        let initial = revokes()
        try #require(initial.count == 2)
        let delete = try #require(deletion(named: "second-key"))
        let parents = initial.map(\.superview)
        let label = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UILabel }
            .first { $0.text?.contains("Ends in 2 min") == true })
        let snapshots = page.snapshotsApplied
        time.advance(to: opened.addingTimeInterval(30))
        try #require(await WatchTestSupport.eventually { page.clockRedraws > 0 })
        #expect(page.snapshotsApplied > snapshots)
        #expect(revokes().elementsEqual(initial, by: { $0 === $1 }))
        #expect(label.text?.contains("Ends in 1 min") == true, "The mounted age label updates in place")
        #expect(deletion(named: "second-key") === delete)

        await vault.vault.always(.secretList, .body(list(grantIDs: [secondID, firstID])))
        await model.reload()
        try await Task.sleep(for: .milliseconds(70))
        let refreshed = revokes()
        #expect(refreshed.elementsEqual(initial.reversed(), by: { $0 === $1 }))
        #expect(initial.enumerated().allSatisfy { $0.element.superview === parents[$0.offset] })
        #expect(deletion(named: "second-key") === delete)

        // The first visible Revoke now belongs to the second grant. Confirm
        // the actual sheet and inspect the destination at the vault boundary.
        let revoke = try #require(refreshed.first)
        try #require(revoke.accessibilityActivate())
        try await Task.sleep(for: .milliseconds(450))
        #expect(await vault.vault.calls(.secretRevokeGrant).isEmpty)
        try await confirm("Revoke")
        try await until { await vault.vault.calls(.secretRevokeGrant).count == 1 && page.presentedViewController == nil }
        #expect(await vault.vault.calls(.secretRevokeGrant).map { $0.params["grant_id"] } == [secondID])

        // Delete asks the vault for the statement before any sheet shows. A
        // refused request shows no sheet and sends nothing more.
        let shownDelete = try #require(deletion(named: "second-key"))
        try #require(shownDelete.accessibilityActivate())
        try await until { await vault.vault.calls(.secretDelete).count == 1 && model.checkingDelete == nil }
        try await Task.sleep(for: .milliseconds(450))
        #expect(page.presentedViewController == nil)
        #expect(model.notice != nil)
        #expect(await vault.vault.calls(.secretDelete).map { $0.params["name"] } == ["second-key"])

        // With a statement issued, the sheet shows, and only its Confirm
        // sends the signed delete.
        let statement = try SecretDeleteStatementReplies.v1(name: "second-key", incarnation: "fedcba9876543210fedcba9876543210")
        await vault.vault.always(.secretDelete, .body(statement))
        let retried = try #require(deletion(named: "second-key"))
        try #require(retried.accessibilityActivate())
        try await until { page.presentedViewController is PaperConfirmationController }
        #expect(await vault.vault.calls(.secretDelete).map { $0.params["name"] } == ["second-key", "second-key"])
        try await confirm("Delete, then verify it’s you")
        try await until { await vault.vault.calls(.secretDelete).count == 3 }
        #expect(await vault.vault.calls(.secretDelete).last?.keys == ["envelope_b64url", "signature_b64url"])
    }

    @Test func flowSheetOpenedFromSecrets() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let vault = SecretSessionFixture()
            let body = try SecretListFlowVectors.body("api_key_flow_grant")
            await vault.vault.always(.secretList, .body(String(decoding: body, as: UTF8.self)))
            let model = SecretsViewModel(home: .fixed(session: vault.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
            await model.reload()
            try #require(model.entries.first?.flowGrants.first?.flowID == "daily-fetch")
            let flows = FlowsModel(computers: [.init(id: "Studio", name: "Studio", client: SecretFlowClient())])
            window.overrideUserInterfaceStyle = style
            window.rootViewController = SecretsScreen(model: model, flows: flows, sceneState: .foregroundInactive)
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(600))
            window.layoutIfNeeded()
            let open = try #require(WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "Open automation daily-fetch" })
            let frame = window.screen.coordinateSpace.convert(open.accessibilityFrame, to: window)
            #expect(window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) != nil)
            try #require(open.accessibilityActivate(), "The installed-flow button did not activate")
            try await Task.sleep(for: .milliseconds(850))
            let capture = try UIKitComparison.capture(window)
            try #require(capture.accessibility.contains { $0.label == "Daily report" })
            let name = "menus-secrets-flow-\(geometry)-\(style == .light ? "light" : "dark")"
            try compare(window, capture: capture, name: name)
            let sheet = try #require(window.rootViewController?.presentedViewController)
            if geometry == "402x874" {
                let flow = try #require(flowSheet(in: sheet))
                let paper = flow.view.convert(flow.view.bounds, to: window)
                #expect(abs(paper.maxY - window.bounds.maxY) <= 0.5, "\(name) leaves a gap between the sheet's paper and the bottom edge")
            }
            checkTaps(in: sheet.view, window: window, name: name)
        }
    }

    @Test func closingSecretFlowReloadsInventoryUnlessTheSheetIsOnlyCovered() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let vault = SecretSessionFixture()
        let body = try SecretListFlowVectors.body("api_key_flow_grant")
        await vault.vault.always(.secretList, .body(String(decoding: body, as: UTF8.self)))
        let model = SecretsViewModel(home: .fixed(session: vault.session(), memberID: SecretFakeVault.memberID, computerName: "Studio"))
        await model.reload()
        let flows = FlowsModel(computers: [.init(id: "Studio", name: "Studio", client: SecretFlowClient())])
        let page = SecretsScreen(model: model, flows: flows, sceneState: .foregroundInactive)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(100))
        let firstRead = await vault.vault.calls(.secretList).count
        try #require(firstRead == 1)
        let open = try #require(WindowAccessibilityTree.elements(in: window).first { $0.accessibilityLabel == "Open automation daily-fetch" })
        try #require(open.accessibilityActivate())
        try await Task.sleep(for: .milliseconds(450))
        let sheet = try #require(page.presentedViewController as? FlowSheet)
        #expect(sheet.presentationController?.delegate == nil)

        let covering = UIViewController()
        covering.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in sheet.present(covering, animated: false) { continuation.resume() } }
        #expect(await vault.vault.calls(.secretList).count == firstRead)
        await withCheckedContinuation { continuation in covering.dismiss(animated: false) { continuation.resume() } }
        #expect(await vault.vault.calls(.secretList).count == firstRead)
        await withCheckedContinuation { continuation in sheet.dismiss(animated: false) { continuation.resume() } }
        try await until { await vault.vault.calls(.secretList).count == firstRead + 1 }
        try await Task.sleep(for: .milliseconds(70))
        #expect(await vault.vault.calls(.secretList).count == firstRead + 1)
    }

    private func until(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition(), "Expected UI or vault action did not complete")
    }

    private func controls(in view: UIView) -> [UIControl] {
        (view as? UIControl).map { [$0] } ?? view.subviews.flatMap { controls(in: $0) }
    }

    private func flowSheet(in controller: UIViewController) -> FlowSheet? {
        if let flow = controller as? FlowSheet { return flow }
        return controller.children.lazy.compactMap(flowSheet(in:)).first
    }

    @Test func menuPagesAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unsupported menu geometry: \(geometry)")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous.makeKey()
        }
        let requested = ProcessInfo.processInfo.environment["ALFONSO_MENU_REFERENCE_STATES"]?
            .split(separator: ",").map(String.init) ?? []
        let states = MenuPagesLaunchFixture.State.allCases.filter {
            !$0.rawValue.hasPrefix("permissions") && (requested.isEmpty || requested.contains($0.rawValue))
        }
        try #require(requested.isEmpty || states.count == Set(requested).count, "Unknown reference state: \(requested)")
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let theme = style == .light ? "light" : "dark"
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                window.traitOverrides.preferredContentSizeCategory = category
                let suffix = category == .large ? "" : "-axl"
                for state in states where category == .large || state.dynamicType {
                    let input = try await MenuPagesLaunchFixture.Input(state: state)
                    let page = MenuPagesLaunchFixture.page(input)
                    window.rootViewController = page
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: .milliseconds(425))
                    if state == .computerConfirm, let computer = page as? ComputerScreen {
                        computer.confirmRemoval(animated: false)
                        try await Task.sleep(for: .milliseconds(250))
                        try #require(await WatchTestSupport.eventually {
                            UIKitComparison.accessibility(in: window).contains { $0.label == "Remove Studio from this phone?" }
                        })
                        try #require(await WatchTestSupport.stands(window))
                    } else {
                        _ = await WatchTestSupport.eventually {
                            UIKitComparison.accessibility(in: window).contains { $0.label?.contains(state.contentLabel) == true }
                        }
                    }
                    window.layoutIfNeeded()
                    let capture = try UIKitComparison.capture(window)
                    let name = "menus-\(state.rawValue)-\(geometry)-\(theme)\(suffix)"
                    let labels = capture.accessibility.compactMap(\.label)
                    let confirmationTitle: String? = switch state {
                    case .computerConfirm: "Remove Studio from this phone?"
                    default: nil
                    }
                    let visibleLabel = confirmationTitle ?? state.contentLabel
                    if !labels.contains(where: { $0.contains(visibleLabel) }) {
                        Issue.record("Unexpected or unready \(name): \(labels.prefix(20))")
                        continue
                    }
                    if let confirmationTitle, geometry != "402x874" {
                        try compare(window, capture: capture, name: name) { elements in
                            // The original capture walked dimmed views that VoiceOver could not reach
                            // behind the system sheet. Check the active form here and the page on its own.
                            guard let index = elements.firstIndex(where: { $0.label == confirmationTitle }) else { return elements }
                            return elements[index...].enumerated().map { order, element in
                                var element = element
                                element.readingOrder = order
                                return element
                            }
                        }
                        try checkConfirmationBlocksBackground(page: page, window: window, labels: labels, name: name)
                    } else {
                        try compare(window, capture: capture, name: name)
                    }
                    checkTaps(in: page.presentedViewController?.view ?? page.view, window: window, name: name)
                }
            }
        }
    }

    private func compare(_ window: UIWindow, capture: UIKitComparison.Capture, name: String,
                         select: (([UIKitComparison.Element]) -> [UIKitComparison.Element])? = nil) throws {
        let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
        let diff = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
        if ProcessInfo.processInfo.environment["ALFONSO_WRITE_MENU_RENDERS"] == "1" {
            try after.writeReferencePNG(capture.png, named: name)
            try capture.writeAccessibility(to: after.folder, named: name)
        }
        let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name,
                                                       review: diff, capture: capture, select: select)
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        if !differences.isEmpty { print("Menu comparison \(name): \(differences.joined(separator: "; "))") }
    }

    private func checkConfirmationBlocksBackground(page: UIViewController, window: UIWindow, labels: [String], name: String) throws {
        let panel = try #require(page.presentedViewController?.presentationController?.presentedView)
        #expect(panel.accessibilityViewIsModal)
        #expect(!labels.contains("Back"), "\(name) exposes the dimmed page to VoiceOver")
        let focused = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIView }
        #expect(!focused.contains { $0.isDescendant(of: page.view) }, "\(name) exposes a dimmed control to VoiceOver")
        func controls(in view: UIView) -> [UIControl] {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return [] }
            return ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls(in:))
        }
        let backgroundControls = controls(in: page.view)
        try #require(backgroundControls.contains { $0.accessibilityLabel == "Back" })
        for control in backgroundControls where control.isEnabled {
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            guard window.bounds.contains(point) else { continue }
            #expect(window.hitTest(point, with: nil)?.isDescendant(of: control) != true,
                    "\(name) lets a tap reach \(control.accessibilityLabel ?? "a control") behind the confirmation")
        }
    }

    private func checkTaps(in root: UIView, window: UIWindow, name: String) {
        func walk(_ view: UIView, clip: CGRect) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            if let control = view as? UIControl, control.isEnabled, let label = control.accessibilityLabel, !visible.isEmpty {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if visible.contains(center) {
                    #expect(window.hitTest(center, with: nil)?.isDescendant(of: control) == true,
                            "\(name) doesn't hit its \(label) control at \(center)")
                }
            }
            let childClip = view.clipsToBounds ? visible : clip
            if !childClip.isEmpty { for child in view.subviews { walk(child, clip: childClip) } }
        }
        walk(root, clip: window.bounds)
    }
}

@MainActor
private final class ManualMenuTime {
    var now: Date
    private(set) var deadline: Date?
    private var waiter: CheckedContinuation<Void, any Error>?
    private var finished = false

    init(_ date: Date) { now = date }

    var clock: MenuPageClock {
        MenuPageClock(now: { self.now }, sleep: { date in
            guard !self.finished else { throw CancellationError() }
            if self.now >= date { return }
            self.deadline = date
            try await withCheckedThrowingContinuation { self.waiter = $0 }
        })
    }

    func advance(to date: Date) {
        now = date
        guard let deadline, date >= deadline else { return }
        let next = waiter
        waiter = nil
        next?.resume()
    }

    func finish() {
        finished = true
        let next = waiter
        waiter = nil
        next?.resume(throwing: CancellationError())
    }
}

private struct TimedFlowClient: ManagementClient {
    let outcome: String

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        Data(#"{"as_of_ms":0,"flows":[{"flow_id":"report","title":"Daily report","state":"enabled","last_run":{"at_ms":60000,"outcome":"\#(outcome)"}}]}"#.utf8)
    }
}

private struct SecretFlowClient: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.flowOverview.rawValue:
            return Data(#"{"as_of_ms":0,"flows":[{"flow_id":"daily-fetch","title":"Daily report","version":7,"state":"enabled","purpose":"Keeps the report current."}]}"#.utf8)
        case FedOperation.flowDetails.rawValue:
            return Data(#"{"flow_id":"daily-fetch","title":"Daily report","version":7,"state":"enabled","purpose":"Keeps the report current.","manifest":{"explanation":"This flow prepares the daily report."}}"#.utf8)
        default: throw ManagementCallError(message: "Not served by the fixture")
        }
    }
}

@MainActor
private final class MenuReentrantRow: UIView {
    var onAttach: (() -> Void)?

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard superview != nil, let onAttach else { return }
        self.onAttach = nil
        onAttach()
    }
}
