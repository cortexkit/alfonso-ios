import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ChatDetailGearTests {
    @Test func aWidthChangeInvalidatesRowMetricsButAHeightChangeKeepsTheUsualContext() throws {
        let layout = TranscriptExactFlowLayout()
        let frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let collection = TranscriptCollectionView(frame: frame, collectionViewLayout: layout)
        let width = CGRect(x: 0, y: 0, width: 560, height: frame.height)
        let height = CGRect(x: 0, y: 0, width: frame.width, height: 460)
        let widthContext = try #require(layout.invalidationContext(forBoundsChange: width) as? UICollectionViewFlowLayoutInvalidationContext)
        let heightContext = try #require(layout.invalidationContext(forBoundsChange: height) as? UICollectionViewFlowLayoutInvalidationContext)
        #expect(widthContext.invalidateFlowLayoutDelegateMetrics)
        #expect(!heightContext.invalidateFlowLayoutDelegateMetrics)
        withExtendedLifetime(collection) {}
    }

    @Test func aReadOnlyChatGearEnablesWhenItsAgentArrivesAndStillAnchorsTheImageViewer() async throws {
        let fixture = try ChatDetailGearFixture()
        defer { fixture.tearDown() }
        let directory = AgentCreatureDirectory()
        let screen = fixture.pushReadOnlyChat(directory: directory)
        let gear = try fixture.gear(in: screen.navigationController!.navigationBar)
        #expect(screen.chat.isReadOnly)
        #expect(!gear.isEnabled)
        gear.sendActions(for: .touchUpInside)
        #expect(screen.presentedViewController == nil)

        directory.update([.init(agentID: fixture.agentID, name: "CORAL", harness: "pi", session: screen.chat.session,
                                 creature: nil)])
        try await ChatDetailSheetFixture.wait("the pushed gear to enable") { gear.isEnabled }
        let geometry = try #require(ConversationNavigationChromeGeometry.captured(by: screen.chat, in: fixture.window))
        let frame = fixture.window.convert(gear.accessibilityFrame, from: nil)
        #expect(geometry.trailingFrame == frame)
        let sheet = try await fixture.tapGear(in: screen)
        #expect(sheet.sheetPresentationController?.selectedDetentIdentifier == .medium)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)
    }

    @Test func aPeerThreadDoesNotGetAChatDetailGear() throws {
        let fixture = try ChatDetailGearFixture()
        defer { fixture.tearDown() }
        fixture.pages.peer = PeerThreadPage(route: PeerThreadRoute(computerKey: "fixture", agentID: "coral", otherAgentID: "ale",
            agentName: "CORAL", otherName: "ALE"), client: nil, openAgent: {})
        let home = try #require(fixture.container.shell as? HomeViewController)
        home.rebuildChat(for: fixture.agentID)
        fixture.window.layoutIfNeeded()
        #expect(!WindowAccessibilityTree.contains(label: "Chat detail", in: fixture.window))
    }

    @Test func switchingShellWidthDismissesTheDetailAndRemeasuresTheSameChat() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        let pad = try #require(fixture.container.shell as? PadShellViewController)
        let collection = try #require(fixture.pages.chat.collectionView)
        func rowHeights() -> [CGFloat] {
            guard collection.numberOfSections > 0 else { return [] }
            return (0..<collection.numberOfItems(inSection: 0)).compactMap { item in
                collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.size.height
            }
        }
        try await ChatDetailSheetFixture.wait("the regular-width transcript row") {
            fixture.window.layoutIfNeeded()
            return rowHeights().count >= 5
        }
        let regularWidth = collection.bounds.width
        let regularHeights = rowHeights()
        let detail = try await fixture.tapGear(in: pad)
        if fixture.isPad {
            let popover = try #require(detail.popoverPresentationController)
            let gear = try fixture.gear(in: pad.view)
            #expect(popover.sourceView === gear)
            #expect(popover.arrowDirection == .up)
            #expect(detail.view.convert(detail.view.bounds, to: fixture.window).minY >= gear.convert(gear.bounds, to: fixture.window).maxY)
            #expect(detail.view.bounds.width == 380)
            #expect(fixture.visibleControl("width.comfortable", in: detail)?.isSelected == true)
        } else {
            #expect(detail.sheetPresentationController != nil)
            #expect(fixture.visibleControl("width.focused", in: detail) == nil)
        }

        fixture.window.traitOverrides.horizontalSizeClass = .compact
        try await ChatDetailSheetFixture.wait("the shell swap and dismissal") {
            fixture.window.layoutIfNeeded()
            return fixture.container.shell is HomeViewController && detail.presentingViewController == nil
        }
        let compact = try #require(fixture.container.shell as? HomeViewController)
        #expect(compact.selection.pane == .chat)
        #expect(fixture.pages.chat.parent === compact)
        try await ChatDetailSheetFixture.wait("the compact-width collection to fill the pager and rewrap") {
            compact.view.layoutIfNeeded()
            fixture.pages.chat.view.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - compact.pager.bounds.width) < 1
                && zip(rowHeights(), regularHeights).contains { $0 < $1 }
        }
        let compactHeights = rowHeights()
        #expect(compactHeights.count == regularHeights.count)
        #expect(zip(compactHeights, regularHeights).contains { $0 < $1 },
                "Compact \(collection.bounds.width) pt: \(compactHeights); regular \(regularWidth) pt: \(regularHeights)")
        let sheet = try await fixture.tapGear(in: compact)
        #expect(sheet.modalPresentationStyle == .pageSheet)
        #expect(fixture.visibleControl("width.focused", in: sheet) == nil)

        fixture.window.traitOverrides.horizontalSizeClass = .regular
        try await ChatDetailSheetFixture.wait("the restored shell and row measurements") {
            fixture.window.layoutIfNeeded()
            return fixture.container.shell is PadShellViewController && sheet.presentingViewController == nil
                && collection.bounds.width == regularWidth && rowHeights() == regularHeights
        }
        let restored = try #require(fixture.container.shell as? PadShellViewController)
        #expect(restored !== pad && fixture.pages.chat.parent === restored)
        let restoredDetail = try await fixture.tapGear(in: restored)
        #expect((fixture.visibleControl("width.comfortable", in: restoredDetail) != nil) == fixture.isPad)
    }

    @Test func iPadWidthPicksLimitTheColumnAndRemeasureRows() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        guard fixture.isPad else { return }
        let directory = AgentCreatureDirectory()
        let screen = fixture.pushReadOnlyChat(directory: directory)
        directory.update([.init(agentID: fixture.agentID, name: "CORAL", harness: "pi", session: screen.chat.session,
                        creature: nil)])
        let sheet = try await fixture.tapGear(in: screen)
        let collection = try #require(screen.chat.collectionView)
        func rowHeights() -> [CGFloat] {
            guard collection.numberOfSections > 0 else { return [] }
            return (0..<collection.numberOfItems(inSection: 0)).compactMap { item in
                collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))?.size.height
            }
        }
        let focused = try #require(fixture.visibleControl("width.focused", in: sheet))
        let wide = try #require(fixture.visibleControl("width.wide", in: sheet))
        try await fixture.tap(focused)
        let rowMargins = 2 * TranscriptRowView.horizontalPadding
        try await ChatDetailSheetFixture.wait("the Focused column and measured rows") {
            fixture.window.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - rowMargins - 560) < 1 && rowHeights().count >= 5
        }
        let focusedHeights = rowHeights()
        try await fixture.tap(wide)
        let expected = min(960, screen.view.safeAreaLayoutGuide.layoutFrame.width - rowMargins)
        try await ChatDetailSheetFixture.wait("the Wide column and newly wrapped row") {
            fixture.window.layoutIfNeeded()
            collection.layoutIfNeeded()
            return abs(collection.bounds.width - rowMargins - expected) < 1
                && zip(rowHeights(), focusedHeights).contains { $0 < $1 }
        }
        let wideHeights = rowHeights()
        #expect(wideHeights.count == focusedHeights.count)
        #expect(zip(wideHeights, focusedHeights).contains { $0 < $1 },
                "Wide: \(wideHeights); Focused: \(focusedHeights)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CHAT_DETAIL_GEAR_OUTSIDE_TAP"] == "1"))
    func iPadOutsideTapDismissesTheHomePopover() async throws {
        let fixture = try ChatDetailGearFixture(sizeClass: .regular)
        defer { fixture.tearDown() }
        try #require(fixture.isPad)
        let pad = try #require(fixture.container.shell as? PadShellViewController)
        let sheet = try await fixture.tapGear(in: pad)
        try #require(sheet.popoverPresentationController != nil && sheet.presentingViewController != nil)
        print("Waiting for the simulator outside tap on the home Chat detail popover")
        try await ChatDetailSheetFixture.wait("UIKit to dismiss after an outside tap", attempts: 1200) {
            sheet.presentingViewController == nil
        }
        #expect(try fixture.gear(in: pad.view).isEnabled)
    }

    @Test func mountedGearAndChatDetailRenderInLightDarkAndLargestText() async throws {
        let folder = try TestRenders.folder("s08-gear")
        for style in [UIUserInterfaceStyle.light, .dark] {
            for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let fixture = try ChatDetailGearFixture(sizeClass: UIDevice.current.userInterfaceIdiom == .pad ? .regular : .compact,
                    style: style, textSize: size)
                defer { fixture.tearDown() }
                let shell = try #require(fixture.container.shell)
                try await fixture.offerSearch()
                let collection = try #require(fixture.pages.chat.collectionView)
                try await ChatDetailSheetFixture.wait("the render transcript") {
                    fixture.window.layoutIfNeeded()
                    return collection.visibleCells.count >= 3
                }
                let theme = style == .light ? "light" : "dark"
                let geometry = "\(Int(fixture.window.bounds.width))x\(Int(fixture.window.bounds.height))"
                let stem = "\(geometry)-\(theme)-\(size == .large ? "default" : "axxxl")"
                #expect(UIKitComparison.accessibility(in: fixture.window).contains { $0.accessibilityIdentifier == "chat-detail.gear" })
                try capture("\(stem)-chat", in: fixture.window, folder: folder)
                let sheet = try await fixture.tapGear(in: shell)
                if fixture.isPad && size == .large, let activity = fixture.visibleControl("level.activity", in: sheet) {
                    try await fixture.tap(activity)
                }
                #expect(UIKitComparison.accessibility(in: fixture.window).contains { $0.accessibilityIdentifier == "chat-detail.title" })
                try capture("\(stem)-detail", in: fixture.window, folder: folder)
            }
        }
    }

    private func capture(_ name: String, in window: UIWindow, folder: URL?) throws {
        window.layoutIfNeeded()
        let truncations = UIKitComparison.truncations(in: window)
        #expect(truncations.isEmpty, "\(name): \(truncations.map(\.description))")
        guard let folder else { return }
        let capture = try UIKitComparison.capture(window)
        try capture.png.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
        try capture.writeAccessibility(to: folder, named: name)
    }
}
