import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The ask page: who it says is asking, that it draws an ask the home screen
/// already holds at once, and the zoom between an agent page's note and the
/// page.
@MainActor
struct AskPageTests {
    private func record(_ json: String) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: Data(json.utf8))
    }

    /// The page names the agent whose session asked. A worker's ask names its
    /// lead agent, though the worker's own session is listed too. An agent the
    /// home screen doesn't list is named plainly, never by an id.
    @Test func thePageNamesWhoIsAsking() throws {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "lead", name: "ALF", harness: "opencode", session: "ses_lead", creature: nil),
            .init(agentID: "worker", name: "Worker", harness: "broca", session: "ses_worker", creature: nil),
            .init(agentID: "pi", name: "Pi", harness: "pi", session: "ses_pi", creature: nil),
        ])
        let byPi = try record(LiveUpdateTestRecords.pending(id: "ask_a", session: "ses_pi"))
        #expect(AskAsker.resolve(byPi, in: directory).title == "Pi asks")

        var byWorker = try record(LiveUpdateTestRecords.pending(id: "ask_b", session: "ses_worker"))
        byWorker.headAgentId = "lead"
        #expect(AskAsker.resolve(byWorker, in: directory).title == "One of ALF's workers asks",
                "a worker's ask named the worker rather than its lead agent")

        byWorker.headAgentId = "agent_gone"
        #expect(AskAsker.resolve(byWorker, in: directory).title == "A worker asks")

        let byStranger = try record(LiveUpdateTestRecords.pending(id: "ask_c", session: "ses_elsewhere"))
        let stranger = AskAsker.resolve(byStranger, in: directory)
        #expect(stranger.title == "A Fonso asks")
        #expect(stranger.tint == .neutral)
    }

    /// An ask the home screen holds draws on the screen's first layout, so the
    /// page grows out of its note with the question on it. The control is the
    /// same screen without it: every read fails, so that screen can only end
    /// on the page saying its computer isn't answering.
    @Test func aHeldAskDrawsAtOnce() async throws {
        let client = LiveUpdateTestClient()
        await client.setFailGets(true)
        let environment = AppEnvironment(
            managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let held = try record(LiveUpdateTestRecords.pending(id: "ask_a", session: "ses_pi"))

        do {
            let (unseeded, previous) = try await mount(screen(environment)) { window in
                #expect(title(window) == AskRecordScreen.loadingTitle, "the control didn't start out waiting")
            }
            defer { unseeded.isHidden = true; previous.makeKey() }
            try await requireEventually { title(unseeded) == AskRecordScreen.unreachableTitle }
        }

        let (seeded, previous) = try await mount(screen(environment, initial: held)) { window in
            #expect(title(window) == "Ask", "a held ask waited for a read before drawing")
        }
        seeded.isHidden = true
        previous.makeKey()
    }

    /// A page whose computer isn't answering says so, and keeps asking: once
    /// the computer answers, the ask opens on the page by itself, with no tap.
    @Test func anAskWhoseComputerIsOfflineOpensOnceItAnswers() async throws {
        let client = LiveUpdateTestClient()
        await client.setFailGets(true)
        await client.setRecord(LiveUpdateTestRecords.pending(id: "ask_a", session: "ses_pi"), forRequestID: "ask_a")
        let environment = AppEnvironment(
            managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        let screen = screen(environment)
        screen.retryInterval = .milliseconds(50)
        let (window, previous) = try await mount(screen)
        defer { window.isHidden = true; previous.makeKey() }

        try await requireEventually { title(window) == AskRecordScreen.unreachableTitle }
        await client.setFailGets(false)
        try await requireEventually { title(window) == "Ask" }
    }

    /// The words of the page that can't show a record: a computer that isn't
    /// answering is named and never called a withdrawn ask, and neither page
    /// shows the record's id.
    @Test func aRecordThatCantBeShownNamesItsComputer() {
        typealias V = RecordOpenProblem
        #expect(V.unreachableTitle("Test VM") == "Can't reach Test VM")
        #expect(V.unreachableTitle(nil) == "Can't reach the computer")
        #expect(V.unreachableDetail("Test VM", .ask) == "This ask opens as soon as Test VM answers again.")
        #expect(V.unreachableDetail(nil, .approval) == "This approval opens as soon as the computer answers again.")
        #expect(!V.unreachableDetail("Test VM", .ask).contains("withdrawn"))
        #expect(V.goneDetail("home-mac", .ask) == "home-mac no longer has it. It may have been withdrawn.")
        #expect(V.goneDetail(nil, .ask) == "No paired computer has it. It may have been withdrawn.")
        #expect(V.name(1, in: ["home-mac", " Test VM "]) == "Test VM")
        #expect(V.name(1, in: ["home-mac", "  "]) == nil)
        #expect(V.name(5, in: ["home-mac"]) == nil)
        #expect(V.name(nil, in: ["home-mac"]) == nil)
    }

    /// An approval card's page names the agent it is for, or that agent's
    /// worker. It uses this phone's name for the agent, and for one the home
    /// screen doesn't list the card's own label with the agent's id. A card whose subject names no head agent, such as one
    /// a module raised on its own, names that module instead, and its page
    /// then shows no "From" line under the prompt.
    @Test func theApprovalPageNamesWhoItIsFor() throws {
        typealias K = ElicitationWireKeys
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agt_alf", name: "ALF", harness: "opencode", session: "ses_alf", creature: nil),
        ])
        func card(_ subject: [String: Any], module: String?) throws -> ElicitationRecord {
            var wire = ConsentFixture.record()
            wire[K.subject] = subject
            if let module { wire[K.requesterName] = module }
            return try ElicitationRecord(wire: wire)
        }
        func lines(_ record: ElicitationRecord) throws -> [String] {
            let phone = try ApprovalPageTests.Phone(try #require(record.served?.json), fonsos: ["agt_alf": "ALF"])
            let view = try #require(phone.view)
            view.frame = .init(x: 0, y: 0, width: 402, height: 874)
            view.layoutIfNeeded()
            return UIKitComparison.visibleTexts(in: view)
        }
        let alf = try card([K.subjectHeadAgentID: "agt_alf", K.subjectLabel: "ALF"], module: "Cerebellum")
        #expect(AskAsker.resolve(alf, in: directory).title == "ALF asks")
        #expect(try lines(alf).contains("From Cerebellum"))

        let worker = try card(
            [K.subjectHeadAgentID: "agt_alf", K.subjectLabel: "ALF", K.subjectViaWorker: true], module: "Cerebellum")
        #expect(AskAsker.resolve(worker, in: directory).title == "One of ALF's workers asks")
        #expect(try lines(worker).contains("From Cerebellum"), "the worker's tool is distinct from the requester named in the header")

        let unlisted = try card([K.subjectHeadAgentID: "agt_plex", K.subjectLabel: "PLEX"], module: nil)
        #expect(AskAsker.resolve(unlisted, in: directory).title == "PLEX ‹agt_plex› asks")
        #expect(AskAsker.resolve(unlisted, in: directory).tint == .neutral)
        #expect(try !lines(unlisted).contains { $0.hasPrefix("From ") })

        // A computer can call its own agent like another one, or another one differently.
        let borrowed = try card([K.subjectHeadAgentID: "agt_other", K.subjectLabel: "ALF"], module: nil)
        #expect(AskAsker.resolve(borrowed, in: directory).title == "ALF ‹agt_other› asks")
        let renamed = try card([K.subjectHeadAgentID: "agt_alf", K.subjectLabel: "PLEX"], module: nil)
        #expect(AskAsker.resolve(renamed, in: directory).title == "ALF asks")

        let byModule = try card([K.subjectLabel: "operator"], module: "Basal")
        #expect(AskAsker.resolve(byModule, in: directory).title == "Basal asks")
        #expect(try !lines(byModule).contains("From Basal"), "the module is already named in the header")
        let unnamed = try card([K.subjectLabel: "operator"], module: nil)
        #expect(AskAsker.resolve(unnamed, in: directory).title == "Approval needed")
    }

    // MARK: The zoom's wiring

    private static func destination(_ route: String, in root: String) throws -> Substring {
        let start = try #require(root.range(of: "case let .\(route)(route)"))
        let end = root.range(of: "case let .", range: start.upperBound..<root.endIndex)?.lowerBound
            ?? root.endIndex
        return root[start.lowerBound..<end]
    }

    @Test func asksAndApprovalCardsZoomOutOfTheirNotes() throws {
        let root = try source("Alfonso/Navigation/RootRouter.swift")
        let page = try source("Alfonso/Home/AgentPageSource.swift")
        let cells = try source("Alfonso/Home/AgentBoardCell.swift")
        #expect(root.contains("controller.preferredTransition = .zoom { _ in note.visibleView() }"))
        #expect(root.contains("case let .ask(route)") && root.contains("case let .elicitation(route)"))
        #expect(root.contains("initial: environment.projects.pendingAsks.first { $0.requestID == route.requestID }"),
                "the ask page no longer draws the ask the home screen holds at once")
        #expect(!page.contains("matchedTransitionSource"))
        #expect(cells.contains("contentView.addSubview(noteView)"), "the zoom source doesn't contain its note card")
        #expect(!cells.contains("UIHostingConfiguration"))
    }

    /// Each page closes from its own bar: the system's bar, and its back
    /// button, are hidden. A root-pushed page closes through its navigator;
    /// the same page in the bell uses its sheet navigator and pops in the sheet.
    @Test func thePagesCloseFromTheirOwnBar() throws {
        let approval = try source("Alfonso/Elicitations/ElicitationScreen.swift")
        #expect(approval.contains("navigationController?.setNavigationBarHidden(true"), "the approval page shows the system bar")
        #expect(approval.contains("AskPageHeader(underSheetHandle: underSheetHandle) { close.screen?.close() }"), "approval lost its own bar")
        #expect(approval.contains("ScreenNavigator.performClose(navigator)"), "approval cannot close through both routers")
        let ask = try source("Alfonso/Asks/AskRecordScreen.swift")
        #expect(ask.contains("AskPageHeader(underSheetHandle: underSheetHandle) { [weak self] in self?.close() }"))
        #expect(ask.contains("ScreenNavigator.performClose(navigator)"))
        let root = try source("Alfonso/Navigation/RootRouter.swift")
        #expect(root.contains("navigationController.setNavigationBarHidden(hidesNavigationBar(for: viewController)"))
        let policy = try #require(root.range(of: "private func hidesNavigationBar(for controller: UIViewController)"))
        let next = try #require(root.range(of: "private func makeNavigator(", range: policy.upperBound..<root.endIndex))
        #expect(root[policy.lowerBound..<next.lowerBound].contains("return true"))
    }

    /// The bar's backing takes no touches. Its ground is drawn 420 points tall
    /// and cut to the bar, but cutting what is drawn doesn't cut where touches
    /// land: the uncut ground took every drag that started in the top of the
    /// page, so the page couldn't scroll back up, and in the Needs you sheet
    /// the drag closed the sheet.
    ///
    @Test func theBarsBackingTakesNoTouches() {
        let native = AskPageHeader(underSheetHandle: false, close: {})
        native.frame = CGRect(x: 0, y: 0, width: 402, height: native.contentHeight)
        native.layoutIfNeeded()
        #expect(native.hitTest(CGPoint(x: 20, y: native.bounds.maxY - 1), with: nil) == nil)
        #expect(native.hitTest(native.closeButton.center, with: nil) === native.closeButton)
    }

    @Test func clarificationReplyLinksOpenOnlyWhenTheirComputerConfirmsThem() async throws {
        let ask = try record("""
        {"requestID":"ask_links","askerSessionID":"ses_links","question":"Review the release notes?","askedAt":5000,
         "thread":[{"who":"agent","atMs":6000,"text":"See [notes](/work/notes.md), [line 12](/work/notes.md:12), [missing](/work/missing.md), and [web](https://example.com/notes)."}]}
        """)
        let computer = LinkComputer(files: ["/work/notes.md": .exists(size: 480, modifiedAtMs: 0)])
        let page = AskDetailView(model: AskListViewModel(client: computer), ask: ask, sceneState: .background)
        let (window, previous) = try await mount(page)
        defer { window.isHidden = true; previous.makeKey() }

        func reply(in view: UIView) -> SelectableMarkdownTextView? {
            if let prose = view as? SelectableMarkdownTextView, prose.textStorage.string.hasPrefix("See notes") { return prose }
            return view.subviews.lazy.compactMap { reply(in: $0) }.first
        }
        try await requireEventually { reply(in: page.view) != nil }
        let prose = try #require(reply(in: page.view))
        let file = ChatLinkTarget.file(path: "/work/notes.md", line: nil)
        let line = ChatLinkTarget.file(path: "/work/notes.md", line: 12)
        let missing = ChatLinkTarget.file(path: "/work/missing.md", line: nil)
        let webURL = try #require(URL(string: "https://example.com/notes"))
        let web = ChatLinkTarget.web(webURL)
        let links = ChatLinks()

        try await requireEventually { ChatLinks.targets(in: prose.textStorage).contains(file) }
        #expect(ChatLinks.targets(in: prose.textStorage) == [file, line, web])
        #expect(await computer.statusCalls.flatMap { $0 }.contains("/work/missing.md"))
        let scope = try #require(prose.linkScope)
        var documents: [ChatDocument] = []
        var websites: [URL] = []
        scope.openDocument = { document, _ in documents.append(document) }
        links.openWeb = { websites.append($0) }
        for target in [file, line, missing, web] { links.open(target, words: "here", scope: scope) }
        prose.linkScope = nil
        #expect(ChatLinks.targets(in: prose.textStorage) == [web])
        links.open(file, words: "here", scope: prose.linkScope)
        #expect(documents == [.file(path: "/work/notes.md", line: nil, size: 480), .file(path: "/work/notes.md", line: 12, size: 480)])
        #expect(websites == [webURL])
    }

    /// A layout pass while the page bounces past its end must leave the bounce
    /// alone. Placing the scroll view again made UIKit clamp the offset, so the
    /// page snapped back in one frame instead of springing back.
    @Test func aLayoutPassDuringABounceLeavesTheOffsetPastTheEnd() async throws {
        let context = String(repeating: "The release notes need a careful read before the build ships. ", count: 60)
        let ask = try record("""
        {"requestID":"ask_bounce","askerSessionID":"ses_bounce","question":"Review the release notes?","askedAt":5000,
         "context":"\(context)"}
        """)
        let page = AskDetailView(model: AskListViewModel(client: LinkComputer(files: [:])), ask: ask, sceneState: .background)
        let (window, previous) = try await mount(page)
        defer { window.isHidden = true; previous.makeKey() }
        let scroll = page.scroll
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        try #require(end > 0)

        scroll.contentOffset.y = end + 60
        page.view.setNeedsLayout()
        page.view.layoutIfNeeded()
        // UIKit rounds the offset to the screen's pixels.
        #expect(abs(scroll.contentOffset.y - (end + 60)) < 1, "offset \(scroll.contentOffset.y), end \(end)")
    }

    @Test func fractionalHeaderHeightPreservesBounceButStillAllowsSubpixelMoves() throws {
        let scroll = UIScrollView()
        let header: CGFloat = 93 + 2.0 / 3
        let target = CGRect(x: 0, y: header, width: 402, height: 762 - header)
        scroll.setFrameKeepingBounce(target)
        scroll.contentSize = CGSize(width: target.width, height: 4_000)
        scroll.contentOffset.y = -60
        try #require(scroll.contentOffset.y == -60)
        scroll.setFrameKeepingBounce(target)
        #expect(scroll.contentOffset.y == -60)

        let moved = target.offsetBy(dx: 0.125, dy: -0.125)
        scroll.setFrameKeepingBounce(moved)
        #expect(scroll.center == CGPoint(x: moved.midX, y: moved.midY))
        let resized = moved.insetBy(dx: 4, dy: 8)
        scroll.setFrameKeepingBounce(resized)
        #expect(scroll.bounds.size == resized.size)
    }

    @Test func earlierAnswersToggleKeepsTheRowsAndAccessibilityHeaderMounted() async throws {
        let ask = try AskFormVectors.record("two_round_open_get")
        let client = LiveUpdateTestClient()
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let screen = AskRecordScreen(requestID: ask.requestID, engine: environment.projects.askEngine, initial: ask,
            environment: environment, activity: UserActivityMonitor(), sceneState: .background)
        let (window, previous) = try await mount(screen)
        defer { window.isHidden = true; previous.makeKey() }
        let page = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
        let capture = ProcessInfo.processInfo.environment["ASK_DISCLOSURE_CAPTURE"] == "1"
        if capture { window.layer.speed = 0.2 }

        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        func header() -> AskPageButton? {
            descendants(page.scroll).compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel == "Your earlier answers" }
        }
        func settle() async throws { try await Task.sleep(for: capture ? .seconds(2) : .milliseconds(300)) }

        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            window.traitOverrides.preferredContentSizeCategory = size
            page.relayoutRows()
            window.layoutIfNeeded()
            let button = try #require(header())
            if capture {
                let top = button.convert(button.bounds, to: page.scroll).minY
                page.scroll.contentOffset.y = max(-page.scroll.contentInset.top, top - page.scroll.contentInset.top - 70)
            }
            try await settle()
            let originalOffset = page.scroll.contentOffset
            let originalHeight = page.scroll.contentSize.height
            let original = descendants(page.scroll).filter { !$0.frame.isEmpty }
            let frames = original.map { $0.convert($0.bounds, to: page.scroll) }

            #expect(button.accessibilityActivate())
            try await settle()
            _ = await WatchTestSupport.eventually { page.scroll.contentSize.height > originalHeight }
            let expanded = descendants(page.scroll)
            let expandedIDs = Set(expanded.map(ObjectIdentifier.init))
            #expect(original.allSatisfy { expandedIDs.contains(ObjectIdentifier($0)) }, "Opening replaced a mounted row")
            #expect(header() === button && button.isAccessibilityElement && button.window === window,
                    "Focus must still be able to refer to the same accessible header")
            #expect(page.scroll.contentSize.height > originalHeight)

            let openHeader = try #require(header())
            #expect(openHeader.accessibilityActivate())
            try await settle()
            _ = await WatchTestSupport.eventually { page.scroll.contentSize.height == originalHeight }
            let collapsedIDs = Set(descendants(page.scroll).map(ObjectIdentifier.init))
            #expect(original.allSatisfy { collapsedIDs.contains(ObjectIdentifier($0)) }, "Closing replaced a mounted row")
            #expect(header() === button)
            #expect(original.map { $0.convert($0.bounds, to: page.scroll) } == frames)
            #expect(page.scroll.contentSize.height == originalHeight)
            #expect(page.scroll.contentOffset == originalOffset)
        }
    }

    // MARK: Helpers

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    private func screen(_ environment: AppEnvironment, initial: AskRequest? = nil) -> AskRecordScreen {
        AskRecordScreen(requestID: "ask_a", engine: environment.projects.askEngine, initial: initial,
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundActive)
    }

    private func mount(_ screen: UIViewController, firstLayout: @escaping (UIWindow) -> Void = { _ in }) async throws -> (UIWindow, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        let child: UIViewController
        if screen is AskRecordScreen {
            let navigation = UINavigationController(rootViewController: screen)
            navigation.setNavigationBarHidden(true, animated: false)
            child = navigation
        } else {
            child = screen
        }
        do {
            try await AppearanceProbe().show(child, in: window) { firstLayout(window) }
            return (window, previous)
        } catch {
            window.isHidden = true
            previous.makeKey()
            throw error
        }
    }

    /// The title of the screen on top of the window's navigation stack.
    private func title(_ window: UIWindow) -> String? {
        func navigation(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let navigation = controller as? UINavigationController { return navigation }
            return controller.children.lazy.compactMap { navigation(in: $0) }.first
        }
        return navigation(in: window.rootViewController)?.topViewController?.navigationItem.title
    }

    private func requireEventually(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }
}
