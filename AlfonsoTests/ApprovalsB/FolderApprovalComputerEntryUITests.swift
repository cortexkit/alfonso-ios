import CryptoKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct FolderApprovalComputerEntryUITests {
    @Test(arguments: ["unreadable", "malformed", "empty"])
    func reopeningAlwaysShowsTheUnresolvedPathAndCheckStatus(_ evidence: String) async throws {
        let scenario = FolderApprovalScenario(try FolderApprovalScenario.workspace())
        let path = FolderApprovalInventoryFixtures.workspaceRoot
        try await withNavigation { window, navigation in
            let first = try push(scenario.visit(), in: navigation)
            try await readTestProgress { control("Approve…", in: first.view) != nil }
            try tap("Approve…", page: first, window: window, valueContaining: path)
            try await readTestProgress { control("Check status", in: first.view) != nil }
            try tap("Back", page: first, window: window)
            #expect(navigation.topViewController !== first)

            switch evidence {
            case "unreadable": await scenario.client.setInventory(nil)
            case "malformed":
                await scenario.client.setInventory(try FolderApprovalInventoryFixtures.data(workspaces: [["root": 5]]))
            default: await scenario.client.setInventory(try FolderApprovalInventoryFixtures.data())
            }
            let reopened = try push(scenario.visit(), in: navigation)
            let expected = evidence == "empty" ? "No folders." : "Couldn’t read the folders."
            try await readTestProgress { labels(in: reopened.view).contains(expected) }
            #expect(labels(in: reopened.view).contains("Workspace folder, Studio, \(path)"))
            #expect(labels(in: reopened.view).contains("Couldn’t confirm the folder approval."))
            #expect(control("Approve…", in: reopened.view) == nil)
            if evidence != "empty" {
                let retry = await scenario.client.nextRead
                try tap("Try again", page: reopened, window: window)
                try await readTestProgress {
                    await scenario.client.readCount == retry && control("Try again", in: reopened.view) != nil
                }
                #expect(control("Approve…", in: reopened.view) == nil)
            }
            await scenario.client.setInventory(try FolderApprovalScenario.workspace(state: "approved"))
            try tap("Check status", page: reopened, window: window, valueContaining: path)
            try await readTestProgress { labels(in: reopened.view).contains { $0.hasSuffix("\(path), Approved") } }
            #expect(control("Check status", in: reopened.view) == nil)
            #expect(control("Approve…", in: reopened.view) == nil)
            #expect(await scenario.client.frames.map(\.method) == ["approve_workspace_root_confirmed"])
        }
    }

    @Test(arguments: ["back", "background", "inactive"])
    func onlyLeavingThePageOrEnteringBackgroundRevokesTheFinalSend(_ change: String) async throws {
        let scenario = FolderApprovalScenario(try FolderApprovalScenario.workspace())
        await scenario.client.hold(.frame(1))
        defer { Task { await scenario.client.release(.frame(1)) } }
        try await withNavigation { window, navigation in
            let page = try push(scenario.visit(), in: navigation)
            try await readTestProgress { control("Approve…", in: page.view) != nil }
            try tap("Approve…", page: page, window: window)
            try await readTestProgress { await scenario.client.entered.count == 1 }
            switch change {
            case "back": try tap("Back", page: page, window: window)
            case "background": page.setSceneState(.background)
            default: page.setSceneState(.foregroundInactive)
            }
            await scenario.client.release(.frame(1))
            if change == "inactive" {
                try await readTestProgress { control("Check status", in: page.view) != nil }
                #expect(await scenario.client.frames.map(\.method) == ["approve_workspace_root_confirmed"])
            } else {
                try await readTestProgress { await scenario.client.readCount == 3 }
                #expect(await scenario.client.frames.isEmpty)
                let reopened = try push(scenario.visit(), in: navigation)
                try await readTestProgress { control("Approve…", in: reopened.view) != nil }
                #expect(control("Check status", in: reopened.view) == nil)
            }
        }
    }

    @Test(arguments: ["replacement", "withdrawn offer"])
    func reopeningDuringAWaitRequiresTheSameTargetAndACurrentOffer(_ change: String) async throws {
        let scenario = FolderApprovalScenario(try FolderApprovalScenario.workspace())
        let path = FolderApprovalInventoryFixtures.workspaceRoot
        await scenario.client.hold(.reply(1))
        defer { Task { await scenario.client.release(.reply(1)) } }
        try await withNavigation { window, navigation in
            let first = try push(scenario.visit(), in: navigation)
            try await readTestProgress { control("Approve…", in: first.view) != nil }
            try tap("Approve…", page: first, window: window, valueContaining: path)
            try await readTestProgress { await scenario.client.frames.count == 1 }
            try tap("Back", page: first, window: window)
            if change == "replacement" {
                await scenario.client.setInventory(try FolderApprovalScenario.workspace(fileID: "replacement"))
            } else {
                await scenario.client.setOffered([])
            }
            let reopened = try push(scenario.visit(), in: navigation)
            try await readTestProgress {
                let spoken = labels(in: reopened.view)
                return spoken.contains("Workspace folder, Studio, Workspace, \(path)")
                    && spoken.contains("Workspace folder, Studio, \(path)")
            }
            #expect(labels(in: reopened.view).contains("Waiting for confirmation…"))
            #expect(control("Approve…", in: reopened.view) == nil)
            #expect(await scenario.client.frames.map(\.method) == ["approve_workspace_root_confirmed"])
            await scenario.client.release(.reply(1))
        }
    }

    @Test(arguments: [false, true])
    func confirmedRouteUsesThePhoneSpecificSheetAndRereadsAfterRefusal(independentlyApproved: Bool) async throws {
        try await exercisePrompt(approve: independentlyApproved, style: .light, category: .large)
    }

    @Test func captureTheComputerListAndPhoneSpecificConfirmation() async throws {
        guard let folder = try TestRenders.folder("s4-computer-entry-stable-wait") else { return }
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            for (category, size) in [(UIContentSizeCategory.large, "normal"), (.accessibilityExtraExtraExtraLarge, "max")] {
                try await exercisePrompt(approve: false, style: style, category: category, capture: { window, page, name in
                    let device = window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "phone"
                    try save(window, page: page, folder: folder, name: "\(device)-\(name)-\(appearance)-\(size)")
                })
            }
        }
    }

    private func withNavigation(style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                                run: (UIWindow, UINavigationController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: {
            let nav = UINavigationController(rootViewController: UIViewController())
            nav.setNavigationBarHidden(true, animated: false)
            return nav
        }) { window, controller in
            let navigation = try #require(controller as? UINavigationController)
            defer {
                for case let page as FolderApprovalsPage in navigation.viewControllers { page.closeVisit() }
            }
            try await run(window, navigation)
        }
    }

    private func push(_ model: FolderApprovalModel, in navigation: UINavigationController) -> FolderApprovalsPage {
        let label = model.computerLabel
        let page = FolderApprovalsPage(model: model, computerLabel: { label }, sceneState: .foregroundActive,
            navigator: ScreenNavigator(open: { _ in }, close: { [weak navigation] in
                navigation?.popViewController(animated: false)
            }))
        navigation.pushViewController(page, animated: false)
        return page
    }

    private func labels(in view: UIView) -> [String] {
        view.layoutIfNeeded()
        guard let window = view.window else { return [] }
        return WindowAccessibilityTree.elements(in: window).compactMap { element in
            guard let element = element as? UIView, element.isDescendant(of: view) else { return nil }
            return element.accessibilityLabel
        }
    }

    private func control(_ title: String, in view: UIView, valueContaining: String? = nil) -> UIControl? {
        if let button = view as? UIControl, button.accessibilityLabel == title,
           valueContaining.map({ button.accessibilityValue?.contains($0) == true }) ?? true { return button }
        for child in view.subviews {
            if let result = control(title, in: child, valueContaining: valueContaining) { return result }
        }
        return nil
    }

    private func label(_ text: String, in view: UIView) -> UILabel? {
        // At the largest sizes a path has places where its lines may break.
        if let label = view as? UILabel, [text, VisibleCodes.breakingAtSlashes(text)].contains(label.text) { return label }
        for child in view.subviews {
            if let result = label(text, in: child) { return result }
        }
        return nil
    }

    private func rowGeometry(_ title: String, path: String, in page: FolderApprovalsPage) throws -> [CGRect] {
        let path = try #require(label(VisibleCodes.folderPath(path), in: page.view))
        let words = try #require(path.superview)
        let title = try #require(label(title, in: words))
        return [title.convert(title.bounds, to: page.scroll), path.convert(path.bounds, to: page.scroll)]
    }

    private func tap(_ title: String, page: MenuScrollPage, window: UIWindow, valueContaining: String? = nil) throws {
        window.layoutIfNeeded()
        let button = try #require(control(title, in: page.view, valueContaining: valueContaining))
        try #require(button.isEnabled)
        if button.isDescendant(of: page.scroll) {
            page.scroll.scrollRectToVisible(button.convert(button.bounds, to: page.scroll), animated: false)
            window.layoutIfNeeded()
        }
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = try #require(window.hitTest(point, with: nil), "Nothing under \(title)")
        try #require(hit === button || hit.isDescendant(of: button), "The touch did not land on \(title)")
        button.sendActions(for: .touchUpInside)
    }

    private func exercisePrompt(approve: Bool, style: UIUserInterfaceStyle, category: UIContentSizeCategory,
                                capture: ((UIWindow, MenuScrollPage, String) throws -> Void)? = nil) async throws {
        let fixture = FolderApprovalPromptFixture()
        let scenario = FolderApprovalDispatchClient(inventory: try fixture.inventory(approved: false))
        let peer = FolderApprovalPresencePeer(folders: scenario)
        let refusal = approve ? "write_not_permitted" : "operator_declined"
        await scenario.setWrite(.failure(ManagementCallError(message: "Internal test refusal", code: refusal)))
        await scenario.hold(.reply(1))
        defer { Task { await scenario.release(.reply(1)) } }
        let store = CatalogReviewStore()
        store.setLiveBindings(accountID: FolderApprovalScenario.account, computers: [.init(publicKey: fixture.key, client: peer)])
        let binding = try #require(store.binding(accountID: FolderApprovalScenario.account, computerKey: fixture.key))
        let model = FolderApprovalModel(binding: binding, coordinator: FolderApprovalCoordinator(resolveBinding: store.binding),
            computerLabel: "Studio", offerCheck: { _, method in await scenario.offer(method) },
            sessionSerial: { scenario.session.current })

        let maker = SoftwareApprovalKeyMaker()
        let signingKey = try maker.makeKey()
        let signer = maker.signer(keyData: signingKey.keyData, publicKey: signingKey.publicKey)
        let registration = ConfigConsentKeyRegistry.Registration(facts: fixture.facts, keyFingerprint: "test", session: 1)
        let approvals = OperatorPresenceService.Approvals(current: { _ in registration }, facts: { _, _ in fixture.facts },
            signer: { _ in signer }, setUp: { _ in Issue.record("Unexpected owner check setup") })
        let defaultsName = "folder-confirmation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        try await withNavigation(style: style, category: category) { window, navigation in
            let root = try #require(window.rootViewController)
            if let capture {
                let computers = ComputersModel()
                computers.update([.init(key: fixture.key, name: "Studio", state: .answering, agentCount: 0)])
                let access = PhoneOperationsVisit(computerName: "Studio", client: nil, answer: PhoneOperationsPictureFixture.answer())
                let detail = ComputerScreen(computerKey: fixture.key, model: computers, attention: AttentionModel(),
                    snapshot: .init(isReady: true, connectedVia: .lanDirect), canRemove: { true }, operations: access,
                    openFolders: { _ in })
                navigation.setViewControllers([navigation.viewControllers[0], detail], animated: false)
                try await readTestProgress { window.layoutIfNeeded(); return control("Folder approvals", in: detail.view) != nil }
                try capture(window, detail, "01-computer")
            }
            let page = push(model, in: navigation)
            let presence = OperatorPresencePresentation(root: root, approvals: approvals, closedDefaults: defaults,
                machineIDs: { [:] }, computers: { [peer.presenceComputer(key: fixture.key)] })
            defer { presence.stop() }
            presence.updateState(.foregroundActive)
            try await readTestProgress("The fake watch and folder control did not open") {
                guard await peer.watchCount == 1 else { return false }
                window.layoutIfNeeded()
                return control("Approve…", in: page.view, valueContaining: fixture.path) != nil
            }
            try capture?(window, page, "02-folders")
            let workspaceGeometry = try rowGeometry("Writing", path: fixture.workspace, in: page)
            let tappedGeometry = try rowGeometry("Field Notes", path: fixture.path, in: page)
            let archiveGeometry = try rowGeometry("Field Notes", path: fixture.archive, in: page)
            let oldButton = try #require(control("Approve…", in: page.view, valueContaining: fixture.path))
            let oldAccessory = oldButton.convert(oldButton.bounds, to: page.scroll)
            try tap("Approve…", page: page, window: window, valueContaining: fixture.path)
            try await readTestProgress {
                guard await scenario.frames.count == 1 else { return false }
                return control("Approve…", in: page.view, valueContaining: fixture.path)?.isEnabled == false
            }
            let sent = try #require(await scenario.frames.first)
            #expect(sent.method == "approve_root_confirmed")
            #expect(sent.params == ["root": Data(fixture.path.utf8), "expected_registration_epoch": Data(FolderApprovalScenario.epoch.utf8)])
            #expect(maker.signatures == 0)
            #expect(root.presentedViewController == nil)
            #expect(try rowGeometry("Writing", path: fixture.workspace, in: page) == workspaceGeometry)
            #expect(try rowGeometry("Field Notes", path: fixture.path, in: page) == tappedGeometry)
            #expect(try rowGeometry("Field Notes", path: fixture.archive, in: page) == archiveGeometry)
            let disabled = try #require(control("Approve…", in: page.view, valueContaining: fixture.path))
            #expect(disabled.convert(disabled.bounds, to: page.scroll) == oldAccessory)
            let pathLabel = try #require(label(fixture.path, in: page.view))
            let words = try #require(pathLabel.superview)
            let waiting = try #require(label("Waiting for confirmation…", in: words))
            #expect(waiting.frame.minY >= pathLabel.frame.maxY)
            #expect(labels(in: page.view).contains { $0.hasSuffix("\(fixture.path), Waiting for confirmation…") })
            #expect(labels(in: page.view).contains { $0.hasSuffix("\(fixture.archive), Approved") })
            disabled.sendActions(for: .touchUpInside)
            oldButton.sendActions(for: .touchUpInside)
            peer.watch.send(.notice(try fixture.notice()))
            let ownerTitle = "Verify it’s you to approve"
            try await readTestProgress("The original phone-specific prompt did not open") {
                guard let sheet = root.presentedViewController as? OperatorPresenceSheet, sheet.transitionCoordinator == nil else { return false }
                window.layoutIfNeeded()
                return control(ownerTitle, in: sheet.view)?.isEnabled == true
            }
            let sheet = try #require(root.presentedViewController as? OperatorPresenceSheet)
            let request = try #require(sheet.prompt.request.legacy)
            #expect(request.summaryMatchesHash)
            #expect(!sheet.prompt.request.isShared)
            #expect(sheet.prompt.computerName == "Studio")
            #expect(labels(in: sheet.view).contains("Fonsos and Projects on Studio asks:"))
            #expect(request.summary == fixture.summary)
            #expect(labels(in: sheet.view).contains(fixture.summary))
            #expect(maker.signatures == 0)
            try capture?(window, sheet, "03-confirm")

            try tap(approve ? ownerTitle : "Decline", page: sheet, window: window)
            try await readTestProgress { await peer.answers.count == 1 && root.presentedViewController == nil }
            let answer = try #require(await peer.answers.first)
            #expect(answer["request_id"] == fixture.id)
            #expect(maker.signatures == (approve ? 1 : 0))
            if approve {
                #expect(answer["signature"] != nil)
                await scenario.setInventory(try fixture.inventory(approved: true))
            } else {
                #expect(answer["answer"] == "decline")
            }
            await scenario.release(.reply(1))
            let message = approve ? "The computer refused the folder approval." : "The folder approval was declined or expired."
            try await readTestProgress { labels(in: page.view).contains(message) }
            #expect(navigation.topViewController === page)
            #expect(await scenario.readCount == 3)
            #expect(await scenario.frames.count == 1)
            #expect(await scenario.entered == ["approve_root_confirmed"])
            #expect(await peer.watchCount == 1)
            #expect(maker.signatures == (approve ? 1 : 0))
            let approvedPath = labels(in: page.view).contains { $0.hasSuffix("\(fixture.path), Approved") }
            #expect(approvedPath == approve)
            #expect((control("Approve…", in: page.view, valueContaining: fixture.path) != nil) == !approve)
            #expect(control("Approve…", in: page.view, valueContaining: fixture.workspace) != nil)
        }
    }

    private func save(_ window: UIWindow, page: MenuScrollPage, folder: URL, name: String) throws {
        let scroll = page.scroll
        let original = scroll.contentOffset
        defer { scroll.contentOffset = original; window.layoutIfNeeded() }
        scroll.contentOffset.y = 0
        window.layoutIfNeeded()
        let end = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let part = max(1, scroll.bounds.height - 44)
        let count = Int(ceil(end / part))
        for i in 0...count {
            scroll.contentOffset.y = min(end, CGFloat(i) * part)
            window.layoutIfNeeded()
            let capture = try UIKitComparison.capture(window)
            let visible = i == 0 ? name : "\(name)-scroll-\(i)"
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: visible)
            try capture.writeAccessibility(to: folder, named: visible)
        }
    }
}

