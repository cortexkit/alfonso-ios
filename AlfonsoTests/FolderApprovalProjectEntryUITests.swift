import CryptoKit
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct FolderApprovalProjectEntryUITests {
    typealias Visit = ProjectFolderVisit

    @Test(arguments: [false, true])
    func mountedEntriesHandOffTheUnresolvedAttemptAfterReplacingTheProject(independentComputerTap: Bool) async throws {
        let visit = try Visit()
        let client = visit.client
        let effect = "fixture-folder-effect"
        await client.setWrite(.failure(ManagementTrackedCallError(effect: effect, underlying: FolderApprovalDispatchClient.Failure.synthetic)))
        try await withNavigation { firstWindow, firstNavigation in
            let old = pushProject(visit, in: firstNavigation)
            try await readTestProgress { control("Approve…", in: old.view, path: Visit.path) != nil }
            await client.hold(.frame(1))
            defer { Task { await client.release(.frame(1)); await client.release(.frame(2)) } }
            try tap("Approve…", on: old, in: firstWindow, path: Visit.path)
            await client.waitFor(.frame(1))
            old.stop()
            visit.holder = nil
            let rebuilt = visit.makeProjectModel()
            let newPage = projectPage(visit, model: rebuilt, in: firstNavigation)
            firstNavigation.setViewControllers([firstNavigation.viewControllers[0], newPage], animated: false)
            defer { newPage.stop() }
            await client.release(.frame(1))
            #expect(rebuilt.folderApprovals == nil)
            #expect(await client.frames.isEmpty)
            visit.holder = .init()
            try await readTestProgress { control("Approve…", in: newPage.view, path: Visit.path)?.isEnabled == true }

            try await withNavigation { secondWindow, secondNavigation in
                let computer = try pushComputer(visit, in: secondNavigation)
                try await readTestProgress { control("Approve…", in: computer.view, path: Visit.path)?.isEnabled == true }
                let sender: MenuScrollPage = independentComputerTap ? computer : newPage
                let recipient: MenuScrollPage = independentComputerTap ? newPage : computer
                let sendingWindow = independentComputerTap ? secondWindow : firstWindow
                let receivingWindow = independentComputerTap ? firstWindow : secondWindow
                sendingWindow.makeKey()
                await client.hold(.frame(2))
                await client.hold(.reply(2))
                defer { Task { await client.release(.reply(2)) } }
                try tap("Approve…", on: sender, in: sendingWindow, path: Visit.path)
                await client.waitFor(.frame(2))

                let folders = try #require(rebuilt.folderApprovals)
                let reads = await client.readCount
                visit.name = "Workbench"
                try await readTestProgress {
                    labels(on: newPage).contains("Workbench") && labels(on: computer).contains("Workbench")
                }
                #expect(rebuilt.folderApprovals === folders)
                #expect(await client.readCount == reads)
                await client.release(.frame(2))
                await client.waitFor(.reply(2))
                #expect(await client.frames == [.init(method: "approve_root_confirmed", params: [
                    "root": Data(Visit.path.utf8), "expected_registration_epoch": Data(Visit.Inventory.epoch.utf8),
                ])])
                await client.setInventory(try Visit.inventory(replacement: true))
                await client.release(.reply(2))

                receivingWindow.makeKey()
                try await readTestProgress { find("Check status", on: recipient, path: Visit.path) != nil }
                #expect(find("Approve…", on: recipient, path: Visit.path) == nil)
                let lookup = FolderApprovalDispatchClient.EffectLookup(effect: effect, method: "approve_root_confirmed",
                                                                        timeout: SettledMutation.lookupTimeout)
                #expect(await client.lookups == [lookup])

                await client.setInventory(try Visit.Inventory.data(projects: [Visit.Inventory.project(roots: [])]))
                await client.catalogChanged()
                let empty = independentComputerTap ? "No folders for this project." : "No folders."
                try await readTestProgress {
                    recipient.scroll.contentOffset.y = 0
                    return labels(on: recipient).contains(empty)
                }
                #expect(find("Check status", on: recipient, path: Visit.path) != nil)
                #expect(find("Approve…", on: recipient, path: Visit.path) == nil)

                await client.setInventory(nil)
                try tap("Check status", on: recipient, in: receivingWindow, path: Visit.path)
                try await readTestProgress { find("Try again", on: recipient) != nil }
                #expect(find("Check status", on: recipient, path: Visit.path) != nil)
                #expect(find("Approve…", on: recipient, path: Visit.path) == nil)

                await client.setInventory(try Visit.inventory(approved: true))
                try tap("Check status", on: recipient, in: receivingWindow, path: Visit.path)
                try await readTestProgress {
                    find("Check status", on: recipient, path: Visit.path) == nil && labels(on: recipient).contains {
                        $0.hasSuffix("\(Visit.path), Approved")
                    }
                }
                #expect(await client.lookups == [lookup, lookup, lookup])
                #expect(await client.entered == ["approve_root_confirmed", "approve_root_confirmed"])
                #expect(await client.frames.count == 1)
            }
        }
    }

    @Test func backCancelsAnInterruptedReadAndReopenUsesTheNewListing() async throws {
        let visit = try Visit()
        let client = visit.client
        try await withNavigation { window, navigation in
            await client.hold(.read(1))
            defer { Task { await client.release(.read(1)) } }
            let old = pushProject(visit, in: navigation)
            await client.waitFor(.read(1))
            #expect(labels(on: old).contains { $0.hasSuffix("\(Visit.routeRoot), Checking…") })
            old.close?()
            #expect(navigation.topViewController !== old)
            await client.setInventory(try Visit.inventory(approved: true))
            let reopened = pushProject(visit, model: visit.makeProjectModel(), in: navigation)
            try await readTestProgress { labels(on: reopened).contains { $0.hasSuffix("\(Visit.path), Approved") } }
            await client.release(.read(1))
            await WatchTestSupport.settle()
            #expect(reopened.view.window === window)
            #expect(find("Approve…", on: reopened, path: Visit.path) == nil)
            #expect(!labels(on: reopened).contains { $0.hasSuffix(Visit.routeRoot) })
            #expect(visit.projectModel.folderApprovals == nil)
            #expect(await client.frames.isEmpty)
        }
    }

    @Test func aCancelledBackSwipeKeepsThePageAndItsReads() async throws {
        let visit = try Visit(inventory: Visit.inventory(approved: true))
        let client = visit.client
        try await withNavigation { window, navigation in
            let page = pushProject(visit, in: navigation)
            try await readTestProgress {
                labels(on: page).contains { $0.hasSuffix("\(Visit.path), Approved") } && visit.projectModel.packLine != nil
            }
            await WatchTestSupport.settle()
            let shown = labels(on: page)
            let reads = await client.readCount
            let back = CatalogKeyInteractiveBack()
            navigation.delegate = back
            defer { navigation.delegate = nil }
            navigation.popViewController(animated: true)
            try await readTestProgress { back.interactionInFlight }
            back.update(0.4)
            await WatchTestSupport.settle()
            window.layoutIfNeeded()
            #expect(labels(on: page) == shown)
            back.cancel()
            try await readTestProgress { navigation.topViewController === page && navigation.transitionCoordinator == nil }
            await WatchTestSupport.settle()
            #expect(labels(on: page) == shown)
            #expect(await client.readCount == reads)

            navigation.delegate = nil
            navigation.popViewController(animated: false)
            try await readTestProgress { visit.projectModel.folderApprovals == nil }
        }
    }

    @Test(arguments: [false, true])
    func confirmedRouteUsesTheFullPhonePromptAndRereadsAfterRefusal(independentlyApproved: Bool) async throws {
        try await exercisePrompt(independentlyApproved: independentlyApproved, style: .light, category: .large)
    }

    @Test func captureTheProjectFolderLayout() async throws {
        guard let folder = try TestRenders.folder("s5-project-entry") else { return }
        for (style, appearance) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            for (category, size) in [(UIContentSizeCategory.large, "normal"), (.accessibilityExtraExtraExtraLarge, "max")] {
                try await exercisePrompt(independentlyApproved: false, style: style, category: category) { window, page in
                    let device = window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "phone"
                    try save(window, page: page, in: folder, name: "\(device)-04-project-\(appearance)-\(size)")
                }
            }
        }
    }

    private func exercisePrompt(independentlyApproved: Bool, style: UIUserInterfaceStyle, category: UIContentSizeCategory,
                                capture: ((UIWindow, MenuScrollPage) throws -> Void)? = nil) async throws {
        let visit = try Visit()
        let client = visit.client
        let peer = visit.peer
        let prompt = ProjectFolderPrompt()
        let refusal = independentlyApproved ? "write_not_permitted" : "operator_declined"
        await client.setWrite(.failure(ManagementCallError(message: "Internal test refusal", code: refusal)))
        await client.hold(.reply(1))
        defer { Task { await client.release(.reply(1)) } }
        let maker = SoftwareApprovalKeyMaker()
        let signingKey = try maker.makeKey()
        let signer = maker.signer(keyData: signingKey.keyData, publicKey: signingKey.publicKey)
        let registration = ConfigConsentKeyRegistry.Registration(facts: prompt.facts, keyFingerprint: "test", session: 1)
        let approvals = OperatorPresenceService.Approvals(current: { _ in registration }, facts: { _, _ in prompt.facts },
            signer: { _ in signer }, setUp: { _ in Issue.record("Unexpected owner check setup") })
        let defaultsName = "project-folder-confirmation.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        try await withNavigation(style: style, category: category) { window, navigation in
            let root = try #require(window.rootViewController)
            let page = pushProject(visit, in: navigation)
            let presence = OperatorPresencePresentation(root: root, approvals: approvals, closedDefaults: defaults,
                machineIDs: { [:] }, computers: { [peer.presenceComputer(key: Visit.key)] })
            defer { presence.stop() }
            try await readTestProgress("The confirmed paths and controls did not reach the rendered Project page") {
                visit.projectModel.folderApprovals?.state == .loaded && visit.projectModel.packChoices != nil
                    && find("Approve…", on: page, path: Visit.path)?.isEnabled == true
            }
            try capture?(window, page)

            presence.updateState(.foregroundActive)
            try await readTestProgress { await peer.watchCount == 1 }
            let before = try rowFrames(on: page, path: Visit.path)
            try tap("Approve…", on: page, in: window, path: Visit.path)
            await client.waitFor(.reply(1))
            try await readTestProgress { find("Approve…", on: page, path: Visit.path)?.isEnabled == false }
            #expect(try rowFrames(on: page, path: Visit.path) == before)
            #expect(before[2].minY > before[1].minY)
            #expect(root.presentedViewController == nil)
            #expect(maker.signatures == 0)
            #expect(await client.frames == [.init(method: "approve_root_confirmed", params: [
                "root": Data(Visit.path.utf8), "expected_registration_epoch": Data(Visit.Inventory.epoch.utf8),
            ])])

            peer.watch.send(.notice(try prompt.notice()))
            let ownerTitle = "Verify it’s you to approve"
            try await readTestProgress {
                guard let sheet = root.presentedViewController as? OperatorPresenceSheet, sheet.transitionCoordinator == nil else { return false }
                return find(ownerTitle, on: sheet)?.isEnabled == true
            }
            let sheet = try #require(root.presentedViewController as? OperatorPresenceSheet)
            let request = try #require(sheet.prompt.request.legacy)
            #expect(!request.isShared && request.summaryMatchesHash)
            #expect(request.summary == prompt.summary)
            #expect(sheet.prompt.computerName == "Studio")
            #expect(labels(on: sheet).contains("Fonsos and Projects on Studio asks:"))
            #expect(labels(on: sheet).contains(prompt.summary))
            #expect(maker.signatures == 0)

            try tap(independentlyApproved ? ownerTitle : "Decline", on: sheet, in: window)
            try await readTestProgress { await peer.answers.count == 1 && root.presentedViewController == nil }
            let answer = try #require(await peer.answers.first)
            #expect(answer["request_id"] == prompt.id)
            if independentlyApproved {
                #expect(answer["signature"] != nil)
                await client.setInventory(try Visit.inventory(approved: true))
            } else {
                #expect(answer["answer"] == "decline")
            }
            await client.release(.reply(1))
            let notice = independentlyApproved ? "The computer refused the folder approval." : "The folder approval was declined or expired."
            try await readTestProgress { visit.projectModel.folderApprovals?.notice?.message == notice }
            #expect(navigation.topViewController === page)
            #expect(await client.readCount == 3)
            #expect(await client.entered == ["approve_root_confirmed"])
            #expect(await client.frames.count == 1)
            #expect(await peer.watchCount == 1)
            #expect(maker.signatures == (independentlyApproved ? 1 : 0))
            let current = try #require(visit.projectModel.folderApprovals?.scopedProjectRows)
            #expect(current.first?.showsApproved == independentlyApproved)
            #expect(current.last?.showsApproved == true)
            #expect((find("Approve…", on: page, path: Visit.path) == nil) == independentlyApproved)
            #expect(await peer.answers.count == 1)
        }
    }

    private func withNavigation(style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                                run: (UIWindow, UINavigationController) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: {
            let navigation = UINavigationController(rootViewController: UIViewController())
            navigation.setNavigationBarHidden(true, animated: false)
            return navigation
        }) { window, controller in
            let navigation = try #require(controller as? UINavigationController)
            defer {
                for case let page as CatalogProjectPage in navigation.viewControllers { page.stop() }
                for case let page as FolderApprovalsPage in navigation.viewControllers { page.closeVisit() }
            }
            try await run(window, navigation)
        }
    }

    private func projectPage(_ visit: Visit, model: CatalogProjectModel? = nil,
                             in navigation: UINavigationController) -> CatalogProjectPage {
        visit.projectPage(model: model, ownerCheck: {
            Issue.record("The folder action requested a second owner check")
            return .faceID
        }, onBack: { [weak navigation] in navigation?.popViewController(animated: false) })
    }

    private func pushProject(_ visit: Visit, model: CatalogProjectModel? = nil,
                             in navigation: UINavigationController) -> CatalogProjectPage {
        let page = projectPage(visit, model: model, in: navigation)
        navigation.pushViewController(page, animated: false)
        return page
    }

    private func pushComputer(_ visit: Visit, in navigation: UINavigationController) throws -> FolderApprovalsPage {
        let model = try #require(visit.makeFolders())
        let page = FolderApprovalsPage(model: model, computerLabel: { visit.name }, sceneState: .foregroundActive,
            navigator: ScreenNavigator(open: { _ in }, close: { [weak navigation] in
                navigation?.popViewController(animated: false)
            }))
        navigation.pushViewController(page, animated: false)
        return page
    }

    private func labels(on page: MenuScrollPage) -> [String] {
        page.view.layoutIfNeeded()
        guard let window = page.view.window else { return [] }
        return WindowAccessibilityTree.elements(in: window).compactMap { element in
            guard let element = element as? UIView, element.isDescendant(of: page.view) else { return nil }
            return element.accessibilityLabel
        }
    }

    private func control(_ title: String, in view: UIView, path: String? = nil) -> UIControl? {
        if let button = view as? UIControl, button.accessibilityLabel == title,
           path.map({ button.accessibilityValue?.contains($0) == true }) ?? true { return button }
        return view.subviews.lazy.compactMap { control(title, in: $0, path: path) }.first
    }

    private func find(_ title: String, on page: MenuScrollPage, path: String? = nil) -> UIControl? {
        page.view.layoutIfNeeded()
        if let result = control(title, in: page.view, path: path) { return result }
        let scroll = page.scroll
        let original = scroll.contentOffset
        for offset in offsets(in: scroll) {
            scroll.contentOffset.y = offset
            scroll.layoutIfNeeded()
            if let result = control(title, in: page.view, path: path) { return result }
        }
        scroll.contentOffset = original
        return nil
    }

    private func offsets(in scroll: UIScrollView) -> [CGFloat] {
        let end = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let step = max(1, scroll.bounds.height - 44)
        return (0...Int(ceil(end / step))).map { min(end, CGFloat($0) * step) }
    }

    private func tap(_ title: String, on page: MenuScrollPage, in window: UIWindow, path: String? = nil) throws {
        window.layoutIfNeeded()
        let button = try #require(find(title, on: page, path: path))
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

    private func rowFrames(on page: CatalogProjectPage, path: String) throws -> [CGRect] {
        let accessory = try #require(find("Approve…", on: page, path: path))
        func label(_ text: String, in view: UIView) -> UILabel? {
            if let label = view as? UILabel, label.text == text { return label }
            return view.subviews.lazy.compactMap { label(text, in: $0) }.first
        }
        let heading = try #require(label("Folders", in: page.view))
        let root = try #require(label(path, in: page.view))
        let next = try #require(label(Visit.archive, in: page.view))
        return [heading, root, accessory, next].map { $0.convert($0.bounds, to: page.scroll) }
    }

    private func save(_ window: UIWindow, page: MenuScrollPage, in folder: URL, name: String) throws {
        let scroll = page.scroll
        let original = scroll.contentOffset
        defer { scroll.contentOffset = original; window.layoutIfNeeded() }
        window.layoutIfNeeded()
        for (index, offset) in offsets(in: scroll).enumerated() {
            scroll.contentOffset.y = offset
            window.layoutIfNeeded()
            let capture = try UIKitComparison.capture(window)
            let visible = index == 0 ? name : "\(name)-scroll-\(index)"
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: visible)
            try capture.writeAccessibility(to: folder, named: visible)
        }
    }
}

