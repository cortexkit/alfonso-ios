import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatSideReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/chat-side")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "chat-side").folder

    private enum State: String, CaseIterable {
        case detailsOffline, detailsLoading, detailsEmpty, detailsFailed, detailsNotOffered, detailsRefused, detailsOldComputer
        case detailsContextLoading, detailsContextUnavailable, detailsContextFailed, detailsUnmanaged, detailsLong
        case searchIdle, searchLoading, searchEmpty, searchFailed, searchHits, searchMore
        case anchorLoading, anchorFailed, anchor
        case peerLoading, peerEmpty, peerFailed, peerRefused, peerShort, peerFocused, peerLong, peerEarlier
        case promptEmpty, promptOneWord, promptLong, promptReader
        case problemWaiting, problemExpanded, problemRefused, problemMoved, problemUncertain

        var scales: Bool {
            rawValue.hasPrefix("search") || rawValue.hasPrefix("anchor") || rawValue.hasPrefix("peer") || rawValue.hasPrefix("problem") || self == .promptReader
        }
    }

    @Test func chatSideAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }
        let before = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("before"))
        let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
        let renders = ProcessInfo.processInfo.environment["ALFONSO_WRITE_CHAT_SIDE_RENDERS"] == "1"
        let renderStems = ProcessInfo.processInfo.environment["ALFONSO_CHAT_SIDE_RENDER_STEMS"].map {
            Set($0.split(separator: ",").map(String.init))
        }
        let selectedStates = ProcessInfo.processInfo.environment["ALFONSO_CHAT_SIDE_STATES"]?.split(separator: ",").map(String.init)
        let states = State.allCases.filter { selectedStates?.contains($0.rawValue) ?? true }
        try #require(!states.isEmpty)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let theme = style == .light ? "light" : "dark"
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                window.traitOverrides.preferredContentSizeCategory = category
                for state in states where category == .large || state.scales {
                    let (root, present) = try await surface(state)
                    window.rootViewController = root
                    window.makeKeyAndVisible()
                    window.layoutIfNeeded()
                    present?()
                    if present != nil {
                        // A popover takes no taps until it stands.
                        try #require(await WatchTestSupport.eventually { root.presentedViewController?.isBeingPresented == false })
                    }
                    let delay = state == .peerFocused ? 350 : state == .peerLong ? 1900 : 520
                    try await Task.sleep(for: .milliseconds(delay))
                    if state == .problemExpanded {
                        let popover = try #require(root.presentedViewController)
                        let disclosure = try #require(controls(in: popover.view).first { $0.accessibilityLabel == "Details" })
                        disclosure.sendActions(for: .touchUpInside)
                        try await settlePresentation(in: window, root: root)
                    } else if state == .promptReader || (state == .problemMoved && category.isAccessibilityCategory) {
                        try await settlePresentation(in: window, root: root)
                    }
                    if state == .peerEarlier, let earlier = controls(in: root.view).first(where: {
                        $0.accessibilityLabel == "Load earlier messages"
                    }) {
                        earlier.sendActions(for: .touchUpInside)
                        try await Task.sleep(for: .milliseconds(350))
                    }
                    let name = "\(state.rawValue)-\(geometry)-\(theme)\(category == .large ? "" : "-axl")"
                    let exports = renders && (renderStems?.contains(name) ?? true)
                    let diff = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
                                                               referencePNGFolder: exports ? before.folder : nil)
                    window.layoutIfNeeded()
                    let capture = try exports ? UIKitComparison.capture(window) : nil
                    let accessibility = capture?.accessibility ?? UIKitComparison.accessibility(in: window)
                    try #require(!accessibility.isEmpty, "No accessibility elements in \(name)")
                    if let capture {
                        try after.writeReferencePNG(capture.png, named: name)
                        try capture.writeAccessibility(to: after.folder, named: name)
                    }
                    let page = (root as? ChatHistorySearchScreen)?.results ?? (root as? ChatSidePage)
                    let viewport = page.map { CGRect(x: 0, y: $0.bar?.frame.maxY ?? 0,
                        width: window.bounds.width, height: window.bounds.height - ($0.bar?.frame.maxY ?? 0)) }
                    let differences = try UIKitComparison.compare(window, referenceIn: Self.references,
                        named: name, review: diff, capture: capture, select: viewport.map { area in
                            { elements in retainedAccessibility(elements, viewport: area, state: state) }
                        })
                    if !differences.isEmpty { print("Chat side \(name): \(differences.joined(separator: "; "))") }
                    #expect(differences.isEmpty, "\(name): \(differences.prefix(8).joined(separator: "; "))")
                    checkTaps(window: window, root: root.presentedViewController ?? root, list: page?.list, viewport: viewport, name: name)
                    if present != nil {
                        await withCheckedContinuation { continuation in root.dismiss(animated: false) { continuation.resume() } }
                    }
                }
            }
        }
    }

    private func retainedAccessibility(_ elements: [UIKitComparison.Element], viewport: CGRect, state: State) -> [UIKitComparison.Element] {
        elements.filter { element in
            guard let frame = element.frame else { return true }
            guard frame.midY < viewport.maxY else { return false }
            // Keep the four bar elements even though they are above the transcript.
            guard state.rawValue.hasPrefix("peer"), element.readingOrder > 3 else { return true }
            return frame.midY >= viewport.minY
        }.enumerated().map { index, entry in
            var entry = entry
            entry.readingOrder = index
            return entry
        }
    }

    private func checkTaps(window: UIWindow, root: UIViewController, list: ChatSideList?, viewport: CGRect?, name: String) {
        let visible = (root as? UINavigationController)?.visibleViewController ?? root
        func visit(_ candidate: UIView, clip: CGRect) {
            guard !candidate.isHidden, candidate.alpha > 0.01 else { return }
            let frame = candidate.convert(candidate.bounds, to: window)
            let inside = candidate.clipsToBounds ? clip.intersection(frame) : clip
            guard !inside.isEmpty else { return }
            if let control = candidate as? UIControl, control.isEnabled, frame.width > 0, frame.height > 0 {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                let visible = list.map { control.isDescendant(of: $0) } == true ? viewport ?? inside : inside
                if inside.contains(center) && visible.contains(center) {
                    let hit = window.hitTest(center, with: nil)
                    #expect(hit === control || hit?.isDescendant(of: control) == true,
                            "\(name): \(control.accessibilityLabel ?? String(describing: type(of: control))) did not receive a tap at \(center); hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                }
            }
            for subview in candidate.subviews { visit(subview, clip: inside) }
        }
        visit(visible.view, clip: window.bounds)
    }

    private func settlePresentation(in window: UIWindow, root: UIViewController) async throws {
        let presented = try #require(root.presentedViewController)
        var previousFrame: CGRect?
        var previousTree: [UIKitComparison.Element] = []
        var consecutive = 0
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            let frame = presented.view.convert(presented.view.bounds, to: window)
            let tree = UIKitComparison.accessibility(in: window)
            if !presented.isBeingPresented && frame == previousFrame && tree == previousTree { consecutive += 1 } else { consecutive = 0 }
            if consecutive == 4 { return }
            previousFrame = frame
            previousTree = tree
        }
        Issue.record("The presented page's drawn bounds and accessibility tree did not settle")
    }

    private func surface(_ state: State) async throws -> (UIViewController, (() -> Void)?) {
        typealias Fixture = ChatSideLaunchFixture
        func details(_ reading: Fixture.Reading, showsPlan: Bool = false) async throws -> UIViewController {
            let (steps, context) = try await Fixture.detailsStores(reading)
            let agents = showsPlan ? try await plannedDetailsAgents() : nil
            return Fixture.detailsPage(steps, context, agents: agents)
        }
        func search(_ reading: Fixture.Reading, query: String = "plan") async -> UIViewController {
            let model = Fixture.searchModel(reading)
            if reading == .loading {
                // The computer doesn't answer in this state. The page would start the search only after a moment.
                Task { await model.search(query) }
                #expect(await WatchTestSupport.eventually { model.state == .loading })
            } else if !query.isEmpty {
                await model.search(query)
            }
            return Fixture.searchPage(model, query: query)
        }
        let root: UIViewController
        switch state {
        case .detailsOffline: root = Fixture.detailsPage()
        case .detailsLoading: root = try await details(.loading)
        case .detailsEmpty: root = try await details(.empty)
        case .detailsFailed: root = try await details(.failed, showsPlan: true)
        case .detailsNotOffered: root = try await details(.unavailable)
        case .detailsRefused: root = try await details(.notPermitted, showsPlan: true)
        case .detailsOldComputer: root = try await details(.cannotFilter, showsPlan: true)
        case .detailsContextLoading: root = try await details(.contextLoading, showsPlan: true)
        case .detailsContextUnavailable: root = try await details(.contextUnavailable, showsPlan: true)
        case .detailsContextFailed: root = try await details(.contextFailed, showsPlan: true)
        case .detailsUnmanaged: root = try await details(.unmanaged, showsPlan: true)
        case .detailsLong: root = try await details(.populated, showsPlan: true)
        case .searchIdle: root = await search(.empty, query: "")
        case .searchLoading: root = await search(.loading)
        case .searchEmpty: root = await search(.empty)
        case .searchFailed: root = await search(.failed)
        case .searchHits: root = await search(.populated)
        case .searchMore: root = await search(.more)
        case .anchorLoading: root = Fixture.anchorPage(.loading)
        case .anchorFailed: root = Fixture.anchorPage(.failed)
        case .anchor: root = Fixture.anchorPage(.populated)
        case .peerLoading: root = Fixture.peerPage(.loading)
        case .peerEmpty: root = Fixture.peerPage(.empty)
        case .peerFailed: root = Fixture.peerPage(.failed)
        case .peerRefused: root = Fixture.peerPage(.unavailable)
        case .peerShort: root = Fixture.peerPage(.short)
        case .peerFocused: root = Fixture.peerPage(.short, focus: "peer-2")
        case .peerLong: root = Fixture.peerPage(.populated, focus: "peer-25")
        case .peerEarlier: root = Fixture.peerPage(.shortMore, focus: "peer-52")
        case .promptEmpty: root = promptRow("")
        case .promptOneWord: root = promptRow("Hello")
        case .promptLong: root = promptRow(Self.prompt)
        case .promptReader:
            let host = promptRow(Self.prompt)
            return (host, { host.present(SystemPromptReader(text: Self.prompt), animated: false) })
        case .problemWaiting, .problemExpanded: return problem(.waiting, title: "Waiting for the Fonso", detail: true)
        case .problemRefused: return problem(.refused, title: "Couldn't be sent", detail: true)
        case .problemMoved: return problem(.agentMoved, title: "Couldn't be sent", detail: true)
        case .problemUncertain: return problem(.uncertain, title: "Delivery uncertain", detail: false)
        }
        return (root, nil)
    }

    private func plannedDetailsAgents() async throws -> DetailsAgents {
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"{"agentId":"finch-fixture","displayName":"Finch"}"#.utf8))
        let client = DetailsPlanClient()
        let source = AgentPageSource(row: row, client: client)
        await source.details.refresh()
        return DetailsAgents(source: source, fleet: [row], face: { _ in nil },
                             read: { try await client.agentDetails(agentId: $0, limit: 1) })
    }

    private static let prompt = "## Instructions\n\n" + String(repeating: "Read the report and summarize the findings.\n\n", count: 70)

    private func promptRow(_ text: String) -> UIViewController {
        let root = UIViewController()
        root.view.backgroundColor = AgentPagePalette.UIColors.paper
        let message = AgentTranscriptMessage(ordinal: 0, role: "system", text: text, blockSummaries: [])
        let entry = AlfonChatEntry.turn(message)
        let row = TranscriptRowView(frame: .zero)
        row.render(entry: entry) { _ in }
        row.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            row.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: 20),
            row.heightAnchor.constraint(equalToConstant: TranscriptRowView.height(entry: entry, width: 402)),
        ])
        return root
    }

    private func problem(_ kind: SendProblem.Kind, title: String, detail: Bool) -> (UIViewController, (() -> Void)?) {
        let problem = SendProblem(kind: kind, title: title,
            explanation: "The connection ended before the message could be confirmed.",
            detail: detail ? "Confirmation was not returned before the connection closed." : nil,
            since: Date(timeIntervalSince1970: 0))
        let actions = SendProblemCard.ActionKind.offered(for: kind, sendingAgainAllowed: true).map { kind in
            let title = switch kind { case .tryNow: "Try now"; case .edit: "Edit"; case .sendAgain: "Send again"; case .delete: "Delete" }
            return SendProblemCard.Action(id: title, title: title, role: kind == .delete ? .destructive : nil,
                isProminent: kind == .tryNow || kind == .sendAgain) {}
        }
        let card = SendProblemCard(problem: problem, note: kind == .agentMoved ? "Sending again makes a new message." : nil, actions: actions)
        let root = UIViewController()
        root.view.backgroundColor = AgentPagePalette.UIColors.paper
        let mark = SendProblemMarkButton(problem: problem)
        root.view.addSubview(mark)
        mark.frame.origin = CGPoint(x: 18, y: 450)
        let delegate = SendProblemPopoverDelegate()
        return (root, { card.present(from: root, at: mark, delegate: delegate) })
    }
}