private struct FolderApprovalPromptFixture {
    let id = "00000000000000000000000000000010"
    let key = String(repeating: "a", count: 64)
    let path = "/Users/lee/Writing/Field Notes"
    let archive = "/Volumes/Archive/Field Notes"
    let workspace = "/Users/lee/Writing"
    let facts: ConfigConsentComputerFacts

    init() {
        facts = ConfigConsentComputerFacts(computer: key, deviceFingerprint: "75877bb41d393b5fb8455ce60ecd8dda",
                                           pairingID: "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1")
    }

    /// One line, in the form Agents and Projects writes (see the recorded prompts
    /// in Fixtures/projects-place-v1.17/paired-approval-prompts.json). The
    /// daemon refuses a summary that contains a line feed.
    var summary: String { "Approve for project \"Field Notes\": \"\(path)\"; on ‹Studio›, asked from ‹iPhone›" }

    func notice() throws -> Data {
        let hash = SHA256.hash(data: Data(summary.utf8)).map { String(format: "%02x", $0) }.joined()
        return try JSONSerialization.data(withJSONObject: [
            "request_id": id, "asked_by": "Fonsos and Projects", "summary": summary, "summary_sha256": "sha256:\(hash)",
            "expires_at_ms": String(UInt64(Date().addingTimeInterval(298).timeIntervalSince1970 * 1000)),
            "computer": facts.computer, "device_fingerprint": facts.deviceFingerprint, "pairing_id": facts.pairingID,
        ])
    }

