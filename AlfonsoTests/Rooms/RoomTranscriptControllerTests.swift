import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct RoomTranscriptControllerTests: AsyncPredicateTestWaits {
    @Test func preparedFramesWaitForTheirCollectionSnapshot() throws {
        let layout = RoomRowsLayout()
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 600)
        let view = UICollectionView(frame: bounds, collectionViewLayout: layout)
        let cells = UICollectionView.CellRegistration<UICollectionViewCell, Int> { _, _, _ in }
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: view) { view, path, item in
            view.dequeueConfiguredReusableCell(using: cells, for: path, item: item)
        }
        func apply(_ count: Int) {
            var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
            snapshot.appendSections([0])
            snapshot.appendItems(Array(0..<count))
            source.apply(snapshot, animatingDifferences: false)
            view.layoutIfNeeded()
        }
        func check(_ heights: [CGFloat]) throws {
            let attributes = try #require(layout.layoutAttributesForElements(in: bounds))
            #expect(attributes.map(\.indexPath.item) == Array(heights.indices))
            #expect(attributes.map(\.frame.height) == heights)
            #expect(layout.collectionViewContentSize.height == heights.reduce(0, +))
            #expect(layout.layoutAttributesForItem(at: IndexPath(item: heights.count, section: 0)) == nil)
        }

        apply(0)
        var current: [CGFloat] = []
        for next: [CGFloat] in [[44, 72], [52, 72, 90], [68], []] {
            layout.install(next, width: bounds.width, restingSpace: 0, bottomPadding: 0)
            // A diff can ask for the outgoing layout before publishing its new count.
            view.layoutIfNeeded()
            try check(current)
            apply(next.count)
            try check(next)
            current = next
        }
    }

    @Test(arguments: [CGFloat(320), 402])
    func everyRowFitsItsPreparedHeight(_ width: CGFloat) async throws {
        let model = RoomsViewModel(client: TranscriptRoomSample(postCount: 10))
        await model.openRoom(TranscriptRoomSample.room)
        let source = RoomRowSource(model: model, roomID: TranscriptRoomSample.room, opensAsks: true)
        var rows = source.rows(window: RoomRenderWindow().resolved(for: model.events), unfolded: [10])
        rows.append(.init(id: .olderMarker, content: .olderMarker))
        rows.append(.init(id: .earlier, content: .earlier(loading: false)))
        rows.append(.init(id: .earlier, content: .earlier(loading: true)))
        #expect(rows.contains { if case .signal = $0.id { true } else { false } })
        #expect(rows.contains { if case .system = $0.id { true } else { false } })
        let traits = UITraitCollection(userInterfaceStyle: .light)
        for row in rows {
            let prepared = PreparedRoomRow.prepare([row], width: width, category: .large, retaining: [:])[0]
            let view = RoomRowView.make(prepared.drawing, traits: traits, perform: { _ in })
            view.layoutIfNeeded()
            let measured = PreparedRoomRow.height(for: row, width: width)
            #expect(view.bounds.height == measured, "\(row.id) at \(width) pt")
            #expect(measured > 0)
            for text in descendants(of: view, including: SelectableMarkdownTextView.self) where text.bounds.width > 0 {
                let fitted = text.sizeThatFits(CGSize(width: text.bounds.width, height: .greatestFiniteMagnitude))
                #expect(fitted.height <= text.bounds.height + 1, "\(row.id) clipped \(text.text ?? "") at \(width) pt")
            }
        }
    }

    @Test func aNotificationPagesToItsPostAndOnlyMarksReadAfterJumpingToNewest() async throws {
        let client = TranscriptRoomSample(postCount: 230, pages: true)
        let model = RoomsViewModel(client: client)
        let shown = try await show(model, target: 8)
        defer { shown.window.isHidden = true }
        try #require(await eventually { visiblePost(8, in: shown.transcript) })
        #expect(model.events.first?.seq == 1)
        #expect(await client.marked.isEmpty)
        try #require(await eventually { self.button("Jump to newest post", in: shown.screen.view)?.alpha == 1 })
        let jump = try #require(button("Jump to newest post", in: shown.screen.view))
        jump.sendActions(for: .touchUpInside)
        try #require(await eventually { visiblePost(230, in: shown.transcript) })
        try #require(await eventually { await client.marked.contains(230) })
        await client.appendPost()
        await model.refreshOpenRoom()
        try #require(await eventually { visiblePost(231, in: shown.transcript) })
    }

    /// A post names files of the computer its Fonso was on, which needn't be
    /// the one the room is read from.
    @Test func aFileOpensOnTheComputerItsFonsoWasOnOrStaysPlainText() async throws {
        let posts = [(6, "laptop-id"), (7, "twins-id"), (8, "stranger-id"), (9, nil)]
        let studio = TranscriptRoomSample(postCount: 9, files: Dictionary(uniqueKeysWithValues: posts.map { seq, machine in
            (seq, .init(machine: machine, path: "/work/notes-\(seq).md"))
        }))
        let laptop = FileComputer(), twin = FileComputer(), otherTwin = FileComputer()
        let model = RoomsViewModel(
            clients: [studio, laptop, twin, otherTwin], computerNames: ["Studio", "Laptop", "Twin", "Twin"],
            computerKeys: ["a", "b", "c", "d"],
            machineIDs: { ["a": "studio-id", "b": "laptop-id", "c": "twins-id", "d": "twins-id"] })
        let shown = try await show(model)
        defer { shown.window.isHidden = true }
        func links() -> [String] {
            descendants(of: shown.transcript.collection, including: SelectableMarkdownTextView.self).flatMap { text in
                text.documentChipRanges.map { text.textStorage.attributedSubstring(from: $0).string }
            }
        }
        try #require(await eventually { links() == ["notes 6"] })
        #expect(visiblePost(7, in: shown.transcript) && visiblePost(8, in: shown.transcript) && visiblePost(9, in: shown.transcript))
        #expect(await laptop.asked == [["/work/notes-6.md"]])
        let others = await twin.asked + otherTwin.asked
        #expect(others.isEmpty)
        #expect(await studio.statusCalls == 0)
    }

    @Test func tappingTheFoldLabelRevealsTheRestOfThePostInPlace() async throws {
        let client = TranscriptRoomSample(postCount: 60, shortPreview: true)
        let shown = try await show(RoomsViewModel(client: client))
        defer { shown.window.isHidden = true }
        let view = shown.transcript.collection
        let more = try #require(await eventuallyValue { button("Show more", in: view) })
        let first = try #require(position(of: 59, in: shown.transcript))
        let oldHeight = view.contentSize.height
        func tap(_ button: UIButton) async {
            // Sending the action alone bypasses UIKit's touch routing. Check
            // it after the row has finished its crossfade, in both directions.
            let reachable = await eventually {
                let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
                let point = button.convert(center, to: shown.window)
                return shown.window.hitTest(point, with: nil) === button
            }
            #expect(reachable, "A touch missed \(button.accessibilityLabel ?? "the fold button")")
            #expect(button.isAccessibilityElement)
            #expect(button.superview?.isAccessibilityElement == false)
            button.sendActions(for: .primaryActionTriggered)
        }
        await tap(more)
        try #require(await eventually { view.contentSize.height > oldHeight + 70 && self.button("Show less", in: view) != nil })
        let opened = position(of: 59, in: shown.transcript)
        #expect(opened.map { abs(first - $0) < 1 } == true, "Show more moved the post from \(first) to \(String(describing: opened))")
        #expect(descendants(of: view, including: SelectableMarkdownTextView.self).contains { $0.text?.hasSuffix("End of the drill.") == true })
        let less = try #require(button("Show less", in: view))
        #expect(less === more, "Accessibility focus must still point at the visible fold button")
        view.scrollRectToVisible(less.convert(less.bounds.insetBy(dx: 0, dy: -20), to: view), animated: false)
        await tap(less)
        try #require(await eventually { abs(view.contentSize.height - oldHeight) < 1 && self.button("Show more", in: view) != nil })
    }

    /// Only the lower edge of the post and what is below it move. Nothing grows out of a corner, and no second post lies over the first.
    @Test func aPostOpensDownwardFromWhereItStands() async throws {
        let shown = try await show(RoomsViewModel(client: TranscriptRoomSample(postCount: 60, shortPreview: true)))
        defer { shown.window.isHidden = true }
        let view = shown.transcript.collection
        let more = try #require(await eventuallyValue { button("Show more", in: view) })
        view.scrollRectToVisible(more.convert(more.bounds.insetBy(dx: 0, dy: -200), to: view), animated: false)
        // Slow enough that the movement is still going when the test looks.
        shown.window.layer.speed = 0.01
        func everything(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(everything) }
        func movements(of view: UIView) -> Set<String> { Set(everything(in: view).flatMap { $0.layer.animationKeys() ?? [] }) }
        func others() -> Set<UIView> { Set(view.subviews.filter { !($0 is UICollectionViewCell) }) }
        let before = others()
        for title in ["Show less", "Show more"] {
            let height = view.contentSize.height, control = try #require(button(title == "Show less" ? "Show more" : "Show less", in: view))
            control.sendActions(for: .primaryActionTriggered)
            try #require(await eventually { abs(view.contentSize.height - height) > 70 && self.button(title, in: view) != nil })
            let grown = view.contentSize.height - height
            let cells = view.visibleCells, post = try #require(cells.first { self.button(title, in: $0) != nil })
            #expect(movements(of: post).allSatisfy { $0.hasPrefix("fold ") }, "\(title): \(movements(of: post))")
            let resized = everything(in: post).filter { $0.layer.animation(forKey: "fold bounds.size") != nil }
            #expect(resized.count == 2, "\(title): the post's card and its words")
            for part in resized {
                let animation = part.layer.animation(forKey: "fold bounds.size") as? CABasicAnimation
                #expect((animation?.fromValue as? CGSize).map { abs($0.height + grown - part.bounds.height) < 1 } == true)
            }
            /// How far from its place a row starts. The post itself only does when the end of the room would leave a gap below it.
            func start(_ cell: UIView) -> CGFloat {
                ((cell.layer.animation(forKey: "fold transform.translation.y") as? CABasicAnimation)?.fromValue as? CGFloat) ?? 0
            }
            let below = cells.filter { $0.frame.minY >= post.frame.maxY - 1 }.map { start($0) - start(post) }
            #expect(below.allSatisfy { abs($0 + grown) < 1 }, "\(title): what is below the post goes with its edge, \(below) for \(grown)")
            shown.window.layer.speed = 1_000
            #expect(await eventually { movements(of: view).isEmpty && others() == before }, "no picture of a row stays behind")
            shown.window.layer.speed = 0.01
        }
    }

    @Test func thePostKeepsItsFoldQuoteAndVerifiedAskActions() async throws {
        let client = TranscriptRoomSample(postCount: 60)
        let model = RoomsViewModel(client: client)
        var opened: [String] = []
        let shown = try await show(model, openAsk: OpenAskAction { opened.append($0) })
        defer { shown.window.isHidden = true }
        let view = shown.transcript.collection
        try #require(await eventually { self.button("Show more", in: view) != nil })
        let oldHeight = view.contentSize.height
        try #require(button("Show more", in: view)).sendActions(for: .primaryActionTriggered)
        try #require(await eventually { view.contentSize.height > oldHeight + 70 && self.button("Show less", in: view) != nil })
        let ask = try #require(descendants(of: view, including: UIButton.self).first {
            $0.accessibilityLabel?.contains("Sample question?") == true
        })
        ask.sendActions(for: .primaryActionTriggered)
        #expect(opened == ["ask_sample"])
        try #require(button("Show less", in: view)).sendActions(for: .primaryActionTriggered)
        try #require(await eventually { abs(view.contentSize.height - oldHeight) < 1 })
        let quote = try #require(button("Reply to Cedar", in: view))
        quote.sendActions(for: .primaryActionTriggered)
        try #require(await eventually { visiblePost(4, in: shown.transcript) })
        #expect(view.contentSize.height > oldHeight)
    }

    @Test func anAddedReactionAboveTheViewportKeepsTheVisiblePostInPlace() async throws {
        let client = TranscriptRoomSample(postCount: 60)
        let model = RoomsViewModel(client: client)
        let shown = try await show(model, target: 42)
        defer { shown.window.isHidden = true }
        let collection = shown.transcript.collection
        try #require(await eventually { visiblePost(42, in: shown.transcript) && !collection.isScrollAnimating })
        let old = try #require(position(of: 42, in: shown.transcript))
        let oldHeight = collection.contentSize.height
        await client.appendReaction(to: 30)
        await model.refreshOpenRoom()
        try #require(await eventually { collection.contentSize.height > oldHeight + 20 })
        let current = try #require(position(of: 42, in: shown.transcript))
        #expect(abs(old - current) < 1)
    }

    @Test(arguments: [true, false])
    func aPostOffersTheSystemMenuAndAccessibilityActions(canPost: Bool) async throws {
        let client = TranscriptRoomSample(postCount: 6, canPost: canPost)
        let shown = try await show(RoomsViewModel(client: client), target: 4)
        defer { shown.window.isHidden = true }
        let collection = shown.transcript.collection
        let text = try #require(await eventuallyValue {
            collection.layoutIfNeeded()
            return self.descendants(of: collection, including: SelectableMarkdownTextView.self).first {
                $0.text == "Sample post 4." && $0.accessibilityCustomActions != nil
            }
        })
        var view = text.superview
        var menu: UIContextMenuInteraction?
        var cell: RoomTranscriptCell?
        while let ancestor = view {
            menu = menu ?? ancestor.interactions.compactMap { $0 as? UIContextMenuInteraction }.first
            if let row = ancestor as? RoomTranscriptCell { cell = row; break }
            view = ancestor.superview
        }
        let interaction = try #require(menu)
        #expect(interaction.delegate?.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero) != nil)
        let actions = try #require(text.accessibilityCustomActions)
        #expect(actions.map(\.name) == (canPost ? ["Agree", "Copy"] : ["Copy"]))
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let postCell = try #require(cell)
        postCell.copyDestination = TextCopyDestination(pasteboard: board)
        let copy = try #require(actions.last)
        #expect(copy.actionHandler?(copy) == true)
        #expect(board.string == "Sample post 4.")
        if canPost {
            let agree = try #require(actions.first)
            #expect(agree.actionHandler?(agree) == true)
            try #require(await eventually { await client.agreedOn == [4] })
        }
        #expect(await client.agreedOn == (canPost ? [4] : []))
    }

    @Test func theAgreeChipIsMeasuredOnTheTargetPostAndTheUntargetedSignalKeepsItsLine() async throws {
        let client = TranscriptRoomSample(postCount: 6)
        let model = RoomsViewModel(client: client)
        await model.openRoom(TranscriptRoomSample.room)
        let source = RoomRowSource(model: model, roomID: TranscriptRoomSample.room, opensAsks: false)
        let rows = source.rows(window: RoomRenderWindow().resolved(for: model.events), unfolded: [])
        let post = try #require(rows.first { $0.id == .post(4) })
        guard case .post(var content) = post.content else {
            Issue.record("target isn't a post")
            return
        }
        #expect(content.reactions.map(\.names) == ["Cedar"])
        #expect(content.reactions.map(\.symbol) == ["hand.thumbsup.fill"])
        let height = PreparedRoomRow.height(for: post, width: 402)
        content = .init(author: content.author, body: content.body, project: content.project, mentions: content.mentions,
                        mine: content.mine, startsRun: content.startsRun, time: content.time, unfolded: content.unfolded,
                        quote: content.quote, verified: content.verified, reactions: [], notes: [])
        #expect(height > PreparedRoomRow.height(for: .init(id: post.id, content: .post(content)), width: 402))
        #expect(!rows.contains { $0.id == .signal(5) })
        let signal = try #require(rows.first { $0.id == .signal(3) })
        #expect(signal.content == .quiet(text: "Cedar agreed: Not held.", symbol: "hand.thumbsup.fill"))
    }

    @Test func aQuoteAndANoteShowTheirAuthorsPictureBeforeTheName() {
        func author(_ name: String) -> RoomAuthor { .init(name: name, creature: nil, tint: .neutral, isSelf: false) }
        let mentions = MentionDisplaySnapshot()
        let post = RoomRowInput.Post(author: author("Wren"), body: "Done.", project: nil, mentions: mentions, mine: false,
            startsRun: false, time: nil, unfolded: false, quote: .held(sequence: 4, author: author("Cedar"), excerpt: "Is it done?"),
            verified: [], reactions: [], notes: [.init(author: author("Ada"), text: String(repeating: "A long note. ", count: 12))])
        let row = RoomRowInput(id: .post(5), content: .post(post))
        let drawing = PreparedRoomRow.prepare([row], width: 360, category: .large, retaining: [:])[0].drawing
        func avatars(_ item: RoomRowDrawing, at origin: CGPoint = .zero) -> [(name: String, frame: CGRect, next: CGFloat?)] {
            item.children.enumerated().flatMap { index, child in
                let place = child.frame.offsetBy(dx: origin.x, dy: origin.y)
                guard case let .avatar(author) = child.graphic else { return avatars(child, at: place.origin) }
                let beside = item.children.indices.contains(index + 1) ? item.children[index + 1].frame.minX + origin.x : nil
                return [(author.name, place, beside)]
            }
        }
        let shown = avatars(drawing)
        #expect(shown.map(\.name) == ["Cedar", "Ada"])
        for picture in shown {
            #expect(picture.frame.size == CGSize(width: 16, height: 16))
            #expect(picture.next == picture.frame.maxX + 5, "\(picture.name) doesn't stand before its name")
            #expect(picture.frame.maxY <= drawing.height)
        }
    }

    @Test func showEarlierPostsReadsThePreviousPageAfterDrawingTheHeldPosts() async throws {
        let client = TranscriptRoomSample(postCount: 230, pages: true)
        let model = RoomsViewModel(client: client)
        let shown = try await show(model)
        defer { shown.window.isHidden = true }
        let collection = shown.transcript.collection
        try #require(await eventually { visiblePost(230, in: shown.transcript) })
        #expect(model.events.first?.seq == 81)
        for _ in 0..<5 {
            let previous = collection.contentSize.height
            collection.setContentOffset(CGPoint(x: 0, y: -collection.adjustedContentInset.top), animated: false)
            try #require(await eventually {
                self.button("Show earlier posts", in: collection) != nil || collection.contentSize.height > previous
            })
            if button("Show earlier posts", in: collection) != nil { break }
        }
        try #require(button("Show earlier posts", in: collection)).sendActions(for: .primaryActionTriggered)
        try #require(await eventually { model.events.first?.seq == 1 && model.reachedStart })
    }

    private struct Shown {
        var window: UIWindow
        var screen: RoomScreenController
        var transcript: RoomTranscriptController
    }

    private func show(_ model: RoomsViewModel, target: UInt64? = nil,
                      openAsk: OpenAskAction = .init(perform: nil)) async throws -> Shown {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = AppearanceProbe()
        let navigation = UINavigationController(rootViewController: root)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try #require(await eventually { root.hasAppeared })
        let screen = RoomScreenController(model: model, roomId: TranscriptRoomSample.room, targetPostSeq: target, openAsk: openAsk)
        screen.loadViewIfNeeded()
        navigation.pushViewController(screen, animated: false)
        let transcript = try #require(screen.children.compactMap { $0 as? RoomTranscriptController }.first)
        return Shown(window: window, screen: screen, transcript: transcript)
    }

    private func visiblePost(_ seq: Int, in transcript: RoomTranscriptController) -> Bool {
        position(of: seq, in: transcript) != nil
    }

    private func position(of seq: Int, in transcript: RoomTranscriptController) -> CGFloat? {
        transcript.collection.layoutIfNeeded()
        let text = "Sample post \(seq)."
        let scroll = transcript.collection
        let viewport = scroll.bounds.inset(by: scroll.adjustedContentInset)
        let cell = scroll.visibleCells.first { cell in
            guard cell.frame.intersects(viewport) else { return false }
            return descendants(of: cell, including: SelectableMarkdownTextView.self).contains { $0.text?.contains(text) == true }
        }
        return cell.map { $0.frame.minY - viewport.minY }
    }

    private func button(_ label: String, in view: UIView) -> UIButton? {
        descendants(of: view, including: UIButton.self).first { $0.accessibilityLabel == label }
    }

    private func eventuallyValue<T>(_ value: () -> T?) async -> T? {
        var result: T?
        _ = await eventually { result = value(); return result != nil }
        return result
    }

    private func descendants<T: UIView>(of view: UIView, including: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(of: $0, including: including) }
    }
}