/// Hosts a measured native card in the same test windows as the pushed pages.
@MainActor
final class ChatSideCardTestHost: UIViewController {
    let card: UIView
    let inset: CGFloat
    let heading: PaperSectionHeader?

    init(_ card: UIView, inset: CGFloat = 0, title: String? = nil) {
        self.card = card
        self.inset = inset
        heading = title.map { PaperSectionHeader($0) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        if let heading { view.addSubview(heading) }
        view.addSubview(card)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = max(1, view.bounds.width - 2 * inset)
        var top = view.safeAreaInsets.top + inset
        if let heading {
            let size = PaperSectionHeader.size(for: heading.text ?? "CONTEXT", width: width,
                                               category: view.traitCollection.preferredContentSizeCategory)
            heading.frame = CGRect(x: inset + 2, y: top, width: size.width, height: size.height)
            top += size.height + 8
        }
        let size = card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        card.frame = CGRect(x: inset, y: top, width: size.width, height: size.height)
        card.layoutIfNeeded()
    }
}

extension ChatSideReferenceTests {
    @Test func openingSearchMeasuresOnlyTwoScreensSynchronously() async throws {
        let model = ChatSideLaunchFixture.searchModel(.populated)
        await model.search("plan")
        try #require(model.hits.count == 200)
        let search = try #require(ChatSideLaunchFixture.searchPage(model, query: "plan") as? ChatHistorySearchScreen)
        try await withWindow(search) { window in
            window.layoutIfNeeded()
            let page = search.results
            let list = page.list
            let count = page.rowsMeasuredSynchronously
            let budget = 2 * list.bounds.height - list.contentInset.top - list.contentInset.bottom
            try #require(count > 1 && count < model.hits.count)
            #expect(page.isMeasuringRows)
            #expect(list.numberOfItems(inSection: 0) == 200)
            @MainActor func endOfRow(_ index: Int) throws -> CGFloat {
                try #require(list.collectionViewLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame.maxY + list.gap
            }
            #expect(try endOfRow(count - 2) < budget)
            #expect(try endOfRow(count - 1) >= budget)
            let before = try #require(list.firstViewportRow)
            try await until { !page.isMeasuringRows }
            let after = try #require(list.firstViewportRow)
            #expect(after.id == before.id)
            #expect(after.y == before.y)
        }
    }

