import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct MenuFurnitureReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/menu-furniture")
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "menu-furniture").folder

    private enum State: String, CaseIterable {
        case loading, unavailable, unavailableMany, failed, stale, quotas, multipleComputers
        case account, accountCredit, codexHold, codexChecking, codexReset, codexUnconfirmed
        case claudeHold, claudeChecking, claudeReset
        case menu, menuAccount, filterEmpty, filter, filterSelected, filterUnfolded, filterNoMatch, filterFolded, filterExpanded
        case grid, gridEmpty, gridWaiting, gridWorking, gridIdle, gridSearch, gridLong

        var isPadOnly: Bool { rawValue.hasPrefix("grid") }
        var scales: Bool { isPadOnly }
    }

    @Test func menuFurnitureAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }
        let provider = HomeFixturePages()
        let fleet = MenuFurnitureLaunchFixture.fleet(count: 40, withFaces: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let theme = style == .light ? "light" : "dark"
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
                window.traitOverrides.preferredContentSizeCategory = category
                for state in State.allCases where (!state.isPadOnly || geometry != "402x874") && (category == .large || state.scales) {
                    let root = await makeSurface(state, provider: provider, fleet: fleet)
                    window.rootViewController = root
                    window.makeKeyAndVisible()
                    try await Task.sleep(for: root is DrawerSurface ? .milliseconds(650) : .milliseconds(300))
                    window.layoutIfNeeded()
                    let suffix = category == .large ? "" : "-axl"
                    let name = "menu-furniture-\(state.rawValue)-\(geometry)-\(theme)\(suffix)"
                    let capture = try UIKitComparison.capture(window)
                    if state == .filterNoMatch {
                        #expect(capture.accessibility.contains { $0.label == "No Fonso matches" })
                    } else if state == .filterFolded {
                        #expect(capture.accessibility.contains { $0.label == "Show all 40" })
                    } else if state == .filterExpanded {
                        #expect(capture.accessibility.contains { $0.label == "Show fewer" })
                    }
                    let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
                    let diff = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
                        referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
                    if ProcessInfo.processInfo.environment["ALFONSO_WRITE_FURNITURE_RENDERS"] == "1" {
                        try after.writeReferencePNG(capture.png, named: name)
                        try capture.writeAccessibility(to: after.folder, named: name)
                    }
                    let missingIdentifiers: Set<String>
                    if state.isPadOnly {
                        let original = try UIKitComparison.readAccessibility(from: Self.references, named: name)
                        missingIdentifiers = Set(original.filter { $0.accessibilityIdentifier == nil }.compactMap(\.label))
                    } else { missingIdentifiers = [] }
                    let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name, review: diff,
                        capture: capture, allowTruncationOf: originalTruncations(state, geometry: geometry, category: category),
                        select: state.isPadOnly ? { visibleGrid($0, windowHeight: size.height, missingIdentifiers: missingIdentifiers) } : nil)
                    if !differences.isEmpty { print("Menu furniture \(name): \(differences.joined(separator: "; "))") }
                    #expect(differences.isEmpty, "\(name): \(differences.prefix(8).joined(separator: "; "))")
                    checkTaps(in: root.view, window: window, named: name)
                }
            }
        }
    }

    private func originalTruncations(_ state: State, geometry: String, category: UIContentSizeCategory) -> Set<String> {
        var cut: Set<String> = []
        if geometry == "402x874", [.stale, .quotas, .multipleComputers].contains(state) {
            cut.insert("reports-and-financial-operations-with-a-very-long-name@example.com")
            cut.insert("quota-01@example.com")
            cut.insert("quota-06@example.com")
        }
        if geometry == "820x1180", [.filter, .filterSelected, .filterUnfolded, .filterNoMatch].contains(state) {
            cut.insert("Quarterly operations planning with a long project name")
        }
        if state == .gridLong { cut.insert("Agent with a long name for quarterly financial operations and reporting") }
        if category == .accessibilityExtraLarge, [.grid, .gridWaiting, .gridWorking, .gridSearch, .gridLong].contains(state) {
            if state != .gridLong { cut.insert("Agent 01") }
            if geometry == "820x1180" { cut.insert("Working") }
        }
        return cut
    }

    private func visibleGrid(_ elements: [UIKitComparison.Element], windowHeight: CGFloat,
                             missingIdentifiers: Set<String>) -> [UIKitComparison.Element] {
        elements.filter { element in
            guard let frame = element.frame, frame.minX > PadShellViewController.railWidth,
                  element.label?.hasPrefix("Agent ") == true else { return true }
            // SwiftUI's lazy grid can leave an unconfigured card partly below the viewport.
            // Offscreen cards have a separate order, label and focus test.
            return frame.midY < windowHeight - 20
        }.enumerated().map { order, item in
            var element = item
            element.readingOrder = order
            // The SwiftUI reference omits the declared button IDs from its captured elements.
            if let label = element.label, missingIdentifiers.contains(label), let id = element.accessibilityIdentifier,
               id.hasPrefix("pad-card-") || id.hasPrefix("pad-filter-") {
                element.accessibilityIdentifier = nil
            }
            return element
        }
    }

    @Test func gridKeepsEveryCardInVoiceOverOrderAndFocusScrollsItIntoView() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let fixture = HomeFixturePages()
        let fleet = MenuFurnitureLaunchFixture.fleet(count: 40, withFaces: false)
        let shell = MenuFurnitureLaunchFixture.grid(provider: fixture, fleet: fleet)
        shell.chrome.summaries["agent-39"] = PadAgentSummary(state: .init(text: "Idle", tone: .quiet),
            isWorking: false, status: "Ready for review.")
        window.rootViewController = shell
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        let grid = try #require(shell.gridPage)
        let cards = try #require(grid.cards.accessibilityElements as? [PadCardAccessibilityElement])
        #expect(cards.count == fleet.count)
        #expect(cards.compactMap(\.accessibilityIdentifier) == fleet.map { "pad-card-\($0.agentID)" })
        #expect(cards.compactMap { $0.accessibilityLabel?.components(separatedBy: ", ").first } == fleet.map(\.displayName))
        let original = try UIKitComparison.readAccessibility(from: Self.references, named: "menu-furniture-grid-1180x820-light")
        let originalCardNames = Set(original.filter { ($0.frame?.minX ?? 0) >= 72 }.compactMap(\.label)
            .map { $0.components(separatedBy: ", ")[0] }.filter { $0.hasPrefix("Agent ") })
        let originalOrder = fleet.map(\.displayName).filter(originalCardNames.contains)
        let nativeOrder = cards.compactMap { $0.accessibilityLabel?.components(separatedBy: ", ").first }
            .filter(originalCardNames.contains)
        #expect(nativeOrder == originalOrder)
        let identifiers = identifiers(in: grid.view)
        for filter in PadGridFilter.allCases { #expect(identifiers.contains("pad-filter-\(filter.rawValue)")) }
        #expect(identifiers.contains("pad-asks-column"))

        let last = try #require(cards.last)
        let rowAbove = try #require(cards.last {
            $0.contentFrame.minY < last.contentFrame.minY && $0.contentFrame.minX == last.contentFrame.minX
        })
        #expect(last.contentFrame.minY - rowAbove.contentFrame.minY == 160)
        #expect(last.accessibilityLabel == "Agent 40, Idle, Ready for review.")
        #expect(!grid.cards.bounds.intersects(last.contentFrame))
        #expect(!grid.cards.subviews.contains { $0.accessibilityLabel == last.accessibilityLabel })
        last.accessibilityElementDidBecomeFocused()
        #expect(grid.cards.bounds.contains(last.contentFrame))
        #expect(grid.cards.subviews.contains { $0.accessibilityLabel == last.accessibilityLabel })
        #expect(grid.cards.accessibilityElements?.last as? PadCardAccessibilityElement === last)
    }

    private func identifiers(in view: UIView) -> Set<String> {
        Set([view.accessibilityIdentifier].compactMap { $0 }).union(view.subviews.flatMap { identifiers(in: $0) })
    }

    @Test func quotasRedrawsSixtySecondsAfterOpenNotAtTheMinuteBoundary() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let opened = Date(timeIntervalSince1970: 100)
        let time = ManualFurnitureTime(opened)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey(); time.finish() }
        let model = await MenuFurnitureLaunchFixture.quotas(.populated, count: 20, resetAt: "1970-01-01T00:04:20Z")
        let page = MenuFurnitureLaunchFixture.quotaPage(model, clock: time.clock)
        window.rootViewController = page
        window.makeKeyAndVisible()
        // Layout can finish before viewDidAppear's clock task registers its first sleep.
        try #require(await WatchTestSupport.eventually { time.deadline != nil })
        window.layoutIfNeeded()
        let snapshots = page.snapshotsApplied
        let configured = page.viewsConfigured
        try #require(snapshots > 0 && configured > 0)
        #expect(model.readings.flatMap(\.reading.entries).count == 20)
        #expect(page.scroll.contentSize.height > page.scroll.bounds.height)
        #expect(abs(page.scroll.frame.maxY - page.view.bounds.maxY) <= 0.5)
        #expect(page.scroll.adjustedContentInset.bottom == page.view.safeAreaInsets.bottom)
        #expect(time.deadline == opened.addingTimeInterval(60))
        let labels = { UIKitComparison.accessibility(in: window).compactMap(\.label) }
        #expect(labels().contains { $0.contains("in 2m") })
        // Refresh and relayout without applying another snapshot or reconfiguring any views.
        for _ in 0..<3 { page.refresh(); page.view.setNeedsLayout(); page.view.layoutIfNeeded() }
        #expect((page.snapshotsApplied, page.viewsConfigured) == (snapshots, configured))
        for instant in [120.0, 159.0] {
            time.advance(to: Date(timeIntervalSince1970: instant))
            await Task.yield()
            #expect(page.clockRedraws == 0)
            #expect(page.snapshotsApplied == snapshots)
            #expect(labels().contains { $0.contains("in 2m") })
        }
        time.advance(to: opened.addingTimeInterval(60))
        try #require(await WatchTestSupport.eventually { page.clockRedraws > 0 })
        #expect(page.clockRedraws == 1)
        #expect(page.snapshotsApplied == snapshots + 1)
        #expect(labels().contains { $0.contains("in 1m") })
        #expect(time.deadline == opened.addingTimeInterval(120))
        time.advance(to: opened.addingTimeInterval(80))
        await Task.yield()
        #expect(page.clockRedraws == 1)
        #expect(page.snapshotsApplied == snapshots + 1)
    }

    @Test func unchangedGridDoesNotApplyOrConfigureCardsAndTypeResizesInPlace() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let time = ManualFurnitureTime(Date(timeIntervalSince1970: 100))
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey(); time.finish() }
        let chrome = PadShellChrome()
        let factory = HomeFixturePages()
        let fleet = MenuFurnitureLaunchFixture.fleet(count: 40, withFaces: false)
        let fixture = MenuFurnitureLaunchFixture.grid(provider: factory, fleet: fleet)
        chrome.fleet = fleet
        chrome.summaries = fixture.chrome.summaries
        let page = PadAgentGrid(chrome: chrome, attention: factory.attention, clock: time.clock, openAgent: { _ in },
                                openAsk: { _ in }, openFilter: {}, onEmptyAction: { _ in })
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = page
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(75))
        window.layoutIfNeeded()
        let counts = (page.snapshotsApplied, page.viewsConfigured)
        try #require(counts.0 > 0 && counts.1 > 0 && counts.1 < fleet.count)
        let height = page.cards.frame.minY
        for _ in 0..<3 { page.refresh(); page.view.setNeedsLayout(); page.view.layoutIfNeeded() }
        #expect((page.snapshotsApplied, page.viewsConfigured) == counts)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        try await Task.sleep(for: .milliseconds(75))
        window.layoutIfNeeded()
        #expect(window.rootViewController === page)
        #expect(page.cards.frame.minY > height)
        #expect(page.snapshotsApplied > counts.0)
    }

    @Test func filterControlsKeepTheirTapsAndTheExpandedListReachesTheBottom() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let rows = (1...40).map { i in
            FleetFilterRow(agentID: "agent-\(i)", workspace: "Financial Operations Workspace \(i)",
                           project: nil, harness: nil, device: nil)
        }
        let filter = FilterDrawerViewController(filter: FleetFilter(), rows: rows, faces: [:])
        var changes: [FleetFilter] = []
        filter.onChange = { changes.append($0) }
        let root = DrawerSurface(drawer: filter)
        window.rootViewController = root
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(425))
        window.layoutIfNeeded()
        let chip = try #require(controls(in: filter.view).first { $0.accessibilityLabel == "Financial Operations Workspace 1" })
        let center = chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: window)
        #expect(window.hitTest(center, with: nil)?.isDescendant(of: chip) == true)
        chip.sendActions(for: .touchUpInside)
        #expect(changes.last?.workspaces == ["Financial Operations Workspace 1"])
        try await Task.sleep(for: .milliseconds(50))
        let clear = try #require(controls(in: filter.view).first { $0.accessibilityLabel == "Clear all" })
        clear.sendActions(for: .touchUpInside)
        #expect(changes.last?.isEmpty == true)
        try await Task.sleep(for: .milliseconds(50))
        let expand = try #require(controls(in: filter.view).first { $0.accessibilityLabel == "Show all 40" })
        filter.scroll.scrollRectToVisible(expand.convert(expand.bounds, to: filter.scroll), animated: false)
        expand.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(350))
        #expect(filter.model.sections.first?.chips.count == 40)
        #expect(filter.scroll.contentSize.height > filter.scroll.bounds.height)
        #expect(abs(filter.scroll.frame.maxY - filter.view.bounds.maxY) <= 0.5)
        #expect(filter.scroll.adjustedContentInset.bottom == filter.view.safeAreaInsets.bottom)
        let fewer = try #require(controls(in: filter.view).first { $0.accessibilityLabel == "Show fewer" })
        filter.scroll.scrollRectToVisible(fewer.convert(fewer.bounds, to: filter.scroll), animated: false)
        checkTaps(in: root.view, window: window, named: "expanded filter scrolled to the bottom")
        fewer.sendActions(for: .touchUpInside)
        #expect(filter.model.sections.first?.chips.count == FilterDrawerPresentation.foldedLimit)
    }

    @Test func tappingQuotaAccountShowsTheDetentedSheetAndHoldButton() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let model = await MenuFurnitureLaunchFixture.quotas(.populated, count: 20)
        let page = MenuFurnitureLaunchFixture.quotaPage(model)
        window.rootViewController = page
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(75))
        window.layoutIfNeeded()
        let account = try #require(controls(in: page.view).first { $0.accessibilityLabel?.hasPrefix("quota-01@example.com") == true })
        let center = account.convert(CGPoint(x: account.bounds.midX, y: account.bounds.midY), to: window)
        #expect(window.hitTest(center, with: nil)?.isDescendant(of: account) == true)
        account.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(525))
        let sheet = try #require(page.presentedViewController as? QuotaAccountSheet)
        let presentation = try #require(sheet.sheetPresentationController)
        #expect(presentation.detents.map(\.identifier) == [.medium, .large])
        #expect(presentation.prefersGrabberVisible)
        presentation.animateChanges { presentation.selectedDetentIdentifier = .large }
        try await Task.sleep(for: .milliseconds(475))
        let hold = try #require(controls(in: sheet.view).compactMap { $0 as? PaperHoldButton }.first)
        sheet.scroll.scrollRectToVisible(hold.convert(hold.bounds, to: sheet.scroll), animated: false)
        let target = hold.convert(CGPoint(x: hold.bounds.midX, y: hold.bounds.midY), to: window)
        #expect(window.hitTest(target, with: nil)?.isDescendant(of: hold) == true)
        hold.sendActions(for: .touchUpInside)
        #expect(controls(in: sheet.view).contains { $0 === hold })
    }

    private func controls(in view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap { controls(in: $0) }
    }

    private func checkTaps(in root: UIView, window: UIWindow, named name: String) {
        func visit(_ view: UIView, clip: CGRect) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            let actionableControl = (view as? UIControl).map { $0.isEnabled && ($0.isAccessibilityElement || $0 is UITextField) } ?? false
            let menuRow = view is UITableViewCell && view.accessibilityTraits.contains(.button)
            if actionableControl || menuRow {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if visible.contains(center) {
                    #expect(window.hitTest(center, with: nil)?.isDescendant(of: view) == true,
                            "\(name) doesn't hit \(view.accessibilityLabel ?? String(describing: type(of: view))) at \(center)")
                }
            }
            let childClip = view.clipsToBounds ? visible : clip
            if !childClip.isEmpty { for child in view.subviews { visit(child, clip: childClip) } }
        }
        visit(root, clip: window.bounds)
    }

    private func makeSurface(_ state: State, provider: HomeFixturePages, fleet: [DockItem]) async -> UIViewController {
        switch state {
        case .loading, .unavailable, .unavailableMany, .failed, .stale, .quotas, .multipleComputers:
            let reading: MenuFurnitureLaunchFixture.Reading = switch state {
            case .loading: .loading
            case .unavailable: .unavailable
            case .unavailableMany: .unavailableMany
            case .failed: .failed
            case .stale: .stale
            case .multipleComputers: .multipleComputers
            default: .populated
            }
            return await MenuFurnitureLaunchFixture.quotaPage(MenuFurnitureLaunchFixture.quotas(reading, count: state == .quotas ? 20 : 6))
        case .menu, .menuAccount:
            return MenuDrawerViewController(current: state == .menuAccount ? .quotas : .alfonsos,
                                            account: state == .menuAccount ? "reader@example.com" : nil)
        case .filterEmpty, .filter, .filterSelected, .filterUnfolded, .filterNoMatch, .filterFolded, .filterExpanded:
            let selected: FleetFilter = switch state {
            case .filterSelected: FleetFilter(workspaces: ["Workspace 1"], harnesses: ["opencode"])
            case .filterNoMatch: FleetFilter(workspaces: ["Workspace 2"], projects: ["Design"], harnesses: ["opencode"])
            default: FleetFilter()
            }
            let rows: [FleetFilterRow] = switch state {
            case .filterEmpty: []
            case .filterFolded, .filterExpanded: (1...40).map { i in
                FleetFilterRow(agentID: "desk-\(i)", workspace: "Regional Research Desk \(i)",
                               project: nil, harness: nil, device: nil)
            }
            default: MenuFurnitureLaunchFixture.filterRows(fleet)
            }
            let faces = Dictionary(uniqueKeysWithValues: fleet.compactMap { item in item.avatar.map { (item.agentID, $0) } })
            let drawer = FilterDrawerViewController(filter: selected, rows: rows, faces: faces)
            if state == .filterUnfolded || state == .filterExpanded { drawer.model.setUnfolded(.workspace, true) }
            return DrawerSurface(drawer: drawer)
        case .grid, .gridEmpty, .gridWaiting, .gridWorking, .gridIdle, .gridSearch, .gridLong:
            var items = state == .gridEmpty ? [] : fleet
            if state == .gridLong { items[0].displayName = "Agent with a long name for quarterly financial operations and reporting" }
            let filter: PadGridFilter = switch state {
            case .gridWaiting: .needsYou
            case .gridWorking: .working
            case .gridIdle: .idle
            default: .all
            }
            return MenuFurnitureLaunchFixture.grid(provider: provider, fleet: items, filter: filter,
                query: state == .gridSearch ? "Agent 01" : "", searches: state == .gridSearch, selected: items.first?.agentID)
        default:
            return account(state)
        }
    }

    private func account(_ state: State) -> UIViewController {
        let claude = [.claudeHold, .claudeChecking, .claudeReset].contains(state)
        let provider = claude ? "claude" : "codex"
        let names = ["session", "weekly", "model_weekly", "future_kind"]
        let saved = QuotaSavedResets(availableCount: state == .claudeReset ? 3 : 4,
            kinds: claude ? names.filter { state != .claudeReset || $0 != "session" }.map { .init(kind: $0, availableCount: 1) } : [])
        let isCredit = state == .accountCredit
        let entry = QuotaEntry(provider: isCredit ? "deepseek" : provider, account: "reports@example.com",
            email: "reports@example.com", organisation: "Reporting", plan: "pro",
            windows: isCredit || claude ? [] : [.init(id: "primary", usedPercent: 100, windowKind: "five_hour")],
            pools: isCredit ? [.init(id: "purchased", label: "Purchased credit", funding: "purchased")] : [],
            savedResets: state == .account || isCredit ? nil : saved)
        return QuotaAccountSheet(entry: entry, computer: "Studio",
            useSavedReset: claude || state == .account || isCredit ? nil : { .reset },
            hasSavedResetToCheck: state == .codexChecking || state == .claudeChecking,
            checkSavedReset: { try? await Task.sleep(for: .seconds(60)); return nil },
            useClaudeSavedReset: claude ? { _ in .reset } : nil,
            canUseClaudeSavedReset: { _ in true }, openClaudeSavedResetKind: state == .claudeChecking ? "session" : nil,
            initialClaudeResetOutcomes: state == .claudeReset ? ["session": .reset] : [:],
            initialSavedResetOutcome: state == .codexReset ? .reset : state == .codexUnconfirmed ? .unconfirmed : nil)
    }

    private final class DrawerSurface: UIViewController, HomeDrawerHost {
        let drawerCard = UIView()
        let drawer: FilterDrawerViewController
        private lazy var presenter = HomeDrawerPresenter(host: self)

        init(drawer: FilterDrawerViewController) {
            self.drawer = drawer
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            drawerCard.frame = view.bounds
            drawerCard.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            drawerCard.backgroundColor = AgentPagePalette.UIColors.paper
            view.addSubview(drawerCard)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presenter.present(drawer, from: .trailing)
        }
    }
}

@MainActor
private final class ManualFurnitureTime {
    private var now: Date
    private(set) var deadline: Date?
    private var waiter: CheckedContinuation<Void, any Error>?
    private var finished = false

    init(_ date: Date) { now = date }

    var clock: MenuPageClock {
        MenuPageClock(now: { self.now }, sleep: { date in
            guard !self.finished else { throw CancellationError() }
            self.deadline = date
            if self.now >= date { return }
            try await withCheckedThrowingContinuation { self.waiter = $0 }
        })
    }

    func advance(to date: Date) {
        now = date
        if let deadline, date >= deadline {
            let waiting = waiter
            waiter = nil
            waiting?.resume()
        }
    }

    func finish() {
        finished = true
        let waiting = waiter
        waiter = nil
        waiting?.resume(throwing: CancellationError())
    }
}