    func inventory(approved: Bool) throws -> Data {
        typealias Inventory = FolderApprovalInventoryFixtures
        let atlas = "/Users/lee/Projects/Atlas"
        var fieldNotes = Inventory.project(roots: [path, archive], records: [
            Inventory.record(root: path, state: approved ? "approved" : "unapproved"),
            Inventory.record(root: archive, state: "approved"),
        ])
        fieldNotes["name"] = "Field Notes"
        var atlasProject = Inventory.project(id: "atlas", roots: [atlas], records: [Inventory.record(root: atlas, state: "approved")])
        atlasProject["name"] = "Atlas"
        var writing = Inventory.workspace(root: workspace)
        writing["name"] = "Writing"
        return try Inventory.data(projects: [fieldNotes, atlasProject], workspaces: [writing])
    }
}

private actor FolderApprovalPresencePeer: ManagementCatalogSource {
    nonisolated let folders: FolderApprovalDispatchClient
    nonisolated let watch = ScriptedWatch()
    private(set) var watchCount = 0
    private(set) var answers: [[String: String]] = []

    init(folders: FolderApprovalDispatchClient) { self.folders = folders }

    nonisolated func presenceComputer(key: String) -> OperatorPresenceService.Computer {
        .init(id: key, name: "Studio", identity: ObjectIdentifier(self), client: self, availability: { .offered },
              changes: { AsyncStream { _ in } }, openWatch: { await self.openWatch() },
              liveSession: { self.folders.session.current })
    }

    private func openWatch() -> OperatorPresenceSubscription {
        watchCount += 1
        return OperatorPresenceSubscription(watch: watch, session: folders.session.current, includesShared: false)
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        await folders.reachabilityChanges(includeSessionReplacements: includeSessionReplacements,
                                          includeCatalogChanges: includeCatalogChanges)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await folders.call(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await folders.callTracked(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if method == FedOperation.presenceAnswer.rawValue {
            try #require(dispatchAllowed?() == true)
            answers.append(params.compactMapValues { $0 as? String })
            return ManagementTrackedReply(body: Data("{}".utf8), effect: nil)
        }
        return try await folders.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
    }
}

extension FolderApprovalComputerEntryUITests {
    /// A refusal that arrives after Back is shown on the next visit beside
    /// the folder's path, without a button, and not on the visit after that.
    @Test func aRefusalAfterLeavingIsShownOnceBesideItsPathWithoutAButton() async throws {
        let scenario = FolderApprovalScenario(try FolderApprovalScenario.workspace())
        let path = FolderApprovalInventoryFixtures.workspaceRoot
        let binding = try #require(scenario.store.binding(accountID: FolderApprovalScenario.account,
                                                          computerKey: FolderApprovalScenario.key))
        await scenario.client.setWrite(.failure(ManagementCallError(message: "private", code: "operator_declined")))
        await scenario.client.hold(.reply(1))
        defer { Task { await scenario.client.releaseAll() } }
        try await withNavigation { window, navigation in
            let first = try push(scenario.visit(), in: navigation)
            try await readTestProgress { control("Approve…", in: first.view) != nil }
            try tap("Approve…", page: first, window: window, valueContaining: path)
            try await readTestProgress { await scenario.client.frames.count == 1 }
            try tap("Back", page: first, window: window)
            #expect(navigation.topViewController !== first)
            await scenario.client.release(.reply(1))
            try await readTestProgress { scenario.coordinator.statuses(on: binding, in: .computer).isEmpty }

            let reopened = try push(scenario.visit(), in: navigation)
            try await readTestProgress { labels(in: reopened.view).contains(FolderApprovalRefusal.declined) }
            #expect(labels(in: reopened.view).contains("Workspace folder, Studio, \(path)"))
            #expect(control("Check status", in: reopened.view) == nil)
            try await readTestProgress { control("Approve…", in: reopened.view) != nil }
            try tap("Back", page: reopened, window: window)

            let third = try push(scenario.visit(), in: navigation)
            try await readTestProgress { control("Approve…", in: third.view) != nil }
            #expect(!labels(in: third.view).contains(FolderApprovalRefusal.declined))
            #expect(!labels(in: third.view).contains("Workspace folder, Studio, \(path)"))
            #expect(await scenario.client.frames.map(\.method) == ["approve_workspace_root_confirmed"])
        }
    }
}