    @Test func anchorReaderMeasuresLongReplyListsInBatches() async throws {
        let chat = ChatListComputer((1...80).map {
            .passage("Report **\($0)** includes totals, notes and links.\n\n```text\nThe next line is ready.\n```", message: $0)
        } + [.chat(isWorking: false)], atOnce: 200)
        let reader = ChatSearchAnchorReader(client: chat, harness: "opencode", session: "session", messageID: "m40")
        let page = ChatSearchAnchorScreen(reader: reader, agentName: "Finch", openNewest: {})
        try await withWindow(page) { window in
            try await until {
                window.layoutIfNeeded()
                return page.list.numberOfItems(inSection: 0) == 80
            }
            try #require(page.rowsMeasuredSynchronously < 80)
            try await until { !page.isMeasuringRows }
            #expect(page.longestMeasurementBatch > .zero)
            print("Anchor reader longest six-row measurement batch: \(page.longestMeasurementBatch)")
        }
    }

    @Test func unchangedInputsDoNotApplySnapshotsOrConfigureCells() async throws {
        let (steps, context) = try await ChatSideLaunchFixture.detailsStores(.populated)
        let details = try #require(ChatSideLaunchFixture.detailsPage(steps, context) as? DetailsScreen)
        let model = ChatSideLaunchFixture.searchModel(.populated)
        await model.search("plan")
        let search = try #require(ChatSideLaunchFixture.searchPage(model, query: "plan") as? ChatHistorySearchScreen)
        let peer = try #require(ChatSideLaunchFixture.peerPage(.populated, focus: "peer-25") as? PeerThreadPage)
        for (root, list, refresh) in [(details as UIViewController, details.list, details.refresh),
                                     (search, search.results.list, search.results.refresh), (peer, peer.list, peer.refresh)] {
            try await withWindow(root) { window in
                try await Task.sleep(for: .milliseconds(400))
                window.layoutIfNeeded()
                #expect(list.snapshotsApplied > 0 && list.rowsConfigured > 0)
                let baseline = [list.snapshotsApplied, list.rowsConfigured]
                refresh()
                window.layoutIfNeeded()
                #expect([list.snapshotsApplied, list.rowsConfigured] == baseline)
            }
        }
        #expect(steps.steps.count == 50)
        #expect(model.hits.count == 200)
        #expect(peer.didPlaceInitial)
        #expect(peer.list.numberOfItems(inSection: 0) == 49, "one page around the tapped message")
    }