private struct ProjectFolderPrompt {
    let id = "00000000000000000000000000000011"
    let facts = ConfigConsentComputerFacts(computer: String(repeating: "a", count: 64),
        deviceFingerprint: "75877bb41d393b5fb8455ce60ecd8dda", pairingID: "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0:1")
    /// One line, in the form Agents and Projects writes (see the recorded prompts
    /// in Fixtures/projects-place-v1.17/paired-approval-prompts.json). The
    /// daemon refuses a summary that contains a line feed.
    let summary = "Approve for project \"Field Notes\": \"/Users/lee/Writing/Field Notes\"; on ‹Studio›, asked from ‹iPhone›"

    func notice() throws -> Data {
        let hash = SHA256.hash(data: Data(summary.utf8)).map { String(format: "%02x", $0) }.joined()
        return try JSONSerialization.data(withJSONObject: [
            "request_id": id, "asked_by": "Fonsos and Projects", "summary": summary, "summary_sha256": "sha256:\(hash)",
            "expires_at_ms": String(UInt64(Date().addingTimeInterval(298).timeIntervalSince1970 * 1000)),
            "computer": facts.computer, "device_fingerprint": facts.deviceFingerprint, "pairing_id": facts.pairingID,
        ])
    }
}

actor ProjectFolderPeer: ManagementCatalogSource {
    nonisolated let folders: FolderApprovalDispatchClient
    nonisolated let watch = ScriptedWatch()
    private let projectID: String
    private(set) var watchCount = 0
    private(set) var answers: [[String: String]] = []

    init(folders: FolderApprovalDispatchClient, projectID: String) {
        self.folders = folders
        self.projectID = projectID
    }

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
        // The Kind and Memory pack view does not subscribe to session replacements.
        guard includeSessionReplacements else { return AsyncStream { $0.finish() } }
        return await folders.reachabilityChanges(includeSessionReplacements: includeSessionReplacements,
                                                  includeCatalogChanges: includeCatalogChanges)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.projectSetDomain, .projectPackChangePreview, .projectClearPack].contains { $0.rawValue == method }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .projectKinds:
            return catalogData(["kinds": [["domain": "writing", "title": "Writing"]]])
        case .projectGetDomain:
            #expect(params["project_id"] as? String == projectID)
            return catalogData(["projectId": projectID, "domain": "writing"])
        case .projectGetPack:
            #expect(params["project_id"] as? String == projectID)
            return catalogData(["projectId": projectID, "state": "set", "pack": ["name": "@fixture/writing", "version": "1.0.0"],
                                "local": true, "status": ["state": "available", "blocked": false]])
        case .catalogInstalled:
            return catalogData(["packages": []])
        default:
            return try await folders.call(method: method, params: params)
        }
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

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        try await folders.settledOutcome(ofEffect: effect, method: method, timeout: timeout)
    }
}
