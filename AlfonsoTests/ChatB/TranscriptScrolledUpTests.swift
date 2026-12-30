import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A reader scrolled up in a conversation keeps their place while the agent
/// works: new messages arrive at the end, a reply grows below them, is
/// withdrawn and comes back, and is finished. The row the reader is looking at
/// must not move on screen at any of those steps.
@MainActor
struct TranscriptScrolledUpTests {
    /// UIKit's `setContentOffset(_:animated:)` stops a running deceleration;
    /// assigning `contentOffset` lets it carry on from the new offset (seen on
    /// an iOS 26.5 simulator with a real fling). The list puts the reader's row
    /// back while they fling, so it must assign. A test can't start a fling, so
    /// this reads the code.
    @Test func keptRowIsPutBackWithoutStoppingAFling() throws {
        let source = try AlfonChatSource.read()
        let start = try #require(source.range(of: "private func setVerticalOffset(_ y: CGFloat) {"))
        let body = try #require(source[start.upperBound...].range(of: "\n    }").map {
            source[start.upperBound..<$0.lowerBound]
        })
        #expect(body.contains("contentOffset = CGPoint("))
        #expect(!body.contains("setContentOffset("))
    }

    /// A tall growing reply, several screens of the short test viewport.
    private static let stream = String(
        repeating: "A growing reply that fills its row well past one screen. ", count: 40)

    private func turn(_ ordinal: Int64) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: ordinal,
            role: ordinal.isMultiple(of: 2) ? "user" : "assistant",
            text: "Committed message \(ordinal) has enough text to occupy a readable row.",
            blockSummaries: [],
            createdAtMs: 1_780_000_000_000 + ordinal)
    }

    /// The row a reply grows in, which is the one it has when it is finished.
    private func growing(_ text: String) -> AlfonChatEntry {
        let id = AlfonChatEntry.turn(turn(41)).id
        return .display(id, TranscriptInFlightDisplay(text: text, messageID: id))
    }

    private func installedCollection(
        width: CGFloat = 390, height: CGFloat = 260
    ) -> (TranscriptCollectionView, TranscriptExactFlowLayout, TranscriptCollectionController) {
        let layout = TranscriptExactFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        layout.estimatedItemSize = .zero
        let collection = TranscriptCollectionView(
            frame: CGRect(x: 0, y: 0, width: width, height: height), collectionViewLayout: layout)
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

    private func show(
        _ entries: [AlfonChatEntry], revision: Int, growing text: String?,
        on controller: TranscriptCollectionController, _ collection: TranscriptCollectionView
    ) async {
        let version = ChatDrawVersion(number: (entries.count * 1_000 + revision) * 10_000 + (text?.count ?? 0))
        let row = text.map(growing)
        // As the screen does: when only the growing reply's text changed, its
        // row alone is drawn again.
        let grew = row.map {
            controller.grow($0, version: version, topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        } ?? false
        if !grew {
            controller.update(
                entries: entries + (row.map { [$0] } ?? []), version: version,
                topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
        }
        await settle(collection)
    }

    /// Where row `index` sits on screen: its top edge's distance from the top
    /// of the visible area.
    private func onScreen(
        _ index: Int, _ layout: TranscriptExactFlowLayout, _ collection: TranscriptCollectionView
    ) throws -> CGFloat {
        let attributes = try #require(layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
        return attributes.frame.minY - collection.contentOffset.y
    }

    private func moveLine(_ sample: String) throws -> SummarizerProgress? {
        HarnessMoveWords.chatLine(try HarnessMoveSamples.record(sample), name: "Lark",
                                  now: Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test(arguments: ["status-hold-waiting", "status-wrap-up-waiting", "status-stuck-timed-out",
                      "status-done", "status-aborted-cancelled"])
    func harnessMoveUsesItsOwnExactFooterHeight(_ sample: String) async throws {
        let progress = try moveLine(sample)
        let (collection, layout, controller) = installedCollection(width: 320)
        await show([.turn(turn(1))], revision: 1, growing: nil, on: controller, collection)
        controller.setSummarizerLine(progress)
        await settle(collection)
        let path = IndexPath(item: 0, section: 0)
        let footer = layout.layoutAttributesForSupplementaryView(ofKind: TranscriptCollectionController.footerViewKind, at: path)
        if ["status-done", "status-aborted-cancelled"].contains(sample) {
            #expect(footer == nil)
        } else {
            let progress = try #require(progress)
            let footer = try #require(footer)
            let labelWidth = collection.bounds.width - 54
            let label = UILabel()
            label.font = .systemFont(ofSize: 12)
            label.numberOfLines = 0
            label.text = progress.title
            let textHeight = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height
            #expect(abs(footer.frame.height - (textHeight + 8)) <= 1)
            if sample == "status-wrap-up-waiting" { #expect(footer.frame.height > 8 + label.font.lineHeight * 1.5) }
        }
    }

    /// What waits for the person's word stands below the chat's last row.
    @Test(arguments: [true, false])
    func waitingRequestsKeepTheReaderInPlace(followsNewest: Bool) async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) } + [growing("I’ll compare the results.")]
        let (collection, layout, controller) = installedCollection(width: 320, height: 480)
        let row = AwaitedApprovals.Row(job: .init(module: "colliculus", key: "picture"), agentId: "artist",
            chat: .init(harness: "pi", session: "main"), from: .init(kind: "head", taskId: nil, workItemId: nil),
            openedAtMs: 1_700_000_000_000, cardId: "el_1")
        let approval = ChatApproval(computerID: "studio", row: row, round: 0, kind: "image", output: "an image", name: "CMO")
        var current = ChatDrawVersion(number: 1)
        let path = IndexPath(item: 0, section: 0)
        let kind = TranscriptCollectionController.footerViewKind
        func footer() async -> CGRect? {
            controller.update(entries: entries, version: current, topInset: 0, bottomInset: 0, scrollToNewestRequest: 0)
            await settle(collection)
            return layout.layoutAttributesForSupplementaryView(ofKind: kind, at: path)?.frame
        }
        #expect((await footer())?.height ?? 0 == 0)
        if !followsNewest {
            collection.sticksToBottom = false
            collection.contentOffset.y = try #require(layout.layoutAttributesForItem(at: .init(item: 14, section: 0))).frame.minY
        }
        let original = try onScreen(14, layout, collection)
        let section = ChatApprovalSection(rows: [approval], activity: "Working")
        current.approvals = section
        let shown = try #require(await footer())
        let measured = ChatApprovalSectionView.Layout(section, width: 320,
            category: collection.traitCollection.preferredContentSizeCategory)
        #expect(abs(shown.height - measured.height) < 1)
        let words = try #require(layout.layoutAttributesForItem(at: IndexPath(item: entries.count - 1, section: 0))).frame
        #expect(abs(shown.minY - words.maxY) < 1)
        if followsNewest {
            #expect(abs(collection.contentOffset.y - collection.newestOffsetY) < 1)
            let footer = try #require(collection.supplementaryView(forElementKind: kind, at: path))
            let links = try #require(footer.subviews.compactMap { $0 as? ChatApprovalSectionView }.first)
            #expect(abs(links.frame.minY) < 1 && abs(links.frame.maxY - shown.height) < 1)
        } else {
            #expect(abs(try onScreen(14, layout, collection) - original) < 1)
        }
        current.approvals = nil
        #expect((await footer())?.height ?? 0 == 0)
        if followsNewest { #expect(abs(collection.contentOffset.y - collection.newestOffsetY) < 1) }
        else { #expect(abs(try onScreen(14, layout, collection) - original) < 1) }
    }

    /// The line about a move of the chat stands below a reply that grows, and
    /// below the finished one, and moves neither.
    @Test(arguments: [true, false])
    func harnessMoveChangesRespectTheReadersPlace(followsNewest: Bool) async throws {
        var entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection(width: 320)
        let running = try #require(try moveLine("status-hold-waiting"))
        let waiting = try #require(try moveLine("status-wrap-up-waiting"))
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        if !followsNewest {
            collection.sticksToBottom = false
            collection.contentOffset.y = try #require(layout.layoutAttributesForItem(at: IndexPath(item: 39, section: 0))).frame.minY - 20
            collection.layoutIfNeeded()
        }
        let savedPosition = try onScreen(39, layout, collection)
        func reply() throws -> CGRect { try #require(layout.layoutAttributesForItem(at: IndexPath(item: 40, section: 0))).frame }
        func footer() -> CGRect? {
            layout.layoutAttributesForSupplementaryView(
                ofKind: TranscriptCollectionController.footerViewKind, at: IndexPath(item: 0, section: 0))?.frame
        }
        func lineHeight(_ progress: SummarizerProgress) -> CGFloat {
            SummarizerProgressView.Layout(progress, style: .chat, width: collection.bounds.width).height
        }
        let growing = try reply()
        let moveUpdates: [SummarizerProgress?] = [running, waiting, nil, running]
        for progress in moveUpdates {
            controller.setSummarizerLine(progress)
            await settle(collection)
            #expect(try reply() == growing)
            #expect(abs((footer()?.height ?? 0) - (progress.map(lineHeight) ?? 0)) <= 0.5)
            if progress != nil { #expect(abs(try #require(footer()).minY - growing.maxY) <= 0.5) }
            if followsNewest {
                #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5)
            } else {
                #expect(abs(try onScreen(39, layout, collection) - savedPosition) <= 0.5)
            }
        }

        var saved = turn(41)
        saved.text = "A short final reply."
        entries.append(.turn(saved))
        await show(entries, revision: 1, growing: nil, on: controller, collection)
        let landed = try reply()
        let line = try #require(footer())
        #expect(abs(landed.minY - growing.minY) <= 0.5 && landed.height < growing.height)
        #expect(abs(line.minY - landed.maxY) <= 0.5)
        #expect(abs(line.height - lineHeight(running)) <= 0.5)
        if followsNewest {
            #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5)
        } else {
            #expect(abs(try onScreen(39, layout, collection) - savedPosition) <= 0.5)
            #expect(!collection.sticksToBottom)
        }
    }

    /// Several screens up, the reader's row stays put through every step of
    /// a reply: a new message at the end, a reply that grows below it, is
    /// withdrawn, comes back and is finished.
    @Test func aReaderFarUpStaysPutThroughAReply() async throws {
        var entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: nil, on: controller, collection)

        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 10, section: 0))).frame.minY - 30
        collection.layoutIfNeeded()
        let start = try onScreen(10, layout, collection)
        var steps: [(String, CGFloat)] = []

        entries.append(.turn(turn(40)))
        await show(entries, revision: 1, growing: nil, on: controller, collection)
        steps.append(("a message arrives", try onScreen(10, layout, collection)))
        await show(entries, revision: 1, growing: Self.stream, on: controller, collection)
        steps.append(("a reply begins", try onScreen(10, layout, collection)))
        await show(entries, revision: 1, growing: nil, on: controller, collection)
        steps.append(("the reply is withdrawn", try onScreen(10, layout, collection)))
        await show(entries, revision: 1, growing: Self.stream, on: controller, collection)
        steps.append(("the reply comes back", try onScreen(10, layout, collection)))
        var saved = turn(41)
        saved.text = Self.stream
        entries.append(.turn(saved))
        await show(entries, revision: 2, growing: nil, on: controller, collection)
        steps.append(("the reply is finished", try onScreen(10, layout, collection)))

        for (step, position) in steps {
            #expect(abs(position - start) <= 0.5, "the reader's row moved \(position - start)pt when \(step)")
        }
    }

    /// Just above a growing reply, the reader's row stays put when the reply
    /// is withdrawn and tried again.
    @Test func aReaderJustAboveAGrowingReplyStaysPutWhenItGoesAndReturns() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)

        // The row above the reply near the top of the screen, with the reply
        // running off the bottom.
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 37, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        let start = try onScreen(37, layout, collection)
        #expect(!collection.isAtNewest, "the fixture didn't scroll the reader up")

        await show(entries, revision: 0, growing: nil, on: controller, collection)
        let cleared = try onScreen(37, layout, collection)
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        let returned = try onScreen(37, layout, collection)

        #expect(abs(cleared - start) <= 0.5, "the reader's row moved \(cleared - start)pt when the reply went")
        #expect(abs(returned - start) <= 0.5, "the reader's row moved \(returned - start)pt when the reply came back")
        #expect(!collection.sticksToBottom, "the view was pinned to the bottom while the reader was scrolled up")
    }

    /// A reply that is tried again starts short. Just above it, the reader's
    /// row stays put, and the view isn't pinned to the bottom as it grows.
    @Test func aReaderStaysPutWhenAReplyStartsAgain() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        collection.sticksToBottom = false
        // The row above the reply near the top: the new start leaves the
        // content shorter than the screen's bottom.
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 39, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        let start = try onScreen(39, layout, collection)

        var steps: [(String, CGFloat)] = []
        var prose = "The reply starts."
        for step in 0..<4 {
            await show(entries, revision: 0, growing: prose, on: controller, collection)
            steps.append(("step \(step)", try onScreen(39, layout, collection)))
            prose += " More of the reply arrives."
        }
        for (step, position) in steps {
            #expect(abs(position - start) <= 0.5, "the reader's row moved \(position - start)pt at \(step)")
        }
        #expect(!collection.sticksToBottom)
    }

    /// The finished reply can be shorter than what stood there. Just above it,
    /// the reader's row stays put when it comes.
    @Test func aReaderJustAboveAGrowingReplyStaysPutWhenItEndsShorter() async throws {
        var entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 39, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        let start = try onScreen(39, layout, collection)

        var saved = turn(41)
        saved.text = "A short final reply."
        entries.append(.turn(saved))
        await show(entries, revision: 1, growing: nil, on: controller, collection)

        let after = try onScreen(39, layout, collection)
        #expect(abs(after - start) <= 0.5,
                "the reader's row moved \(after - start)pt when the reply ended shorter")
        #expect(!collection.sticksToBottom, "the view was pinned to the bottom while the reader was scrolled up")
    }

    /// Far up, the reader's row stays put when a row appears above it and then
    /// goes again. A boundary line high in a chat can do that from one read to
    /// the next, and UIKit moves the offset itself while it applies such a
    /// snapshot.
    @Test func aReaderFarUpStaysPutWhenARowAboveAppearsAndGoes() async throws {
        let base = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(base, revision: 0, growing: nil, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 20, section: 0))).frame.minY - 30
        collection.layoutIfNeeded()
        let reader = base[20].id
        func position(in entries: [AlfonChatEntry]) throws -> CGFloat {
            let index = try #require(entries.firstIndex { $0.id == reader })
            return try onScreen(index, layout, collection)
        }
        let start = try position(in: base)

        var withRow = base
        var extra = turn(1_000)
        extra.text = "A row that appears above the reader and goes again."
        withRow.insert(.turn(extra), at: 5)
        await show(withRow, revision: 1, growing: nil, on: controller, collection)
        let afterInsert = try position(in: withRow)
        await show(base, revision: 2, growing: nil, on: controller, collection)
        let afterRemove = try position(in: base)

        #expect(abs(afterInsert - start) <= 0.5,
                "the reader's row moved \(afterInsert - start)pt when a row appeared above it")
        #expect(abs(afterRemove - start) <= 0.5,
                "the reader's row moved \(afterRemove - start)pt when that row went again")
        #expect(!collection.sticksToBottom)
    }

    /// The same when the list changes width, as an iPad's split view or a
    /// turn makes: every row above the reader wraps again.
    @Test func aReaderFarUpStaysPutWhenTheWidthChanges() async throws {
        let base = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(base, revision: 0, growing: nil, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 20, section: 0))).frame.minY - 30
        collection.layoutIfNeeded()
        let start = try onScreen(20, layout, collection)

        collection.frame.size.width = 250
        collection.layoutIfNeeded()
        let narrowed = try onScreen(20, layout, collection)
        collection.frame.size.width = 390
        collection.layoutIfNeeded()
        let widened = try onScreen(20, layout, collection)
        // Kept for the width change only: the reader's next scroll moves it.
        collection.contentOffset.y += 40
        collection.layoutIfNeeded()
        let scrolled = try onScreen(20, layout, collection)

        #expect(abs(narrowed - start) <= 0.5, "the reader's row moved \(narrowed - start)pt when the list narrowed")
        #expect(abs(widened - start) <= 0.5, "the reader's row moved \(widened - start)pt when the list widened")
        #expect(abs(scrolled - (start - 40)) <= 0.5, "the reader's scroll was held: the row moved \(scrolled - start)pt")
        #expect(!collection.sticksToBottom)
    }

    /// The same when a row above the reader is measured again because it
    /// gained words.
    @Test func aReaderFarUpStaysPutWhenARowAboveGrows() async throws {
        let base = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(base, revision: 0, growing: nil, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 20, section: 0))).frame.minY - 30
        collection.layoutIfNeeded()
        let start = try onScreen(20, layout, collection)

        var grown = base
        var longer = turn(5)
        longer.text = String(repeating: "This row above the reader gains words. ", count: 12)
        grown[5] = .turn(longer)
        await show(grown, revision: 1, growing: nil, on: controller, collection)
        let after = try onScreen(20, layout, collection)

        #expect(abs(after - start) <= 0.5, "the reader's row moved \(after - start)pt when a row above it grew")
    }

    @Test func heldReceiptChangesAreMeasuredWithoutMovingTheReader() async throws {
        var entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let record = SentMessage(text: "Check the release notes")
        entries[5] = .sent(record)
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: nil, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 20, section: 0))).frame.minY - 30
        collection.layoutIfNeeded()
        let start = try onScreen(20, layout, collection)
        let sentHeight = try #require(layout.layoutAttributesForItem(at: IndexPath(item: 5, section: 0))).frame.height
        entries[5] = .heldSend(record, .init(.init(title: "Didn't reach Ada", buttons: [.init(command: .sendAgain, title: "Send again")], isStopped: true)))
        await show(entries, revision: 1, growing: nil, on: controller, collection)
        let unsentHeight = try #require(layout.layoutAttributesForItem(at: IndexPath(item: 5, section: 0))).frame.height
        #expect(unsentHeight > sentHeight)
        #expect(unsentHeight == TranscriptRowView.height(entry: entries[5], width: collection.bounds.width))
        #expect(abs(try onScreen(20, layout, collection) - start) <= 0.5)
        entries[5] = .turn(AgentTranscriptMessage(ordinal: 5, role: "user", clientMessageID: record.id,
            text: record.text, blockSummaries: [], createdAtMs: 1_780_000_000_005))
        await show(entries, revision: 2, growing: nil, on: controller, collection)
        #expect(abs(try onScreen(20, layout, collection) - start) <= 0.5)
    }

    /// Space held below a shortened end goes when the reader asks for the
    /// newest: the view lands at the content's real end, not in blank space.
    @Test func jumpingToTheNewestReleasesTheHeldSpace() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 39, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        await show(entries, revision: 0, growing: "The reply starts.", on: controller, collection)
        let heldNewest = collection.newestOffsetY

        controller.requestScrollToNewest()
        await settle(collection)

        #expect(layout.minimumContentHeight == 0, "the held space outlived the jump to the newest")
        #expect(collection.newestOffsetY < heldNewest - 1, "the fixture held no space below the end")
        #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5,
                "the jump didn't land at the content's real end")
    }

    /// Positioning at the newest aims at the content's real end at once. Aimed
    /// at the held blank space instead, an animated jump would land there and
    /// then move a second time to the real end.
    @Test func positioningAtTheNewestTargetsTheRealEnd() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 39, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        await show(entries, revision: 0, growing: "The reply starts.", on: controller, collection)
        #expect(layout.minimumContentHeight > 0, "the fixture held no space below the end")

        // Called directly, without first setting the view to follow, and read
        // before any later layout pass could correct the offset.
        collection.positionAtNewest()
        #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5,
                "the jump aimed at the held space, not the content's real end")
    }

    /// A reader following the newest holds no space: when a reply starts
    /// again, the view follows the content's real end.
    @Test func aReaderAtTheBottomFollowsTheRealEnd() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        #expect(collection.sticksToBottom && collection.isAtNewest, "the fixture didn't start at the newest")
        await show(entries, revision: 0, growing: "The reply starts.", on: controller, collection)
        #expect(layout.minimumContentHeight == 0, "space was held below the end while following the newest")
        #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5)
    }

    /// The same when the reader scrolls back to the bottom themselves: letting
    /// go there follows the newest again, at the content's real end.
    @Test func scrollingBackToTheBottomReleasesTheHeldSpace() async throws {
        let entries = (0..<40).map { AlfonChatEntry.turn(turn(Int64($0))) }
        let (collection, layout, controller) = installedCollection()
        await show(entries, revision: 0, growing: Self.stream, on: controller, collection)
        collection.sticksToBottom = false
        collection.contentOffset.y = try #require(layout.layoutAttributesForItem(
            at: IndexPath(item: 39, section: 0))).frame.minY - 20
        collection.layoutIfNeeded()
        await show(entries, revision: 0, growing: "The reply starts.", on: controller, collection)
        #expect(layout.minimumContentHeight > 0, "the fixture held no space below the end")

        // The reader is at the bottom of the held space when they let go.
        controller.scrollViewDidEndDragging(collection, willDecelerate: false)
        await settle(collection)

        #expect(collection.sticksToBottom)
        #expect(layout.minimumContentHeight == 0, "the held space outlived the reader's return to the bottom")
        #expect(abs(collection.contentOffset.y - collection.newestOffsetY) <= 0.5)
    }
}