    @Test func tappingASearchHitPushesAndPopsOnlyInSearch() async throws {
        let model = ChatSideLaunchFixture.searchModel(.short)
        let search = ChatHistorySearchScreen(search: model, agentName: ChatSideLaunchFixture.agentName,
                                             openNewest: {}, initialQuery: "plan")
        let rootStack = RootNavigationController(rootViewController: UIViewController())
        try await withWindow(rootStack) { window in
            rootStack.present(search, animated: false)
            try await until { window.layoutIfNeeded(); return self.controls(in: search.results.view).contains { $0 is ChatSearchResultRow } }
            let row = try #require(controls(in: search.results.view).compactMap { $0 as? ChatSearchResultRow }.first)
            let frame = row.convert(row.bounds, to: window)
            #expect(window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) === row)
            row.sendActions(for: .touchUpInside)
            try await until { search.topViewController is ChatSearchAnchorScreen && search.transitionCoordinator == nil }
            #expect(rootStack.viewControllers.count == 1)
            #expect(search.viewControllers.count == 2)
            #expect(search.interactivePopGestureRecognizer?.delegate === EdgeSwipeBackDelegate.shared)
            let page = try #require(search.topViewController)
            let back = try #require(controls(in: page.view).first { $0.accessibilityLabel == "Back" })
            back.sendActions(for: .touchUpInside)
            try await until { search.topViewController === search.results && search.transitionCoordinator == nil }
            #expect(rootStack.presentedViewController === search)
            #expect(rootStack.viewControllers.count == 1)
            rootStack.dismiss(animated: false)
        }
    }