/// Has every file it is asked about.
private actor FileComputer: ManagementClient {
    private(set) var asked: [[String]] = []

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.operatorFileStatus.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.operatorFileStatus.rawValue, let paths = params["paths"] as? [String] else {
            throw ManagementCallError(message: "This computer only has files, not \(method)")
        }
        asked.append(paths)
        return try JSONSerialization.data(withJSONObject: [
            "entries": paths.map { _ in ["status": "exists", "size": 12, "mtimeMs": 1_795_610_000_000] as [String: Any] },
        ])
    }
}

private actor TranscriptRoomSample: ManagementClient {
    /// A post that links one file, as the Fonso on `machine` wrote it.
    struct File: Sendable {
        let machine: String?
        let path: String
    }

    static let room = "room_transcript_sample"
    let initialCount: Int
    let shortPreview: Bool
    let pages: Bool
    let canPost: Bool
    private(set) var marked: [UInt64] = []
    private(set) var agreedOn: [UInt64] = []
    private(set) var statusCalls = 0
    private let files: [Int: File]
    private var count: Int
    private var reactionTargets: [Int: Int] = [:]

    init(postCount: Int, pages: Bool = false, canPost: Bool = true, shortPreview: Bool = false, files: [Int: File] = [:]) {
        self.files = files
        initialCount = postCount
        self.shortPreview = shortPreview
        count = postCount
        self.pages = pages
        self.canPost = canPost
    }

    func appendPost() { count += 1 }

    func appendReaction(to target: Int) {
        count += 1
        reactionTargets[count] = target
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "rooms.read_for_user":
            let since = (params["sinceSeq"] as? NSNumber)?.intValue ?? 0
            let limit = (params["limit"] as? NSNumber)?.intValue ?? count
            let last = pages ? min(count, since + limit) : count
            let events = since < last ? (since + 1...last).map(event) : []
            return try JSONSerialization.data(withJSONObject: [
                "snapshot": [
                    "room": ["roomId": Self.room, "title": "Sample room", "mode": "channel", "state": "active"],
                    "members": [["identity": ["harness": "fixture", "sessionId": "cedar"], "displayName": "Cedar", "role": "agent"]],
                    "headSeq": count,
                ],
                "events": events, "servedSeq": last, "canPost": canPost, "canAck": true,
            ])
        case "rooms.signal":
            guard let seq = params["seq"] as? UInt64, params["kind"] as? String == "ACK_AGREE" else {
                throw ManagementCallError(message: "Unexpected signal parameters")
            }
            agreedOn.append(seq)
            return try JSONEncoder().encode(RoomWriteReceipt(roomId: Self.room, eventId: "agree", state: .committed))
        case "rooms.mark_read":
            let through = (params["throughSeq"] as? NSNumber)?.uint64Value ?? 0
            marked.append(through)
            return try JSONSerialization.data(withJSONObject: ["roomId": Self.room, "readSeq": through])
        case "rooms.ack":
            return Data("{}".utf8)
        case FedOperation.operatorFileStatus.rawValue:
            statusCalls += 1
            throw ManagementCallError(message: "The files are on another computer")
        default:
            throw ManagementCallError(message: "The room fixture does not serve \(method)")
        }
    }

    private func event(_ seq: Int) -> [String: Any] {
        let timestamp = 1_795_610_000_000 + seq * 707_000
        var author: [String: Any] = ["kind": "member", "harness": "fixture", "sessionId": "cedar"]
        if let file = files[seq] {
            if let machine = file.machine { author["computer"] = ["id": machine, "name": "a name that decides nothing"] }
            return ["seq": seq, "kind": "post", "createdAt": timestamp, "author": author,
                    "body": ["text": "Sample post \(seq). See [notes \(seq)](\(file.path))."]]
        }
        if let target = reactionTargets[seq] {
            return ["seq": seq, "kind": "signal", "createdAt": timestamp, "author": author, "targetSeq": target,
                    "body": ["kind": "ACK", "note": "Added from another reader."]]
        }
        switch seq {
        case 2:
            return ["seq": seq, "kind": "enter", "createdAt": timestamp, "author": author]
        case 3:
            return ["seq": seq, "kind": "signal", "createdAt": timestamp, "author": author,
                    "body": ["kind": "ACK_AGREE", "beatSeq": 1, "note": "Not held."]]
        case 5:
            return ["seq": seq, "kind": "signal", "createdAt": timestamp, "author": author, "targetSeq": 4,
                    "body": ["kind": "ACK_AGREE", "beatSeq": 1]]
        default:
            var body: [String: Any] = ["text": "Sample post \(seq)."]
            if seq == 9 && initialCount == 10 {
                body["text"] = """
                    ## A sample heading

                    > Quoted **sample words**

                    - List item
                    - Another item

                    ```text
                    some fixed-width text that should stay on one line
                    ```

                    | Name | Comparison |
                    | --- | ---: |
                    | Cedar | [Read the sample](https://example.com) |
                    """
            }
            if shortPreview, seq == initialCount - 1 {
                body["text"] = "Sample post \(seq). @Cedar for the drill:\n\n" + String(repeating: "A longer paragraph. ", count: 40) + "End of the drill."
            } else if !shortPreview && seq == initialCount && initialCount < 100 {
                let long = Array(repeating: "@Cedar wrote a long sample paragraph so its last blocks are folded until the reader asks for them.", count: 8)
                    .joined(separator: "\n\n")
                body["text"] = "Sample post \(seq).\n\n" + long
                body["replyToSeq"] = 4
                body["verifiedWords"] = [["kind": "ask", "askId": "ask_sample", "question": "Sample question?",
                                          "options": [], "answer": "Sample answer.", "answeredAt": timestamp]]
            }
            return ["seq": seq, "kind": "post", "createdAt": timestamp, "author": author, "body": body]
        }
    }
}
