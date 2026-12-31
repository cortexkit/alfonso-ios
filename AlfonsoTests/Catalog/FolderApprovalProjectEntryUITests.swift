import CryptoKit
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FolderApprovalProjectEntryUITests {
    typealias Visit = ProjectFolderVisit

    @Test(arguments: ["move", "project", "disappear"])
    func aChangedHolderClosesAnUnconfirmedFolderSheet(_ change: String) async throws {
        let visit = try Visit(holder: nil)
        try await withNavigation { _, navigation in
            let page = pushProject(visit, in: navigation)
            let model = visit.projectModel
            #expect(model.folderApprovals == nil)
            #expect(await visit.client.reads == 0)
            visit.holder = .init()
            try await readTestProgress { find("Approve…", on: page, path: Visit.path) != nil }
            let approve = try #require(find("Approve…", on: page, path: Visit.path))
            approve.sendActions(for: .touchUpInside)
            try await readTestProgress { model.folderApprovals?.page?.sheet?.approve != nil }
            let folders = try #require(model.folderApprovals)
            let sheet = try #require(folders.page?.sheet)
            model.projectHolderWillChange()
            visit.holder = switch change {
            case "move": .init(key: "other-computer")
            case "project": .init(projectID: "pj-birch")
            default: nil
            }
            // A tap on the former sheet cannot act after its visit has been closed.
            folders.approve(sheet.id)
            try await readTestProgress { page.presentedViewController == nil }
            #expect(model.folderApprovals == nil)
            #expect(await visit.client.calls == 0)
            visit.holder = .init()
            try await readTestProgress { model.folderApprovals?.page?.projects.count == 2 }
            #expect(folders.page == nil)
        }
    }


    @Test func backCancelsAnInterruptedReadAndReopenUsesTheNewListing() async throws {
        let visit = try Visit()
        let client = visit.client
        try await withNavigation { window, navigation in
            await client.hold(.read(1))
            defer { Task { await client.release(.read(1)) } }
            let old = pushProject(visit, in: navigation)
            try await readTestProgress { await client.reached.contains(.read(1)) }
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
            let reads = await client.reads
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
            #expect(await client.reads == reads)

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
        await client.setReply(.failure(ManagementCallError(message: "Internal test refusal", code: refusal)))
        await client.hold(.reply(1))
        defer { Task { await client.release(.reply(1)) } }
        let maker = SoftwareApprovalKeyMaker()
        let signingKey = try maker.makeKey()
        let signer = maker.signer(keyData: signingKey.keyData, publicKey: signingKey.publicKey)
        let registration = ConfigConsentKeyRegistry.Registration(facts: prompt.facts, keyFingerprint: "test", session: 7)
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
                visit.projectModel.folderApprovals?.page?.projects.count == 2 && visit.projectModel.packChoices != nil
                    && find("Approve…", on: page, path: Visit.path)?.isEnabled == true
            }
            try capture?(window, page)

            presence.updateState(.foregroundActive)
            try await readTestProgress { await peer.watchCount == 1 }
            try tap("Approve…", on: page, in: window, path: Visit.path)
            try await readTestProgress {
                guard let confirmation = page.presentedViewController as? MenuScrollPage,
                      confirmation.transitionCoordinator == nil else { return false }
                return find("Approve", on: confirmation)?.isEnabled == true
            }
            let confirmation = try #require(page.presentedViewController as? MenuScrollPage)
            try tap("Approve", on: confirmation, in: window)
            try await readTestProgress { await client.reached.contains(.reply(1)) && page.presentedViewController == nil }
            #expect(find("Approve…", on: page, path: Visit.path) == nil)
            #expect(root.presentedViewController == nil)
            #expect(maker.signatures == 0)
            #expect(await client.frames == [.init(session: 7, method: "approve_root_confirmed", params: [
                "root": Data(Visit.path.utf8), "expected_registration_epoch": Data(PretendFolders.epoch.utf8),
            ])])

            peer.watch.send(.notice(try prompt.notice()))
            let ownerTitle = "Approve, then verify it’s you"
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
            try await readTestProgress {
                guard let row = visit.projectModel.folderApprovals?.page?.projects.first else { return false }
                return independentlyApproved ? row.status.map { CauseText().string($0) } == "Approved"
                    : row.why.map { CauseText().string($0) } == "You didn’t approve it."
            }
            #expect(navigation.topViewController === page)
            #expect(await client.reads == 3)
            #expect(await client.frames.count == 1)
            #expect(await peer.watchCount == 1)
            #expect(maker.signatures == (independentlyApproved ? 1 : 0))
            let current = try #require(visit.projectModel.folderApprovals?.page?.projects)
            #expect((current.first?.status.map { CauseText().string($0) } == "Approved") == independentlyApproved)
            #expect(current.last?.status.map { CauseText().string($0) } == "Approved")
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
    let summary = "Approve for project \"Field Notes\": \"/work/Field Notes\"; on ‹Studio›, asked from ‹iPhone›"

    func notice() throws -> Data {
        let hash = SHA256.hash(data: Data(summary.utf8)).map { String(format: "%02x", $0) }.joined()
        return try JSONSerialization.data(withJSONObject: [
            "request_id": id, "asked_by": "Fonsos and Projects", "summary": summary, "summary_sha256": "sha256:\(hash)",
            "expires_at_ms": String(UInt64(Date().addingTimeInterval(298).timeIntervalSince1970 * 1000)),
            "computer": facts.computer, "device_fingerprint": facts.deviceFingerprint, "pairing_id": facts.pairingID,
        ])
    }
}