    /// The newer messages come page by page while it scrolls, and none is left out.
    @Test func accessibilityScrollMakesTheLaterConversationRowsReachableInOrder() async throws {
        let page = try #require(ChatSideLaunchFixture.peerPage(.populated, focus: "peer-25") as? PeerThreadPage)
        try await withWindow(page) { window in
            try await until { window.layoutIfNeeded(); return page.didPlaceInitial && page.list.numberOfItems(inSection: 0) == 49 }
            try await until { !page.isMeasuringRows }
            page.list.setContentOffset(CGPoint(x: 0, y: -page.list.contentInset.top), animated: false)
            @MainActor func messageNumbers() -> [Int] {
                let top = page.bar?.frame.maxY ?? 0
                return WindowAccessibilityTree.elements(in: window).compactMap { element in
                    let y = window.convert(element.accessibilityFrame, from: nil).midY
                    guard y >= top, y < window.bounds.height, let value = element.accessibilityValue,
                          value.hasPrefix("Conversation message ") else { return nil }
                    return Int(value.dropFirst("Conversation message ".count).dropLast())
                }
            }
            var seen: [Int] = []
            for _ in 0..<55 {
                window.layoutIfNeeded()
                let visible = messageNumbers()
                #expect(visible == visible.sorted())
                seen += visible.filter { $0 > (seen.last ?? 0) }
                if seen.last == 300 { break }
                let last = seen.last
                // The next page can still be on its way, or its rows not drawn yet.
                try await until { !page.isMeasuringRows && page.list.accessibilityScroll(.down) }
                try await until { window.layoutIfNeeded(); return messageNumbers().last != last }
                let focus = try #require(page.list.accessibilityScrollTarget)
                #expect(WindowAccessibilityTree.elements(in: window).contains { $0 === focus })
            }
            #expect(seen == Array(1...300))
        }
    }

