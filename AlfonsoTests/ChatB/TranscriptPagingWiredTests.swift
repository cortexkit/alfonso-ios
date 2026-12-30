import Foundation
import Synchronization
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Guards that the collection-backed chat surface actually pages and owns scroll
/// position, with rows measured by their own UIKit views before insertion.
@MainActor
struct TranscriptPagingWiredTests {
    private func chatViewSource() throws -> String {
        return try AlfonChatSource.read()
    }

    /// The scan found both the chat screen and its UIKit list, so these checks
    /// cannot accidentally examine unrelated source or miss the collection-backed
    /// implementation.
    @Test func theScanReachesTheCollectionBackedChatSurface() throws {
        let source = try chatViewSource()
        #expect(source.contains("final class AlfonChatViewController: UIViewController"), "scanned the wrong file")
        #expect(source.contains(
            "final class TranscriptCollectionController: NSObject, UICollectionViewDelegateFlowLayout"), """
            the scan did not reach the collection-backed transcript list
            """)
        #expect(source.contains("UICollectionViewDiffableDataSource"), """
            the transcript is not driven by a diffable collection data source
            """)
    }

    /// The rows are plain UIKit cells. A hosting controller per row is the shape
    /// this surface existed to remove: it rebuilt one hosted SwiftUI hierarchy per
    /// loaded row on every width change, and measured rows by fitting a throwaway
    /// host. The cell holds the row view directly, and the height comes from the
    /// row view's own measurement.
    @Test func theCellsArePlainUIKit() throws {
        let source = try chatViewSource()
        #expect(!source.contains("UIHostingController"), """
            a transcript row is still hosted in a SwiftUI controller
            """)
        #expect(!source.contains("UIHostingConfiguration"), """
            a transcript row is still hosted through a SwiftUI configuration
            """)
        #expect(source.contains("final class TranscriptRowCell: UICollectionViewCell"), """
            the transcript cell is not a plain collection view cell
            """)
        #expect(source.contains("private let row = TranscriptRowView()"), """
            the cell does not hold the UIKit row view directly
            """)
    }

    /// A reader away from the newest keeps the first visible item at its screen
    /// position through every change, an older page prepended included.
    @Test func prependingPreservesTheReadersVisibleAnchor() throws {
        let source = try chatViewSource()
        #expect(source.contains("isPurePrepend"), """
            older-page insertion is not distinguished from an ordinary transcript update
            """)
        #expect(source.contains("let stationary = firstVisibleItem("), """
            the visible item is not named before older messages shift every index
            """)
        #expect(source.contains("if !keepAtNewest, let stationary {"),
            "a reader away from the newest does not keep their visible row through every change")
        let prepend = source.components(
            separatedBy: "if !keepAtNewest, let stationary {")
        try #require(prepend.count > 1, "no stationary-row preservation path exists")
        let prependBody = prepend[1].prefix(400)
        #expect(prependBody.contains("collectionView.preserve(")
            && prependBody.contains("itemID: stationary.id"), """
            older insertion does not preserve the named stationary item
            """)
        #expect(source.contains("attributes.frame.minY - preservedDistanceFromTop"), """
            the captured item is not restored to its previous visual position
            """)
    }

    /// Arrivals follow the end only while the reader is already there.
    @Test func newArrivalsDoNotPullAReaderOutOfHistory() throws {
        let source = try chatViewSource()
        #expect(source.contains(
            "let keepAtNewest = forceNewest || (wasAtNewest && !isPrepending && (!preferVisibleAnchor || !anchorEvenAtNewest || stationary == nil))"), """
            an ordinary arrival can move a reader who is away from the newest message
            """)
        #expect(source.contains("collectionView.positionAtNewest()"), """
            following the end does not position to the collection's exact content edge
            """)
        #expect(source.contains("collectionView.sticksToBottom = false"), """
            beginning a reading gesture does not release automatic bottom pinning
            """)
    }
}

@MainActor
struct ConversationFreshnessIndicatorTests {
    /// A quick successful read must cancel the scheduled reveal. If `begin()` no
    /// longer sleeps before publishing, this named test observes `true` and fails.
    @Test func fastReadNeverRevealsFreshnessIndicator() async throws {
        var visibilityChanges: [Bool] = []
        let indicator = ConversationFreshnessOverrun(delay: .milliseconds(80), onVisibilityChange: {
            visibilityChanges.append($0)
        })

        indicator.begin()
        try await Task.sleep(for: .milliseconds(10))
        indicator.finish()
        try await Task.sleep(for: .milliseconds(100))

        #expect(!indicator.isVisible)
        #expect(!visibilityChanges.contains(true),
                "the delayed reveal ran after a fast read had already completed")
        #expect(AlfonChatViewController.freshnessRevealDelay >= .milliseconds(350))
    }

    /// Waits for the delayed reveal. A fixed sleep failed when a busy machine
    /// ran the reveal task late; the reveal itself, not its timing, is the claim.
    private func waitForReveal(_ indicator: ConversationFreshnessOverrun) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !indicator.isVisible, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func slowReadRevealsThenRetiresFreshnessIndicator() async throws {
        let indicator = ConversationFreshnessOverrun(delay: .milliseconds(10))

        indicator.begin()
        try await waitForReveal(indicator)
        #expect(indicator.isVisible)

        indicator.finish()
        #expect(!indicator.isVisible)
    }

}

/// Reading gestures in the conversation.
struct ChatGestureTests {

    /// The tool sheet offers a way out.
    ///
    /// It is presented as a sheet, which has no back button. A downward swipe also
    /// dismisses it, but that is a gesture the reader has to already know.
    @Test func theToolSheetHasAnExplicitDismiss() throws {
        let url = TestFolders.repository
            .appendingPathComponent("Alfonso/Chat/ToolCallDetailView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing")

        #expect(source.contains("dismiss(animated: true)"), "the sheet has no explicit way to close it")
    }
}

/// The attachment pickers are presented by the conversation, not by the composer.
///
/// A control that hosts its own presentation presents from whatever view it sits
/// in. Presenting from the screen itself keeps the presenting context the screen,
/// wherever the button is moved to.
struct ComposerPresentationTests {

    private func read(_ path: String) throws -> String {
        try String(
            contentsOf: TestFolders.repository
                .appendingPathComponent(path),
            encoding: .utf8)
    }

    @Test func theJumpButtonStaysInTheScreenHitTestingTree() throws {
        let source = try AlfonChatSource.read()
        try #require(!source.isEmpty, "scanned nothing")

        // The jump control stays in the screen's own view, where its touches
        // are this screen's. Where it sits relative to the bar is exercised in
        // ComposerPageBarTests.
        #expect(source.contains("composerStack.addArrangedSubview(jumpBand)"))
        #expect(source.contains("view.addSubview(composerStack)"),
            "the jump control's stack is no longer part of the screen's own view")
        #expect(source.contains(
            "jumpBand.heightAnchor.constraint(\n                equalToConstant: ComposerMetrics.jumpControlBandHeight)"), """
            the jump button can render outside its parent and lose touches
            """)
    }

    /// The attachment chooser belongs to the glass button so UIKit can expand
    /// that control into its menu instead of presenting an unrelated surface.
    @Test func theAttachmentChoiceBelongsToTheGlassButtonMenu() throws {
        let composer = try read("Alfonso/Chat/KeyboardAttachedComposer.swift")
        let screen = try AlfonChatSource.read()

        #expect(composer.contains("attachButton.menu = UIMenu"), """
            the attachment choices are not attached to the Add control
            """)
        #expect(composer.contains("attachButton.showsMenuAsPrimaryAction = true"), """
            tapping the Add control does not ask UIKit to expand its menu
            """)
        #expect(screen.contains("composerContainer.onChooseAttachmentSource"), """
            the screen no longer receives the button menu's picker choice
            """)
        #expect(!screen.contains("popoverPresentationController"), """
            the old attachment popover still competes with the button menu
            """)
    }

    /// The pickers are presented from the conversation screen itself.
    ///
    /// The screen presents them modally from its own window; a picker hosted
    /// inside the composer would present from whatever view the button sits in.
    @Test func pickersArePresentedFromTheConversation() throws {
        let source = try AlfonChatSource.read()

        #expect(source.contains("PHPickerViewController(configuration: configuration)"), """
            the photo picker is not presented from the conversation
            """)
        #expect(source.contains("UIDocumentPickerViewController("), """
            the file importer is not presented from the conversation
            """)
        #expect(source.contains("present(picker, animated: true)"), """
            the pickers are not presented by the screen
            """)
    }

}

/// UIKit keeps continuous offsets and item measurements inside one layout owner.
struct CollectionLayoutOwnershipTests {
    private func chatSource() throws -> String {
        try AlfonChatSource.read()
    }

    /// The removed geometry loop cannot be reintroduced: nothing about the
    /// collection's continuous scroll position feeds the screen's layout, and no
    /// time-based correction window competes with the collection layout.
    @Test func layoutMeasurementsDoNotFeedTheScreenLayout() throws {
        let source = try chatSource()
        #expect(!source.contains("onScrollGeometryChange"), """
            collection geometry is being reported into SwiftUI again
            """)
        #expect(!source.contains("settleUntil"), """
            a timed correction loop is competing with the collection layout
            """)
        #expect(!source.contains("ScrollPosition"), """
            SwiftUI still owns a continuous transcript scroll position
            """)
        #expect(source.contains("controller.onAtNewestChanged = { [weak self] atNewest in"), """
            the collection does not expose the discrete answer used by the jump control
            """)
        #expect(source.contains("self?.setAwayFromNewest(!atNewest)"), """
            the discrete answer does not reach the jump control
            """)
    }

    /// Unrelated updates return before walking the transcript entries, and cell
    /// configuration resolves an entry by stable identity rather than scanning.
    @Test func ordinaryUpdatesAndCellReuseDoNotScanTheConversation() throws {
        let source = try chatSource()
        let versionGuard = try #require(source.range(of: "guard contentChanged else"))
        let entryWalk = try #require(source.range(of: "let newIDs = newEntries.map"))
        #expect(versionGuard.lowerBound < entryWalk.lowerBound, """
            every update walks the whole transcript before checking its version
            """)
        #expect(source.contains("entriesByID[itemID]"), """
            cell configuration searches the full transcript instead of using its stable id
            """)
    }
}

@MainActor
struct TranscriptCollectionMetricsTests {
    @Test func newestOffsetIncludesTheComposerClearance() {
        #expect(TranscriptCollectionMetrics.newestOffsetY(
            contentHeight: 1_000,
            viewportHeight: 400,
            adjustedTopInset: 6,
            adjustedBottomInset: 80) == 680)
    }

    @Test func aShortConversationStillRestsAtItsTopEdge() {
        #expect(TranscriptCollectionMetrics.newestOffsetY(
            contentHeight: 100,
            viewportHeight: 400,
            adjustedTopInset: 6,
            adjustedBottomInset: 80) == -6)
    }

    @Test func newestDetectionToleratesOnlyRoundingAtTheEdge() {
        #expect(TranscriptCollectionMetrics.isAtNewest(
            contentOffsetY: 679.5, newestOffsetY: 680))
        #expect(!TranscriptCollectionMetrics.isAtNewest(
            contentOffsetY: 678, newestOffsetY: 680))
    }

    @Test func onlyInsertionBeforeEveryExistingIdentityIsAPrepend() {
        #expect(TranscriptCollectionMetrics.isPurePrepend(
            oldIDs: ["3", "4"], newIDs: ["1", "2", "3", "4"]))
        #expect(!TranscriptCollectionMetrics.isPurePrepend(
            oldIDs: ["3", "4"], newIDs: ["3", "4", "5"]))
        #expect(!TranscriptCollectionMetrics.isPurePrepend(
            oldIDs: ["3", "4"], newIDs: ["1", "3", "5", "4"]))
    }


    @Test func aHostMessageIDKeepsDiffableIdentityAcrossTimestampRevision() {
        var turn = AgentTranscriptDecoder.decode(["messages": [[
            "ordinal": 8, "role": "assistant", "messageId": "msg-stable",
            "text": "first serving", "createdAtMs": 1_770_000_000_000,
        ]]]).messages[0]
        let originalID = AlfonChatEntry.turn(turn).id

        turn.ordinal = 108
        turn.createdAtMs = 1_770_000_000_001
        turn.text = "newer serving"

        #expect(AlfonChatEntry.turn(turn).id == originalID)
    }

    @Test func undatedTurnsRemainDistinctByOrdinal() {
        let first = AgentTranscriptMessage(
            ordinal: 8, role: "assistant", text: "first", blockSummaries: [])
        let second = AgentTranscriptMessage(
            ordinal: 9, role: "assistant", text: "second", blockSummaries: [])

        #expect(AlfonChatEntry.turn(first).id != AlfonChatEntry.turn(second).id)
    }

}

/// Transcript rows enter UIKit with final row-owned heights.
@MainActor
struct TranscriptExactHeightTests {
    private func containsPagingIndicator(in view: UIView) -> Bool {
        view is TranscriptPagingIndicatorView
            || view.subviews.contains { containsPagingIndicator(in: $0) }
    }

    private func source() throws -> String {
        try AlfonChatSource.read()
    }

    @Test func rowsAreMeasuredBeforeInsertion() throws {
        let source = try source()
        let prepare = try #require(source.range(of: "prepareHeights(for: width, entries: newEntries)"))
        let insertion = try #require(source.range(of: "dataSource.apply(snapshot", range: prepare.upperBound..<source.endIndex))
        #expect(prepare.lowerBound < insertion.lowerBound, "a snapshot can insert rows before their heights exist")

        // Every function that applies a snapshot measures first, so a row whose
        // height changes in place (an opened notice) is measured too, not only
        // rows the main update inserts.
        let functions = source.components(separatedBy: "func ").dropFirst()
        let applying = functions.filter { $0.contains("dataSource.apply(snapshot") }
        #expect(!applying.isEmpty)
        for body in applying {
            let apply = try #require(body.range(of: "dataSource.apply(snapshot"))
            let measured = body.range(of: "prepareHeights(").map { $0.lowerBound < apply.lowerBound } ?? false
            #expect(measured, "\(body.prefix(60)) applies a snapshot before measuring its rows")
        }
        #expect(source.contains("layout.estimatedItemSize = .zero"), "the layout can revise rows from estimates")
        #expect(!source.contains("UIHostingConfiguration"), "realised hosting cells can still self-size the list")
    }

    @Test func pagingIndicatorDrawsAtItsPromisedHeight() {
        let entry = AlfonChatEntry.loadingOlder
        let width: CGFloat = 390
        let promised = TranscriptRowView.height(entry: entry, width: width)
        let cell = TranscriptPagingIndicatorCell(frame: CGRect(x: 0, y: 0, width: width, height: promised))
        cell.layoutIfNeeded()
        #expect(containsPagingIndicator(in: cell),
            "the loading entry reserves space without drawing its spinner")

        let drawn = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(promised - drawn) < 0.5, """
            the paging row promised \(promised)pt but drew at \(drawn)pt, so replacing it \
            shifts every message below it
            """)
    }

    @Test func aPagingIndicatorStopsWhenHiddenOrRetired() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let list = TranscriptCollectionView(frame: window.bounds, collectionViewLayout: TranscriptExactFlowLayout())
        window.addSubview(list)
        window.isHidden = false
        let controller = TranscriptCollectionController()
        list.delegate = controller
        let cell = TranscriptPagingIndicatorCell(frame: CGRect(x: 0, y: 0, width: 390, height: 36))
        let spinner = try #require(cell.contentView.subviews.flatMap(\.subviews)
            .compactMap { $0 as? UIActivityIndicatorView }.first)
        #expect(!spinner.isAnimating, "a cell waiting for display must not animate")
        list.addSubview(cell)
        let path = IndexPath(item: 0, section: 0)
        list.delegate?.collectionView?(list, willDisplay: cell, forItemAt: path)
        #expect(spinner.isAnimating)
        cell.isHidden = true
        #expect(!spinner.isAnimating)
        cell.isHidden = false
        #expect(spinner.isAnimating)
        list.isHidden = true
        #expect(!spinner.isAnimating)
        list.isHidden = false
        #expect(spinner.isAnimating)
        list.delegate?.collectionView?(list, didEndDisplaying: cell, forItemAt: path)
        #expect(!spinner.isAnimating, "a retired cell must stop even if UIKit keeps it in the window")
        list.delegate?.collectionView?(list, willDisplay: cell, forItemAt: path)
        #expect(spinner.isAnimating, "a displayed cell must animate again after reuse")
        cell.removeFromSuperview()
        #expect(!spinner.isAnimating, "a cell detached from its window must stop")
    }

    @Test func aReusedFullTextRowKeepsItsSelectableViewAndLaysOutTheNewWords() throws {
        func prose(in view: UIView) -> SelectableMarkdownTextView? {
            if let text = view as? SelectableMarkdownTextView { return text }
            return view.subviews.lazy.compactMap(prose(in:)).first
        }
        func reply(_ ordinal: Int64, _ text: String) -> AlfonChatEntry {
            .turn(AgentTranscriptMessage(ordinal: ordinal, role: "assistant", text: text,
                blockSummaries: [], completion: .unknown))
        }
        let width: CGFloat = 390
        let row = TranscriptRowView(frame: .zero)
        row.mentionSnapshot = MentionDisplayTestsHelpers.snapshot
        let scope = ChatLinkScope(client: InstantSendTestsHelpers.Client(rows: 0))
        var quoted = ""
        scope.quoteSelection = { quoted = $0 }
        let first = reply(1, "First **words**.")
        row.frame.size = CGSize(width: width, height: TranscriptRowView.height(entry: first, width: width))
        row.render(entry: first, linkScope: scope, allowsTextReuse: true) { _ in }
        row.layoutIfNeeded()
        let firstView = try #require(prose(in: row))
        firstView.selectedRange = NSRange(location: 0, length: 5)

        let next = reply(2, String(repeating: "A longer line of **different words** for @ALE with a [reference](https://example.com). ", count: 8))
        let promised = MentionDisplay.$snapshot.withValue(MentionDisplayTestsHelpers.snapshot) {
            TranscriptRowView.height(entry: next, width: width)
        }
        row.frame.size.height = promised
        row.render(entry: next, linkScope: scope, allowsTextReuse: true) { _ in }
        row.layoutIfNeeded()
        let secondView = try #require(prose(in: row))
        #expect(secondView === firstView, "scroll reuse must not allocate another selectable text view for the same shape")
        #expect(secondView.isSelectable)
        #expect(secondView.selectedRange.length == 0)
        #expect(secondView.text.hasPrefix("A longer line of different words"))
        let shown = secondView.text as NSString
        let linkRange = shown.range(of: "reference")
        try #require(linkRange.location != NSNotFound)
        #expect(secondView.attributedText.attribute(.link, at: linkRange.location,
                                                    effectiveRange: nil) as? URL == URL(string: "https://example.com"))
        let selection = shown.range(of: "for \u{FFFC} with")
        try #require(selection.location != NSNotFound)
        let menu = try #require(secondView.delegate?.textView?(
            secondView, editMenuForTextInRanges: [NSValue(range: selection)], suggestedActions: []))
        let quote = try #require(ChatQuoteTests().actions(in: menu).first { $0.title == "Quote" })
        ChatQuoteTests().tap(quote)
        #expect(quoted == "for @ALE with")
        let drawn = row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(drawn - promised) < 0.5)

        row.render(entry: reply(3, "Another body.\n\n```swift\nlet n = 3\n```"), allowsTextReuse: true) { _ in }
        #expect(prose(in: row) !== secondView, "a changed segment shape must rebuild the row")

        row.render(entry: first, allowsTextReuse: true) { _ in }
        let textBeforeSimple = try #require(prose(in: row))
        row.render(entry: next) { _ in }
        #expect(prose(in: row) !== textBeforeSimple, "the ordinary renderer must not reuse a text slot")
    }

    /// Measurement and the cell consult the same row view: the height is the row
    /// view's own measurement, and the cell holds that same view. Two different
    /// renderers is how a row comes to want a different height than it was given.
    @Test func measurementAndCellsUseTheSameRowView() throws {
        let source = try source()
        #expect(source.contains("TranscriptRowView.height(entry: entry, width: width, store: richReplies, notices: notices, project: linkScope?.projectInformation, runOutcomeContext: linkScope?.runOutcomeContext, showsToolDetails: toolDetails != nil, toolRows: preparedTools(for: entry, width: width), runOutcomeSize: collectionView?.traitCollection.preferredContentSizeCategory ?? .large)"), """
            pre-insertion sizing bypasses the row view's own measurement
            """)
        #expect(source.contains("cell.render(entry: entry"), """
            cells render different code from sizing
            """)
        #expect(source.contains("private let row = TranscriptRowView()"), """
            the cell does not hold the row view the measurement describes
            """)
    }

    @Test func theCacheUsesIdentityAndWidth() {
        let cache = TranscriptRowHeightCache()
        let entry = AlfonChatEntry.sent(SentMessage(text: "hello"))
        var measurements = 0

        let first = cache.height(for: entry, width: 320) {
            measurements += 1
            return 41.2
        }
        let repeated = cache.height(for: entry, width: 320) {
            measurements += 1
            return 99
        }

        #expect(first == 42)
        #expect(repeated == 42)
        #expect(measurements == 1)
    }

    @Test func aTimestampRevisionRemeasuresUnderTheRetainedHostIdentity() throws {
        let cache = TranscriptRowHeightCache()
        var turn = try #require(AgentTranscriptDecoder.decode(["messages": [[
            "ordinal": 1, "role": "assistant", "messageId": "msg-height",
            "text": "short", "createdAtMs": 1_770_000_000_000,
        ]]]).messages.first)
        let original = AlfonChatEntry.turn(turn)
        _ = cache.height(for: original, width: 320) { 40 }

        turn.createdAtMs = 1_770_000_000_001
        turn.text = "a later serving with a different measured height"
        let revised = AlfonChatEntry.turn(turn)
        #expect(revised.id == original.id)
        cache.invalidate(ids: [revised.id])
        let revisedHeight = cache.height(for: revised, width: 320) { 75 }

        #expect(revisedHeight == 75)
        #expect(cache.cachedHeight(for: original.id, width: 320) == 75)
    }

    @Test func aReturningReplyKeepsItsHeightWhileTheEntryMatches() {
        let cache = TranscriptRowHeightCache()
        var message = AgentTranscriptMessage(ordinal: 1, role: "assistant", messageID: "reply-height",
            text: "The harbour is open.", blockSummaries: [])
        let original = AlfonChatEntry.turn(message)
        let width: CGFloat = 320
        _ = cache.height(for: original, width: width) { 42 }

        cache.invalidateIfEntryChanged(for: original, width: width)
        #expect(cache.cachedHeight(for: original.id, width: width) == 42)

        message.reasoning = ["The tide table confirms it."]
        let revised = AlfonChatEntry.turn(message)
        #expect(revised.id == original.id)
        cache.invalidateIfEntryChanged(for: revised, width: width)
        #expect(cache.cachedHeight(for: revised.id, width: width) == nil)
    }

    @Test func widthChangeInvalidatesEveryHeight() {
        let cache = TranscriptRowHeightCache()
        let entry = AlfonChatEntry.sent(SentMessage(text: "wrapping text"))
        var measurements = 0

        _ = cache.height(for: entry, width: 320) { measurements += 1; return 40 }
        _ = cache.height(for: entry, width: 300) { measurements += 1; return 60 }

        #expect(measurements == 2)
        #expect(cache.cachedHeight(for: entry.id, width: 320) == nil)
        #expect(cache.cachedHeight(for: entry.id, width: 300) == 60)
    }

    @Test func changedContentReconcilesFromANewHeight() {
        let cache = TranscriptRowHeightCache()
        let entry = AlfonChatEntry.sent(SentMessage(text: "growing"))
        _ = cache.height(for: entry, width: 320) { 40 }

        cache.invalidate(ids: [entry.id])
        let changed = cache.height(for: entry, width: 320) { 75 }

        #expect(changed == 75)
    }

    /// The descriptor keeps one stable row identity while its representation and
    /// exact pre-insertion height change from a label to an image tile.
    @Test func anArrivingThumbnailInvalidatesAndRelaysOutItsStableRow() throws {
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))
        var message = AgentTranscriptMessage(
            ordinal: 19, role: "user", messageID: "msg_19", text: "",
            blockSummaries: [], files: [AgentMessageFile(
                mime: "image/png", filename: "arrival.png", byteCount: png.count,
                partIndex: 1)], createdAtMs: 1_770_000_000_000)
        let before = AlfonChatEntry.turn(message)
        let width: CGFloat = 390
        let layout = TranscriptExactFlowLayout()
        layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: width, height: 700),
            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        collection.delegate = controller
        controller.install(on: collection)
        controller.update(
            entries: [before],
            version: ChatDrawVersion(number: 1000),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        let beforeSize = controller.collectionView(
            collection, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0))

        message.files[0].thumbnail = png
        let after = AlfonChatEntry.turn(message)
        #expect(after.id == before.id, "thumbnail arrival replaced the row identity")
        controller.update(
            entries: [after],
            version: ChatDrawVersion(number: 1001),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        let afterSize = controller.collectionView(
            collection, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0))
        let expectedAfter = TranscriptRowView.height(entry: after, width: width)

        #expect(beforeSize.height == TranscriptRowView.height(entry: before, width: width))
        #expect(afterSize.height == expectedAfter, "the layout retained the descriptor's old height")
        #expect(afterSize.height != beforeSize.height, "the arrival never changed row geometry")
    }

    @Test func aReinsertedTurnRemeasuresWhenItBecomesAWakeCard() throws {
        var message = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "returning-turn",
            text: String(repeating: "The harbour report is ready for the next shift. ", count: 8),
            blockSummaries: [])
        let original = AlfonChatEntry.turn(message)
        let layout = TranscriptExactFlowLayout()
        let list = TranscriptCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 700),
                                            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        list.delegate = controller
        controller.install(on: list)
        var revision = 0
        func draw(_ entries: [AlfonChatEntry]) {
            revision += 1
            controller.update(entries: entries, version: ChatDrawVersion(number: entries.count * 1_000 + revision),
                topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
            list.layoutIfNeeded()
        }
        let path = IndexPath(item: 0, section: 0)
        var measured: [String] = []
        controller.didMeasureToolTranscriptEntryForTesting = { measured.append($0) }

        draw([original])
        let bubbleHeight = try #require(list.layoutAttributesForItem(at: path)?.size.height)
        draw([])
        #expect(list.itemIndexPath?(original.id) == nil)
        measured.removeAll()
        draw([original])
        #expect(list.layoutAttributesForItem(at: path)?.size.height == bubbleHeight)
        #expect(measured.isEmpty, "reinserting the unchanged row must keep its measured height")

        draw([])
        #expect(list.itemIndexPath?(original.id) == nil)
        message.notice = TranscriptNoticeMark(sender: "prefrontal-core", deliveredAs: "idle_start")
        let wake = AlfonChatEntry.turn(message)
        #expect(wake.id == original.id)
        draw([wake])
        let wakeHeight = try #require(list.layoutAttributesForItem(at: path)?.size.height)
        let expected = TranscriptNoticeRowView.foldedHeight + 2 * TranscriptRowView.verticalPadding
        #expect(bubbleHeight > expected, "the fixture must distinguish the bubble and wake heights")
        #expect(wakeHeight == expected, "the wake card kept the old user bubble's height")
        #expect(measured == [wake.id])
    }

}

/// A width change re-measures by arithmetic over the rows' own measurements,
/// not by rebuilding a hosted hierarchy per loaded row.
///
/// The conversation below is deeply paged — more rows than any screen shows —
/// because the old cost grew with EVERYTHING loaded: a rotation after paging
/// deep rebuilt a hosting controller for each loaded row, synchronously on the
/// main thread. The ceiling is generous; the point is order of magnitude.
@MainActor
struct TranscriptWidthChangeTimingTests {

    /// Keeps the realised hierarchy alive while it is measured.
    private static var window: UIWindow?

    /// A long agent reply with prose and a code block: the expensive shape,
    /// because prose wraps. The ordinal rides inside the words so every row is
    /// a DISTINCT measurement — one shared text would answer from the prose
    /// cache after the first row and measure nothing.
    private func turn(_ ordinal: Int64) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: ordinal, role: "assistant",
            text: """
                Run \(ordinal): here is what the gate produced, step by step.

                ```
                cargo test -p alfonso          ok      41s
                ./scripts/mutation-check.sh    ok      128s
                ```

                Both gates are green, so the change is ready to land. \
                The numbers above are the ones that matter, and they \
                wrap differently at every width the device can take.
                """,
            blockSummaries: [], createdAtMs: 1_770_000_000_000 + ordinal)
    }

    @Test func awidthChangeOnADeeplyPagedConversationIsFast() throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first,
            "no window scene to attach a window to")
        let entries = (0..<600).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let version = ChatDrawVersion(number: entries.count * 1_000 + 1)

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        Self.window = window

        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        layout.estimatedItemSize = .zero
        let collectionView = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 844),
            collectionViewLayout: layout)
        host.view.addSubview(collectionView)

        let controller = TranscriptCollectionController()
        collectionView.delegate = controller
        controller.install(on: collectionView)
        collectionView.prepareHeightsForWidth = { [weak controller] width in
            controller?.prepareHeights(for: width)
        }

        // Load at the portrait width: every row measured once, as when the
        // conversation was paged deep.
        controller.update(
            entries: entries, version: version,
            topInset: 6, bottomInset: 80, scrollToNewestRequest: 0)
        collectionView.layoutIfNeeded()

        // The width change itself: every cached height is stale, so every row
        // is re-measured at the new width and the layout is rebuilt.
        let clock = ContinuousClock()
        let start = clock.now
        collectionView.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        collectionView.layoutIfNeeded()
        let elapsed = clock.now - start

        let milliseconds = Double(elapsed.components.seconds) * 1000
            + Double(elapsed.components.attoseconds) / 1e15
        // THE CEILING HAS TO STRADDLE EVERY MACHINE THAT RUNS THIS, NOT ONE.
        //
        // This measures wall-clock, so its verdict is a property of whatever
        // hardware runs it. The number therefore has to sit above the CURRENT
        // shape on the slowest machine that runs this suite, and below the
        // REPLACED shape on that same machine. Observed for the current shape:
        // ~700ms on an idle developer machine, ~1700ms on one running parallel
        // work, ~3250ms on a hosted CI runner. The hosted-SwiftUI shape it
        // replaced took ~2900ms on the idle developer machine, so roughly four
        // times that on the runner.
        //
        // 1500 was set from the idle number alone and failed on a loaded
        // machine; 2400 cleared that and failed on the CI runner — each time a
        // verdict about the CPU wearing a test's clothing. 6000 clears the
        // current shape on the runner and still fails a return to per-row
        // hosting there. It no longer discriminates on a fast developer
        // machine, where the replaced shape would pass under it: that is the
        // cost of one constant across machines whose speeds differ fourfold.
        //
        // What actually fences the regression is the structural pair above —
        // no UIHostingController, no UIHostingConfiguration — which is
        // deterministic and says nothing about the machine. This is the
        // performance backstop behind them, not the primary guard, and it is
        // deliberately loose because a flaky red here trains people to ignore
        // a suite that is otherwise worth believing.
        #expect(milliseconds < 6000, """
            a width change over \(entries.count) loaded rows took \
            \(Int(milliseconds))ms — a rotation after paging deep stalls the \
            main thread in proportion to everything loaded
            """)
    }
}

extension TranscriptExactHeightTests {
    @Test func changingContentChoicesKeepsAVisibleUserTurnInPlace() throws {
        // Every reply has thinking above it, so hiding that takes hundreds of
        // points out above the row being read. Without a kept row the reader
        // would land somewhere else entirely.
        let turns = (0..<30).map { index -> AgentTranscriptMessage in
            let isReader = index.isMultiple(of: 2)
            return AgentTranscriptMessage(
                ordinal: Int64(index),
                role: isReader ? "user" : "assistant",
                text: "Turn \(index) has enough words to occupy a stable readable row.",
                blockSummaries: [],
                reasoning: isReader ? [] : [String(repeating: "Reasoning that changes the height. ", count: 6)],
                createdAtMs: 1_770_000_000_000 + Int64(index))
        }
        let initialSelection = ChatTranscriptFixture.everything
        // Hide separate reasoning rows rather than changing the reader row used as the anchor.
        let filteredSelection = ChatTranscriptFixture.values(thinking: false, arrivals: false)
        let initialEntries = ChatRowRenderExportTestsHelpers.rows(of: turns, values: initialSelection)
        let filteredEntries = ChatRowRenderExportTestsHelpers.rows(of: turns, values: filteredSelection)
        try #require(filteredEntries.count < initialEntries.count)
        let width: CGFloat = 390
        let layout = TranscriptExactFlowLayout()
        layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: width, height: 280),
            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        collection.delegate = controller
        controller.install(on: collection)
        var version = ChatDrawVersion(number: turns.count * 1_000)
        controller.update(
            entries: initialEntries, version: version,
            topInset: 0,
            bottomInset: 0,
            scrollToNewestRequest: 0)
        collection.layoutIfNeeded()
        collection.sticksToBottom = false
        let desired = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 20, section: 0)))
        collection.contentOffset.y = desired.frame.minY - 40
        collection.layoutIfNeeded()

        let visibleRetained = collection.indexPathsForVisibleItems
            .filter { indexPath in
                guard initialEntries.indices.contains(indexPath.item),
                      case let .turn(message) = initialEntries[indexPath.item]
                else { return false }
                return message.isFromUser
            }
            .sorted { $0.item < $1.item }
        let anchorPath = try #require(visibleRetained.first)
        let anchorEntry = initialEntries[anchorPath.item]
        let before = try #require(layout.layoutAttributesForItem(at: anchorPath))
            .frame.minY - collection.contentOffset.y

        version.number += 1
        version.epoch += 1
        controller.update(
            entries: filteredEntries, version: version,
            topInset: 0,
            bottomInset: 0,
            scrollToNewestRequest: 0)
        collection.layoutIfNeeded()

        let newIndex = try #require(filteredEntries.firstIndex(where: { $0.id == anchorEntry.id }))
        let after = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: newIndex, section: 0)))
            .frame.minY - collection.contentOffset.y
        #expect(abs(after - before) <= 0.5, "content choices moved the visible user turn by \(after - before) points")
    }
}

/// A reply's words come in a row like any other, below everything that stood
/// before it.
@MainActor
struct TranscriptGrowingRowTests {
    private func turn(_ ordinal: Int64) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: ordinal,
            role: ordinal.isMultiple(of: 2) ? "user" : "assistant",
            text: "Committed message \(ordinal) has enough text to occupy a readable row.",
            blockSummaries: [],
            createdAtMs: 1_780_000_000_000 + ordinal)
    }

    private func installedCollection(
        width: CGFloat = 390,
        height: CGFloat = 300
    ) -> (TranscriptCollectionView, TranscriptExactFlowLayout, TranscriptCollectionController) {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: width, height: height),
            collectionViewLayout: layout)
        let controller = TranscriptCollectionController()
        collection.delegate = controller
        controller.install(on: collection)
        collection.prepareHeightsForWidth = { [weak controller] width in
            controller?.prepareHeights(for: width)
        }
        return (collection, layout, controller)
    }

    private func settle(_ collection: TranscriptCollectionView) async {
        for _ in 0..<3 { await Task.yield() }
        collection.setNeedsLayout()
        collection.layoutIfNeeded()
    }

    private func growing(_ text: String, id: String) -> AlfonChatEntry {
        .display(id, TranscriptInFlightDisplay(text: text, messageID: id))
    }

    @Test func wordsThatComeGrowOnlyTheirOwnRow() async throws {
        let entries = (0..<12).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        controller.update(
            entries: entries + [growing("The first words", id: "reply")], version: ChatDrawVersion(number: 1),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        await settle(collection)
        func frames() throws -> [CGRect] {
            try (0...entries.count).map { try #require(layout.layoutAttributesForItem(at: IndexPath(item: $0, section: 0))).frame }
        }
        let before = try frames()

        var made: [String] = []
        controller.didMakeCellForTesting = { made.append($0) }
        let longer = growing("The first words " + String(repeating: "keep arriving at the bottom. ", count: 20), id: "reply")
        #expect(controller.grow(longer, version: ChatDrawVersion(number: 2), topInset: 0, bottomInset: 0, scrollToNewestRequest: 0))
        await settle(collection)

        let after = try frames()
        #expect(after.dropLast() == before.dropLast(), "a growing reply moved a row above it")
        #expect(after[entries.count].minY == before[entries.count].minY)
        #expect(after[entries.count].height > before[entries.count].height)
        #expect(!made.contains("reply"), "the row keeps its cell from one word to the next")
        let cell = try #require(collection.cellForItem(at: IndexPath(item: entries.count, section: 0)))
        #expect(ChatScreenSupport.words(in: cell).contains { $0.hasSuffix("keep arriving at the bottom. ") })
        #expect(collection.isAtNewest, "a reader at the newest follows the words")
    }

    /// Keeping the distance from the bottom would move this message; keeping
    /// the message itself in its place doesn't.
    @Test func aFinishedReplyKeepsAVisibleMessageNotTheDistanceFromTheBottom() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let words = """
            The final answer wraps differently when its completed markdown is parsed.

            ```swift
            let place = "kept"
            ```

            \(String(repeating: "More prose arrives before the end. ", count: 12))
            """
        // The finished reply has words that the screen hadn't shown yet, as
        // for somebody whose phone was offline for its end. So the bottom moves.
        var finished = turn(40)
        finished.role = "assistant"
        finished.messageID = "msg-final"
        finished.text = words + "\n\n" + String(repeating: "A closing paragraph that nobody has seen. ", count: 6)
        let reply = AlfonChatEntry.turn(finished)
        let (collection, layout, controller) = installedCollection(height: 260)
        controller.update(
            entries: entries + [growing(words, id: reply.id)], version: ChatDrawVersion(number: 1),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        await settle(collection)

        collection.sticksToBottom = false
        let path = IndexPath(item: 20, section: 0)
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(at: path)).frame.minY - 37
        collection.layoutIfNeeded()
        func distances() throws -> (row: CGFloat, bottom: CGFloat) {
            (try #require(layout.layoutAttributesForItem(at: path)).frame.minY - collection.contentOffset.y,
             collection.newestOffsetY - collection.contentOffset.y)
        }
        let before = try distances()
        controller.update(
            entries: entries + [reply], version: ChatDrawVersion(number: 2),
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        await settle(collection)

        let after = try distances()
        #expect(abs(after.row - before.row) <= 0.5, "the visible message moved \(after.row - before.row)pt when the reply was finished")
        #expect(abs(after.bottom - before.bottom) > 1, "the fixture did not tell the two ways apart")
    }
}

/// When the list asks for an older page.
///
/// It asks when it is at its top over content it has not yet asked about. The
/// tests hold each request open until they release it, so a snapshot can be
/// applied while a request is still running, which is the overlap the list has
/// to survive. The conversations are short enough to fit on screen, so the
/// reader cannot scroll away from the top and back to ask again.
@MainActor
struct TranscriptOlderPageRequestTests {
    /// Stands in for the screen: counts requests and keeps each one running until
    /// the test releases it.
    @MainActor
    private final class HeldLoader {
        private(set) var started = 0
        private(set) var finished = 0
        private var held: [CheckedContinuation<Void, Never>] = []

        func load() async {
            started += 1
            await withCheckedContinuation { held.append($0) }
            finished += 1
        }

        var isHolding: Bool { !held.isEmpty }

        func releaseAll() {
            let releasing = held
            held.removeAll()
            releasing.forEach { $0.resume() }
        }
    }

    private func turn(_ ordinal: Int64) -> AlfonChatEntry {
        .turn(AgentTranscriptMessage(
            ordinal: ordinal, role: ordinal.isMultiple(of: 2) ? "user" : "assistant",
            text: "Turn \(ordinal) is one short line.",
            blockSummaries: [], createdAtMs: 1_770_000_000_000 + ordinal))
    }

    private func key(
        oldest: Int64, newest: Int64, revision: Int = 0
    ) -> ChatDrawVersion {
        ChatDrawVersion(number: (Int(newest - oldest + 1)) * 1_000 + revision)
    }

    private func entries(oldest: Int64, newest: Int64) -> [AlfonChatEntry] { (oldest...newest).map(turn) }

    private func installedList(
        loader: HeldLoader
    ) -> (TranscriptCollectionView, TranscriptCollectionController) {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 800),
            collectionViewLayout: layout)
        let installed = TranscriptCollectionController()
        collection.delegate = installed
        installed.install(on: collection)
        collection.prepareHeightsForWidth = { [weak installed] width in
            installed?.prepareHeights(for: width)
        }
        installed.onLoadOlder = { await loader.load() }
        return (collection, installed)
    }

    private func show(
        _ entries: [AlfonChatEntry], as version: ChatDrawVersion,
        on collection: TranscriptCollectionView, with list: TranscriptCollectionController
    ) async -> Bool {
        list.update(
            entries: entries, version: version,
            topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        // The list looks at its top only once the snapshot has finished applying,
        // which is when it allows older loading again.
        return await waitUntil { collection.allowsOlderLoading }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// Gives a finished request every chance to start another one, so a check
    /// that none started is not simply looking too early.
    private func drain() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The chat's newest messages land while an earlier request is still
    /// running. That request came back with nothing, so the messages that landed
    /// are what has to be asked about once it finishes.
    @Test func contentThatLandsAtTheTopDuringALoadIsAskedAboutAfterIt() async throws {
        let loader = HeldLoader()
        let (collection, list) = installedList(loader: loader)

        #expect(await show(entries(oldest: 9, newest: 9), as: key(oldest: 9, newest: 9),
                           on: collection, with: list))
        #expect(await waitUntil { loader.isHolding }, "the list never asked for older history")
        #expect(loader.started == 1)

        #expect(await show(entries(oldest: 7, newest: 9), as: key(oldest: 7, newest: 9),
                           on: collection, with: list))
        #expect(loader.started == 1, "a second request started while the first was running")

        loader.releaseAll()
        let askedAgain = await waitUntil { loader.started == 2 }
        #expect(askedAgain, """
            content that landed at the top while a request was running was never \
            asked about, so a conversation that fits on screen stops paging back
            """)
        loader.releaseAll()
    }

    /// Each block of older rows that lands on a list that still fits asks for
    /// the next one, also when it lands while the request is running.
    @Test func aShortListThatStillFitsAfterAPageAsksForTheNextOne() async throws {
        let loader = HeldLoader()
        let (collection, list) = installedList(loader: loader)

        #expect(await show(entries(oldest: 8, newest: 9), as: key(oldest: 8, newest: 9),
                           on: collection, with: list))
        #expect(await waitUntil { loader.isHolding }, "the list never asked for older history")

        for (page, oldest) in [Int64(6), 4].enumerated() {
            #expect(await show(entries(oldest: oldest, newest: 9),
                               as: key(oldest: oldest, newest: 9),
                               on: collection, with: list))
            loader.releaseAll()
            let askedForNext = await waitUntil { loader.started == page + 2 }
            #expect(askedForNext, """
                page \(page + 1) landed on a list that still fits, and the list never \
                asked for the page before it
                """)
        }
        loader.releaseAll()
    }

    /// A request that brings nothing back (there is nothing older, or the read
    /// failed) must not start the next one by itself. New content at the top
    /// earns exactly one more request.
    @Test func aRequestThatBringsNothingNewIsNotRepeated() async throws {
        let loader = HeldLoader()
        let (collection, list) = installedList(loader: loader)

        #expect(await show(entries(oldest: 8, newest: 9), as: key(oldest: 8, newest: 9),
                           on: collection, with: list))
        #expect(await waitUntil { loader.isHolding }, "the list never asked for older history")
        loader.releaseAll()
        #expect(await waitUntil { loader.finished == 1 })
        await drain()
        #expect(loader.started == 1, "a request that changed nothing asked again by itself")

        // A thumbnail arriving is new content, so it earns one more look.
        #expect(await show(entries(oldest: 8, newest: 9),
                           as: key(oldest: 8, newest: 9, revision: 1),
                           on: collection, with: list))
        #expect(await waitUntil { loader.started == 2 },
                "new content at the top was never asked about")
        loader.releaseAll()
        #expect(await waitUntil { loader.finished == 2 })
        await drain()
        #expect(loader.started == 2, "one content change asked more than once")
    }
}

@MainActor
struct ConversationHarnessRoutingTests {
    private func source(_ path: String) throws -> String {
        try String(contentsOf: TestFolders.repository
            .appendingPathComponent(path), encoding: .utf8)
    }

    @Test func productionChatRoutesUseTheAgentHarness() throws {
        let shell = try source("Alfonso/Home/HomeShellLiveHost.swift")
        #expect(shell.contains("final class HomeShellLiveCoordinator"), "the scan didn't reach the home screen")
        #expect(shell.contains("harness: residence.harness"))
        #expect(!shell.contains("harness: ConversationHarness.chat"))
    }
}

/// Older messages of a long chat, on the screen.
@MainActor
@Suite(.serialized)
struct OlderMessagesScreenTests {
    /// The row that promises older messages stands only above a chat that has
    /// some, and goes when its first message is there.
    @Test func theLoadingRowStandsOnlyWhereMessagesAreMissing() async throws {
        for count in [3, 300] {
            let screen = try ChatScreenSupport.makeScreen(client: ChatListComputer(lines: count))
            defer { screen.window.isHidden = true }
            let chat = screen.controller
            var promisedInVain = 0
            chat.onTranscriptRedrawForTesting = {
                if chat.drawnRows.contains(.loadingOlder), !chat.list.drawing.awaitsOlder { promisedInVain += 1 }
            }
            try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).contains("line \(count)") })
            for _ in 0..<80 where chat.drawnRows.first?.id != "s:m1" {
                try ChatScreenSupport.drag(screen, by: -700)
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(await ChatScreenSupport.eventually { chat.drawnRows.first?.id == "s:m1" })
            #expect(!chat.drawnRows.contains(.loadingOlder))
            #expect(promisedInVain == 0)
        }
    }

    /// The recording has three steps: the computer is still taking in older messages, a message arrives meanwhile, and the last older one is in.
    @Test func theLoadingRowStandsWhileTheComputerTakesInOlderMessages() async throws {
        let file = SignedSample.fixtures.appendingPathComponent("chat-list-import-v1/intake.json")
        let recorded = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [[String: Any]]])
        func entries(_ step: String) throws -> [ChatListSample] {
            try #require(recorded[step]).flatMap { ($0["entries"] as? [[String: Any]] ?? []).map(ChatListSample.init) }
        }
        let computer = ChatListComputer(try entries("opened"))
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller
        #expect(await ChatScreenSupport.eventually { chat.drawnRows.first == .loadingOlder && chat.drawnRows.count > 1 })
        for entry in try entries("waiting") { computer.put(entry) }
        #expect(await ChatScreenSupport.eventually { chat.list.drawing.entries.last?.message.text == "Please go on." })
        #expect(chat.drawnRows.first == .loadingOlder)
        for entry in try entries("finished") { computer.put(entry) }
        #expect(await ChatScreenSupport.eventually { !chat.drawnRows.contains(.loadingOlder) })
        #expect(await ChatScreenSupport.eventually { chat.list.drawing.entries.suffix(2).map(\.message.text) == ["Line 4", "Please go on."] })
    }

    /// Somebody has undone an update on the computer, and only the newer version can read what it had written.
    @Test(arguments: [("tail", OlderMessagesMissing.needsUpdate), ("unknown", .other)])
    func theFirstLineSaysWhyOlderMessagesCantBeRead(_ recording: String, _ why: OlderMessagesMissing) async throws {
        func entries(_ name: String) throws -> [ChatListSample] {
            let file = SignedSample.fixtures.appendingPathComponent("chat-list-rollback-v1/\(name).json")
            let page = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            return try #require(page["entries"] as? [[String: Any]]).map(ChatListSample.init)
        }
        let computer = ChatListComputer(try entries(recording))
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        let chat = screen.controller, expected = why.sentence(computerName: chat.computerName)
        #expect(await ChatScreenSupport.eventually { chat.drawnRows.first == .olderMissing(expected) && chat.drawnRows.count > 1 },
                "\(String(describing: chat.drawnRows.first))")
        #expect(!chat.drawnRows.contains(.loadingOlder))
        screen.window.layoutIfNeeded()
        #expect(UIKitComparison.truncations(in: screen.window).isEmpty)
        // The chat's own entry stops saying it as soon as the messages can be read again.
        for entry in try entries("reopened") where entry.raw["kind"] as? String == "chat" { computer.put(entry) }
        #expect(await ChatScreenSupport.eventually { !chat.drawnRows.contains(.olderMissing(expected)) })
    }

    @Test func aChatOfWhichNothingCanBeReadNamesTheComputerToUpdate() throws {
        let file = SignedSample.fixtures.appendingPathComponent("chat-list-rollback-v1/unavailable.json")
        let error = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let detail = try #require(error?["detail"] as? [String: Any])
        let problem = ChatLoadProblem(named: detail.compactMapValues { $0 as? String })
        #expect(problem?.sentence(computerName: "Studio") == "This chat needs a newer version of CortexKit. Update it on Studio to read it.")
        #expect(OlderMessagesMissing.needsUpdate.sentence(computerName: "Studio")
            == "Older messages need a newer version of CortexKit. Update it on Studio to read them.")
        #expect(OlderMessagesMissing.other.sentence(computerName: "Studio") == "Older messages can't be shown right now.")
    }
}

/// While a chat on the screen may be out of date, its title says that it is
/// being checked, but only when that takes longer than usual.
@MainActor
@Suite(.serialized)
struct ConversationFreshnessReadTests {
    /// A computer that takes its time: nothing is answered while it is held.
    private final class SlowComputer: ManagementClient {
        let chat: ChatListComputer
        private let isHeld = Synchronization.Mutex(false)

        init(_ chat: ChatListComputer) { self.chat = chat }

        func hold(_ held: Bool) { isHeld.withLock { $0 = held } }

        private func wait() async throws {
            while isHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        }

        func isOperationAvailable(_ method: String) async -> Bool { true }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await wait()
            return try await chat.call(method: method, params: params)
        }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            try await wait()
            return try await chat.watch(method: method, params: params)
        }
    }

    private static let conversation: [ChatListSample] = [.passage("The newest stored message", message: 1), .chat(isWorking: false)]

    private func texts(_ screen: ChatScreenSupport.Screen) -> String {
        ChatScreenSupport.rowTexts(in: screen.window).joined(separator: "\n")
    }

    private func isChecking(_ screen: ChatScreenSupport.Screen) -> Bool {
        screen.controller.freshness.isCheckingConversationFreshness
    }

    /// A chat that opens from the phone's copy shows messages that may be old.
    @Test func aSlowOpeningSaysThatTheKeptCopyIsBeingChecked() async throws {
        let copies = ChatListCopies.scratch
        let session = UUID().uuidString
        let computer = SlowComputer(ChatListComputer(Self.conversation))
        let first = try ChatScreenSupport.makeScreen(client: computer, session: session, copies: copies)
        try #require(await ChatScreenSupport.eventually { texts(first).contains("The newest stored message") })
        try #require(await ChatScreenSupport.leave(first, copies: copies))
        computer.chat.put(.passage("What came since", message: 2))

        computer.hold(true)
        let second = try ChatScreenSupport.makeScreen(client: computer, session: session, copies: copies)
        defer { second.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { texts(second).contains("The newest stored message") })
        #expect(await ChatScreenSupport.eventually(seconds: 5) { isChecking(second) },
                "nothing says that the kept messages are being checked")
        computer.hold(false)
        #expect(await ChatScreenSupport.eventually { texts(second).contains("What came since") && !isChecking(second) })
    }

    @Test func aSlowCheckAfterTheAppComesBackIsShownAndEnds() async throws {
        let computer = SlowComputer(ChatListComputer(Self.conversation))
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { texts(screen).contains("The newest stored message") })
        #expect(!isChecking(screen))
        computer.hold(true)
        computer.chat.put(.passage("What came since", message: 2))
        screen.controller.reopenList()
        #expect(!isChecking(screen), "a check gets the usual time before anything is said about it")
        try #require(await ChatScreenSupport.eventually { isChecking(screen) })
        computer.hold(false)
        #expect(await ChatScreenSupport.eventually { !isChecking(screen) && texts(screen).contains("What came since") })
    }

    /// The banner says why the chat can't be checked, so the title doesn't
    /// say at the same time that it is being checked.
    @Test func aFailedCheckEndsWhenTheBannerSaysWhy() async throws {
        let computer = ChatListComputer(Self.conversation)
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { texts(screen).contains("The newest stored message") })
        computer.refuse("unknown_session")
        screen.controller.reopenList()
        try #require(await ChatScreenSupport.eventually { screen.controller.readProblem != nil })
        try await Task.sleep(for: AlfonChatViewController.freshnessRevealDelay * 2)
        #expect(await ChatScreenSupport.eventually(seconds: 5) { !isChecking(screen) },
                "the title still says that the messages are being checked")
    }

    /// Rows of the phone's copy without a word about the computer would read
    /// as a Fonso that never replied.
    @Test func aKeptChatThatCannotBeReadSaysWhereItsMessagesComeFrom() async throws {
        let copies = ChatListCopies.scratch
        let session = UUID().uuidString
        let first = try ChatScreenSupport.makeScreen(client: ChatListComputer(Self.conversation), session: session, copies: copies)
        try #require(await ChatScreenSupport.eventually { texts(first).contains("The newest stored message") })
        try #require(await ChatScreenSupport.leave(first, copies: copies))
        let silent = ChatListComputer(Self.conversation)
        silent.refuse("runner_unavailable")
        let second = try ChatScreenSupport.makeScreen(client: silent, session: session, copies: copies)
        defer { second.window.isHidden = true }
        #expect(await ChatScreenSupport.eventually {
            texts(second).contains("The newest stored message")
                // The banner begins with its symbol.
                && ChatScreenSupport.words(in: second.window).contains { $0.hasSuffix(AlfonChatViewController.keptCopyNotice) }
        }, "\(ChatScreenSupport.words(in: second.window).prefix(8))")
    }
}