    @Test func accessibilityScrollReachesEverySearchHitAndCacheStep() async throws {
        let model = ChatSideLaunchFixture.searchModel(.populated)
        await model.search("plan")
        let search = try #require(ChatSideLaunchFixture.searchPage(model, query: "plan") as? ChatHistorySearchScreen)
        let (steps, context) = try await ChatSideLaunchFixture.detailsStores(.populated)
        let details = try #require(ChatSideLaunchFixture.detailsPage(steps, context) as? DetailsScreen)
        let times = steps.steps.reversed().map {
            SessionDiagnosticsPresentation.time(ms: $0.occurredAtMs, now: Date(timeIntervalSince1970: 1_800_000_000))
        }
        for (root, page, count) in [(search as UIViewController, search.results as ChatSidePage, 200), (details, details, 50)] {
            try await withWindow(root) { window in
                try await until { !page.isMeasuringRows }
                @MainActor func visibleRows() -> [Int] {
                    WindowAccessibilityTree.elements(in: window).compactMap { element in
                        let y = window.convert(element.accessibilityFrame, from: nil).midY
                        guard y >= (page.bar?.frame.maxY ?? 0), y < window.bounds.height, let label = element.accessibilityLabel else { return nil }
                        if page === details {
                            guard label.hasPrefix("Stable,") || label.hasPrefix("Bust,") else { return nil }
                            return times.firstIndex(where: { label.contains($0) }).map { $0 + 1 }
                        }
                        if label.hasSuffix("The plan for the first report is ready.") { return 1 }
                        guard let start = label.range(of: "The plan for report ")?.upperBound else { return nil }
                        return Int(label[start...].prefix { $0.isNumber })
                    }
                }
                var seen: [Int] = []
                for _ in 0..<70 {
                    window.layoutIfNeeded()
                    let visible = visibleRows()
                    #expect(visible == visible.sorted())
                    seen += visible.filter { $0 > (seen.last ?? 0) }
                    if seen.last == count { break }
                    try #require(page.list.accessibilityScroll(.down))
                }
                #expect(seen == Array(1...count))
            }
        }
    }

    @Test func searchRemeasuresVisibleControlsWhenTextSizeChanges() async throws {
        let model = ChatSideLaunchFixture.searchModel(.short)
        await model.search("plan")
        let search = try #require(ChatSideLaunchFixture.searchPage(model, query: "plan") as? ChatHistorySearchScreen)
        try await withWindow(search) { window in
            window.traitOverrides.preferredContentSizeCategory = .large
            try await until { window.layoutIfNeeded(); return self.controls(in: search.results.view).contains { $0 is ChatSearchResultRow } }
            let size = try #require(search.results.bar?.bounds.height)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try await until { window.layoutIfNeeded(); return (search.results.bar?.bounds.height ?? 0) > size }
            #expect(search.topViewController === search.results)
            #expect(model.hits.count == 2)
        }
    }

    @Test func accessibilityScrollingToTheTopLoadsOlderConversationMessages() async throws {
        let page = try #require(ChatSideLaunchFixture.peerPage(.more) as? PeerThreadPage)
        try await withWindow(page) { window in
            try await until { window.layoutIfNeeded(); return page.didPlaceInitial && page.list.numberOfItems(inSection: 0) == 51 }
            try await until { !page.isMeasuringRows }
            for _ in 0..<12 {
                if !page.list.accessibilityScroll(.up) { break }
            }
            try await until { window.layoutIfNeeded(); return page.list.numberOfItems(inSection: 0) >= 101 }
            try await until { !page.isMeasuringRows }
            page.list.setContentOffset(CGPoint(x: 0, y: -page.list.contentInset.top), animated: false)
            window.layoutIfNeeded()
            let values = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityValue)
            #expect(values.contains("Conversation message 201."))
        }
    }

    private func controls(in view: UIView) -> [UIControl] {
        (view as? UIControl).map { [$0] } ?? view.subviews.flatMap(controls)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "The chat side page never reached the expected state")
    }

    private func withWindow(_ root: UIViewController, run: @MainActor (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        try await run(window)
    }
}

private struct DetailsPlanClient: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.agentDetails.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.agentDetails.rawValue else { throw URLError(.unsupportedURL) }
        return Data(#"""
            {"timeline":{"events":[]},"runnerHarness":"opencode",
             "runnerHeadModel":{"provider":"openai","model":"gpt-6.1-sol"}}
            """#.utf8)
    }
}
