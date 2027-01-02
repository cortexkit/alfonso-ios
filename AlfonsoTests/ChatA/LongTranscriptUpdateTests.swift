import MachO
import OSLog
import QuartzCore
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a person feels in a long chat: how much is drawn for a change, and
/// that nothing they read moves or is drawn twice.
@MainActor @Suite(.serialized)
struct LongTranscriptUpdateTests {
    typealias Support = ChatScreenSupport

    // MARK: Chats

    /// A question and then replies that each ran six calls. Messages alone
    /// draw a row each; with every call there are nine times as many.
    private static let busyChat: [ChatListSample] = [
        .person("Read the notes and tell me what changed.", message: 1),
    ] + (2...120).flatMap { message -> [ChatListSample] in
        [.passage("Read six more notes.", message: message)]
            + (1...6).map { .call("read", message: message, part: $0, input: ["path": "Notes/\(message)-\($0).md"]) }
    } + [.chat(isWorking: false)]

    /// Messages of different heights, so that a new row's place differs from
    /// the place that the row at its index had before.
    private static func messages(_ count: Int) -> [ChatListSample] {
        (1...count).map { message -> ChatListSample in
            let text = "Row \(message)." + String(repeating: " More words for a longer row.", count: (message * 7) % 9)
            return message.isMultiple(of: 2) ? .passage(text, message: message) : .person(text, message: message)
        } + [.chat(isWorking: false)]
    }

    private static func id(_ message: Int) -> String {
        message.isMultiple(of: 2) ? "e:passage:m\(message)#0" : "s:m\(message)"
    }

    private func close(_ screen: Support.Screen) {
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    private func isCall(_ row: AlfonChatEntry) -> Bool {
        if case .fold(let line) = row { line.style == .call } else { false }
    }

    /// Opens the busy chat at a level and waits until all of it is held.
    private func openBusyChat(_ wiring: ChatLevelWiring) async throws -> Support.Screen {
        let screen = try Support.makeScreen(client: ChatListComputer(Self.busyChat, atOnce: 1_000), levelWiring: wiring)
        let chat = screen.controller
        try #require(await Support.eventually {
            chat.list.drawing.entries.contains { $0.name == "m1" } && chat.list.drawing.state != nil && !chat.drawnRows.isEmpty
        })
        screen.window.layoutIfNeeded()
        return screen
    }

    /// Lets the main queue run the blocks queued before this call: a list
    /// update finishes from one, and the list reports from another that it has
    /// come to rest.
    private static func drainMainQueue() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }

    // MARK: How much is drawn

    /// A level that draws several rows per message doesn't draw every row
    /// since the window's floor while the reader follows the newest: the
    /// window starts again from the newest rows, so the switch and every
    /// message after it lay out a screenful of rows rather than hundreds.
    /// At Conversation the phone doesn't hold the work yet: the computer sends
    /// it after the level has changed.
    @Test(arguments: ["activity", "conversation"])
    func aLevelChangeAtTheNewestDrawsOnlyTheNewestRows(from level: String) async throws {
        let wiring = ChatLevelWiring.fixture(values: ChatTranscriptFixture.level(level))
        let screen = try await openBusyChat(wiring)
        defer { close(screen) }
        let chat = screen.controller
        let list = try #require(chat.collectionView)
        try #require(list.isAtNewest)
        wiring.tuneFixture(ChatTranscriptFixture.everything)
        try #require(await Support.eventually {
            chat.list.drawing.rows.count { isCall($0) } == 119 * 6 && chat.drawnRows.contains(where: isCall)
        })
        try await Task.sleep(for: .milliseconds(200))
        chat.view.layoutIfNeeded()
        let drawn = chat.collectionController.drawnEntriesForTesting.count
        #expect(drawn <= TranscriptRenderWindow.followingCount,
                "the switch to every call drew \(drawn) rows while following the newest")
        #expect(list.isAtNewest, "offset \(list.contentOffset.y), newest \(list.newestOffsetY)")
    }

    /// A reader who scrolled up through older rows and came back doesn't keep
    /// every row they passed drawn: once the list rests at the newest, the
    /// window starts again from the newest rows, so the changes that follow
    /// lay out a screenful. Resting above the newest keeps the rows.
    @Test func restingAtTheNewestAgainDrawsOnlyTheNewestRows() async throws {
        let screen = try await openBusyChat(.fixture(level: "everything"))
        defer { close(screen) }
        let chat = screen.controller
        let list = try #require(chat.collectionView)
        let collection = try #require(chat.collectionController)
        let grown = 2 * TranscriptRenderWindow.followingCount
        let folded = chat.list.drawing.rows
        try #require(folded.count > grown)
        // The reader scrolled up to the first row, then away from the newest.
        chat.renderWindow = chat.renderWindow.including(0, in: folded)
        chat.refreshScreen()
        try #require(await Support.eventually { collection.drawnEntriesForTesting.count > grown })
        // The update that drew them puts the list back at the newest from a
        // later turn of the main queue; the reader scrolls after that.
        await Self.drainMainQueue()
        screen.window.layoutIfNeeded()
        list.sticksToBottom = false
        list.contentOffset.y = list.newestOffsetY - 2 * list.bounds.height
        collection.scrollViewDidEndDecelerating(list)
        await Self.drainMainQueue()
        #expect(collection.drawnEntriesForTesting.count > grown,
                "resting above the newest kept \(collection.drawnEntriesForTesting.count) rows")

        // Back at the newest, the rows above the newest ones go, and the
        // newest row doesn't move on screen while they do.
        list.positionAtNewest()
        screen.window.layoutIfNeeded()
        func newestRowFrame() -> CGRect? {
            let count = list.numberOfItems(inSection: 0)
            guard count > 0, let cell = list.cellForItem(at: IndexPath(item: count - 1, section: 0)) else { return nil }
            return cell.convert(cell.bounds, to: screen.window)
        }
        let before = try #require(newestRowFrame())
        collection.scrollViewDidEndDecelerating(list)
        #expect(await Support.eventually { collection.drawnEntriesForTesting.count <= TranscriptRenderWindow.followingCount },
                "still \(collection.drawnEntriesForTesting.count) rows drawn at the newest")
        screen.window.layoutIfNeeded()
        #expect(list.isAtNewest, "offset \(list.contentOffset.y), newest \(list.newestOffsetY)")
        let after = try #require(newestRowFrame())
        #expect(abs(after.minY - before.minY) < 0.5 && abs(after.height - before.height) < 0.5,
                "the newest row moved from \(before) to \(after)")
    }

    /// A jump to a quoted message far above the newest rows reaches it: the
    /// window widened to draw that message isn't trimmed back while the
    /// reader still follows the newest.
    @Test func aQuoteJumpFarAboveTheNewestStillReachesItsMessage() async throws {
        let screen = try await openBusyChat(.fixture(level: "everything"))
        defer { close(screen) }
        let chat = screen.controller
        try #require(!chat.collectionController.drawnEntriesForTesting.contains { $0.id == "s:m1" })
        chat.scrollToQuotedMessage("m1")
        #expect(await Support.eventually {
            chat.collectionController.pendingQuotedEntry == nil
                && Support.rowTexts(in: screen.window).contains("Read the notes and tell me what changed.")
        }, "the quoted message was never drawn and scrolled to")
    }

    /// The same for a message so far above that the phone doesn't hold it.
    @Test func aQuoteJumpFetchesAMessageThatIsNotHeld() async throws {
        let screen = try Support.makeScreen(client: ChatListComputer(lines: 1_000))
        defer { close(screen) }
        let chat = screen.controller
        try #require(await Support.eventually { Support.rowTexts(in: screen.window).contains("line 1000") })
        try #require(!chat.list.drawing.entries.contains { $0.name == "m40" })
        chat.scrollToQuotedMessage("m40")
        #expect(await Support.eventually {
            chat.collectionController.pendingQuotedEntry == nil && Support.rowTexts(in: screen.window).contains("line 40")
        }, "the quoted message was never fetched, drawn and scrolled to")
    }

    // MARK: What stays

    private func shownCells(_ chat: AlfonChatViewController) -> [String: ObjectIdentifier] {
        let drawn = chat.collectionController.drawnEntriesForTesting
        return Dictionary(uniqueKeysWithValues: chat.collectionView.indexPathsForVisibleItems.compactMap { path in
            guard path.item < drawn.count, let cell = chat.collectionView.cellForItem(at: path) else { return nil }
            return (drawn[path.item].id, ObjectIdentifier(cell))
        })
    }

    /// The first row of which all is in sight, and where it stands.
    private func topRow(_ chat: AlfonChatViewController) -> (id: String, y: CGFloat)? {
        let list: UICollectionView = chat.collectionView
        let drawn = chat.collectionController.drawnEntriesForTesting
        return list.indexPathsForVisibleItems.sorted().lazy.compactMap { path -> (id: String, y: CGFloat)? in
            guard drawn.indices.contains(path.item), let frame = list.layoutAttributesForItem(at: path)?.frame,
                  frame.minY >= list.contentOffset.y + list.adjustedContentInset.top else { return nil }
            return (drawn[path.item].id, frame.minY - list.contentOffset.y)
        }.first
    }

    private func place(of id: String, _ chat: AlfonChatViewController) -> CGFloat? {
        guard let index = chat.collectionController.drawnEntriesForTesting.firstIndex(where: { $0.id == id }) else { return nil }
        return chat.collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0))
            .map { $0.frame.minY - chat.collectionView.contentOffset.y }
    }

    /// A block of older rows is inserted above the drawn ones without walking
    /// them again: the drawn rows keep their order and cells, every row has its
    /// height, no row off the screen gets a cell, and the reader's row stays
    /// where it was. Read a screen and a half below the top of the drawn rows,
    /// and at the top.
    @Test(arguments: [1.5, 0])
    func aGrowthInsertsOnlyTheNewRows(screens: CGFloat) async throws {
        let screen = try Support.makeScreen(client: ChatListComputer(Self.messages(200), atOnce: 400))
        defer { close(screen) }
        let chat = screen.controller
        let list = try #require(chat.collectionView)
        let collection = try #require(chat.collectionController)
        try #require(await Support.eventually {
            chat.list.drawing.rows.first?.id == "s:m1" && chat.drawnRows.contains { $0.id == Self.id(200) }
                && collection.isOlderPagingSettledForTesting
        })
        let heldIDs = collection.drawnEntriesForTesting.map(\.id)
        try #require(heldIDs.count < 100)
        let insertsBefore = collection.headSnapshotsForTesting
        var redrawn: Set<String> = []
        collection.didReconfigureTranscriptEntriesForTesting = { redrawn.formUnion($0) }
        collection.didReloadTranscriptEntriesForTesting = { redrawn.formUnion($0) }

        list.sticksToBottom = false
        list.contentOffset.y = -list.adjustedContentInset.top + screens * list.bounds.height
        list.layoutIfNeeded()
        let reader = try #require(topRow(chat))
        let cellsBefore = shownCells(chat)
        var made: [String] = []
        collection.didMakeCellForTesting = { made.append($0) }
        try #require(await Support.eventually(seconds: 5) {
            collection.drawnEntriesForTesting.count == heldIDs.count + TranscriptRenderWindow.growthCount
        }, "scrolling up near the top drew \(collection.drawnEntriesForTesting.count) rows")
        await Self.drainMainQueue()
        list.layoutIfNeeded()

        #expect(collection.headSnapshotsForTesting == insertsBefore + 1, "the growth went through the full update")
        let cellsAfter = shownCells(chat)
        #expect(cellsBefore.allSatisfy { cellsAfter[$0.key] == nil || cellsAfter[$0.key] == $0.value },
                "rows the reader saw got new cells")
        let newRows = Set(collection.drawnEntriesForTesting.map(\.id)).subtracting(heldIDs)
        #expect(newRows.intersection(made).subtracting(cellsAfter.keys).isEmpty,
                "the growth made cells for new rows off the screen")
        #expect(Array(collection.drawnEntriesForTesting.map(\.id).suffix(heldIDs.count)) == heldIDs)
        #expect(collection.drawnHeightsForTesting.allSatisfy { $0 != nil })
        #expect(redrawn.isEmpty, "the growth drew \(redrawn.count) held rows again")
        let after = try #require(place(of: reader.id, chat))
        #expect(abs(after - reader.y) < 0.5, "the reader's row moved from \(reader.y) to \(after)")
    }

    /// A new message costs its own cell. The rows above it keep theirs, and
    /// somebody who reads further up sees nothing of it.
    @Test func aNewMessageMakesNoCellsForTheRowsAboveIt() async throws {
        let computer = ChatListComputer(Self.messages(200), atOnce: 400)
        let screen = try Support.makeScreen(client: computer)
        defer { close(screen) }
        let chat = screen.controller
        let list = try #require(chat.collectionView)
        let collection = try #require(chat.collectionController)
        try #require(await Support.eventually {
            chat.drawnRows.contains { $0.id == Self.id(200) } && collection.isOlderPagingSettledForTesting && list.isAtNewest
        })
        try await Task.sleep(for: .milliseconds(200))
        let held = Set((1...200).map(Self.id))
        var made: [String] = []
        collection.didMakeCellForTesting = { made.append($0) }
        computer.put(.person("Row 201.", message: 201))
        try #require(await Support.eventually { Support.rowTexts(in: screen.window).contains("Row 201.") })
        #expect(made.contains(Self.id(201)))
        #expect(held.intersection(made).isEmpty, "\(held.intersection(made).count) rows above the new one got new cells")

        list.sticksToBottom = false
        list.contentOffset.y -= list.bounds.height / 2
        list.layoutIfNeeded()
        // The list may still be on its way to the new row. Only when it stands still does a move of the reader's row mean something.
        var before: CGFloat?
        try #require(await Support.eventually {
            defer { before = list.contentOffset.y }
            return before == list.contentOffset.y
        })
        let reader = try #require(topRow(chat))
        func state() -> String {
            "offset \(list.contentOffset.y), newest \(list.newestOffsetY), content \(list.contentSize.height), insets \(list.adjustedContentInset), "
                + "height \(list.bounds.height), follows \(list.sticksToBottom), \(collection.drawnEntriesForTesting.count) rows from "
                + "\(collection.drawnEntriesForTesting.first?.id ?? "none"), \(list.layer.animationKeys() ?? [])"
        }
        let was = state()
        made = []
        computer.put(.passage("Row 202. Nobody at this place sees it.", message: 202))
        try #require(await Support.eventually { collection.drawnEntriesForTesting.contains { $0.id == Self.id(202) } })
        await Self.drainMainQueue()
        list.layoutIfNeeded()
        #expect(held.intersection(made).isEmpty)
        let now = try #require(place(of: reader.id, chat))
        #expect(abs(now - reader.y) < 0.5, "\(reader.id) went from \(reader.y) to \(now). Before: \(was). After: \(state())")
    }

    // MARK: What only this phone knows

    /// The computer's message doesn't say what this phone knows of it: the
    /// picture that was sent with it, and that it was spoken. Its row has the
    /// room for the picture as soon as it shows it.
    @Test func aMessageThisPhoneSentHasItsPictureAndItsRecording() async throws {
        let computer = ChatListComputer([
            .person("A photo", message: 1, id: "photo"), .person("A recording", message: 2, id: "voice"), .chat(isWorking: false),
        ])
        let beforeScreen = try Support.makeScreen(client: computer)
        defer { close(beforeScreen) }
        try #require(await Support.eventually { beforeScreen.controller.drawnRows.contains { $0.id == "s:voice" } })
        let before = try #require(beforeScreen.controller.collectionController.drawnHeightsForTesting.first ?? nil)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { _ in
            UIColor.blue.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        let png = try #require(picture.pngData())
        var photo = SentMessage(id: "photo", text: "A photo")
        photo.attachments = [.init(filename: "photo.png", mime: "image/png", encodedByteCount: png.count, thumbnail: png)]
        var voice = SentMessage(id: "voice", text: "A recording")
        voice.fromRecording = true
        let store = SentMessageStore.scratch()
        let session = UUID().uuidString
        await store.keep(photo, forSession: session)
        await store.keep(voice, forSession: session)
        let screen = try Support.makeScreen(client: computer, session: session, store: store)
        defer { close(screen) }
        let chat = screen.controller
        await chat.own.reading?.value
        try #require(await Support.eventually {
            chat.collectionController.drawnEntriesForTesting.first?.replyTurn?.localPreviews == [png]
        })
        #expect(chat.collectionController.drawnEntriesForTesting.first { $0.id == "s:voice" }?.replyTurn?.fromRecording == true)
        let after = try #require(chat.collectionController.drawnHeightsForTesting.first ?? nil)
        #expect(after > before)
        #expect(after == ceil(TranscriptRowView.height(entry: chat.collectionController.drawnEntriesForTesting[0],
                                                       width: chat.collectionView.bounds.width)))
    }

    /// A post in a room names the room as soon as the phone knows its title,
    /// also when the post's row stands there already.
    @Test func aRoomsTitleComesToARowThatStandsThere() async throws {
        let post: [String: Any] = ["items": [["kind": "room_post", "refs": ["room": "rm_review", "first_seq": 1, "last_seq": 1],
                                              "at": 100, "excerpt": "A room update"] as [String: Any]]]
        let computer = ChatListComputer([.arrival("A room update", message: 1, wake: post), .chat(isWorking: false)])
        let screen = try Support.makeScreen(client: computer)
        defer { close(screen) }
        let chat = screen.controller
        var title: String?
        chat.linkScope.wakeRoomTitle = { _ in title }
        func arrival() -> ChatArrival? {
            chat.collectionController.drawnEntriesForTesting.lazy.compactMap { row -> ChatArrival? in
                if case .fold(let line) = row, line.arrival?.roomID == "rm_review" { line.arrival } else { nil }
            }.first
        }
        try #require(await Support.eventually { arrival() != nil })
        #expect(arrival()?.subject == nil)
        title = "Review room"
        computer.put(.passage("I have seen it.", message: 2))
        #expect(await Support.eventually { arrival()?.subject == "Review room" })
    }

    // MARK: Many changes

    /// Whatever happens in a chat while it is open, its rows and their heights
    /// are the ones that a screen has which opens the chat only then.
    @Test(arguments: [UInt64(1), 42, 0xA1F0])
    func changesDrawTheRowsThatANewScreenDraws(seed: UInt64) async throws {
        let computer = ChatListComputer(Self.messages(30), atOnce: 1_000)
        func open() throws -> Support.Screen {
            let screen = try Support.makeScreen(client: computer)
            screen.controller.renderWindow = .everything
            return screen
        }
        let screen = try open()
        defer { close(screen) }
        let chat = screen.controller
        func has(_ id: String) -> Bool { chat.drawnRows.contains { $0.id == id } }
        try #require(await Support.eventually { has("s:m1") && has(Self.id(30)) })
        var random = seed
        var message = 31
        var notice: String?
        for step in 0..<21 {
            random = random &* 6_364_136_223_846_793_005 &+ 1
            let event = step < 7 ? step : Int((random >> 32) % 7)
            let context: Comment = "seed \(seed), step \(step), event \(event)"
            switch event {
            case 0:
                computer.put(.thinking("Compare the two results.", message: message),
                             .call("bash", message: message, part: 1, input: ["command": "make \(step)"]))
            case 1:
                computer.put(.person("What about step \(step)?", message: message))
            case 2:
                // A newer notice of the same thing replaces the older one.
                let old = notice
                let record: [String: Any] = ["sender": "aft", "view": "notice", "key": "rollout", "data": [String: Any]()]
                computer.put(.arrival("The rollout is at step \(step).", message: message, sender: "aft",
                                      ["noticeRecord": record]))
                notice = "m\(message)"
                try #require(await Support.eventually { chat.list.drawing.entries.contains { $0.name == notice } }, context)
                if let old { #expect(!chat.list.drawing.entries.contains { $0.name == old }, context) }
            case 3:
                computer.put(.call("bash", message: message, input: ["command": "make"], state: "running"),
                             .chat(isWorking: true))
                try #require(await Support.eventually {
                    chat.list.drawing.entries.contains { $0.name == "m\(message)#cc0" && $0.state == .running }
                }, context)
                computer.put(.call("bash", message: message, input: ["command": "make"]), .chat(isWorking: false))
            case 4:
                // The word that a text under way ends in isn't drawn yet.
                for words in ["The first result ", "The first result is ready.\n\n```\nmake\n```\n"] {
                    computer.put(.passage(words, message: message, writing: true))
                    try #require(await Support.eventually {
                        chat.drawnRows.contains { if case .display(_, let display) = $0 { display.text == words } else { false } }
                    }, context)
                }
                computer.put(.passage("The first result is ready.\n\n```\nmake\n```\n\nThe second is not.", message: message))
            case 5:
                computer.put(.waiting("And step \(step)?", id: "c-\(step)"))
                try #require(await Support.eventually { has("s:c-\(step)") }, context)
                computer.store("c-\(step)", message: message)
            default:
                computer.put(.passage("This attempt fails.", message: message))
                try #require(await Support.eventually { has("e:passage:m\(message)#0") }, context)
                computer.withdraw("m\(message)#0")
                try #require(await Support.eventually { !has("e:passage:m\(message)#0") }, context)
            }
            let end = "e:passage:m\(message + 1)#0"
            computer.put(.passage("Step \(step) is over.", message: message + 1))
            try #require(await Support.eventually { has(end) }, context)
            #expect(Set(chat.drawnRows.map(\.id)).count == chat.drawnRows.count, context)
            message += 2
            guard step % 7 == 6 else { continue }

            let anew = try open()
            defer { close(anew) }
            let same = await Support.eventually {
                let (kept, new) = (chat.collectionController!, anew.controller.collectionController!)
                return !new.drawnEntriesForTesting.isEmpty && kept.drawnEntriesForTesting == new.drawnEntriesForTesting
                    && kept.drawnHeightsForTesting == new.drawnHeightsForTesting
            }
            #expect(same, "\(context): \(Self.firstDifference(chat, anew.controller))")
            #expect(chat.collectionController.drawnHeightsForTesting.allSatisfy { $0 != nil }, context)
        }
    }

    private static func firstDifference(_ kept: AlfonChatViewController, _ new: AlfonChatViewController) -> String {
        let (kept, new) = (kept.collectionController!, new.collectionController!)
        let rows = (kept.drawnEntriesForTesting, new.drawnEntriesForTesting)
        guard rows.0.map(\.id) == rows.1.map(\.id) else {
            return "rows \(rows.0.map(\.id).difference(from: rows.1.map(\.id)))"
        }
        let heights = (kept.drawnHeightsForTesting, new.drawnHeightsForTesting)
        for index in rows.0.indices where rows.0[index] != rows.1[index] || heights.0[index] != heights.1[index] {
            return "row \(index) \(String(describing: heights.0[index])) \(rows.0[index])\nopened now \(String(describing: heights.1[index])) \(rows.1[index])"
        }
        return "none any more"
    }

    // MARK: Time

    private static func milliseconds(since start: UInt64) -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
    }

    /// The main thread's time for one more piece of a growing reply, in a
    /// short chat and in the longest one the phone holds.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CHAT_UPDATE_PROFILE"] == "1"))
    func aWordsCostDoesNotGrowWithTheChat() async throws {
        func median(messages count: Int) async throws -> Double {
            let computer = ChatListComputer(Self.messages(count), atOnce: count)
            let screen = try Support.makeScreen(client: computer)
            defer { close(screen) }
            let chat = screen.controller
            try #require(await Support.eventually(seconds: 60) {
                chat.list.drawing.entries.count == count && chat.drawnRows.contains { $0.id == Self.id(count) }
            })
            var words = "The rollout "
            computer.put(.passage(words, message: count + 2, writing: true), .chat(isWorking: true))
            func isDrawn() -> Bool {
                chat.drawnRows.contains { if case .display(_, let display) = $0 { display.text == words } else { false } }
            }
            try #require(await Support.eventually { isDrawn() })
            var samples: [Double] = []
            for _ in 0..<13 {
                words += "status is ready to review. "
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                computer.put(.passage(words, message: count + 2, writing: true))
                try #require(await Support.eventually { isDrawn() })
                screen.window.layoutIfNeeded()
                samples.append(Self.milliseconds(since: start))
            }
            let median = samples.sorted()[samples.count / 2]
            print(String(format: "CHAT_UPDATE_PROFILE rows=%d words_main_ms=%.3f max_ms=%.3f", count, median, samples.max() ?? 0))
            return median
        }
        let short = try await median(messages: 300)
        let long = try await median(messages: ChatListFollower.limits.held)
        #expect(long / short <= 1.5)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CHAT_LEVEL_PROFILE"] == "1"))
    func profileChatDetailLevels() async throws {
        // The profiler's simulator export can omit image names. Record the
        // two load addresses before timing so its samples can still be resolved.
        for index in 0..<_dyld_image_count() {
            guard let path = _dyld_get_image_name(index), let header = _dyld_get_image_header(index) else { continue }
            let image = URL(fileURLWithPath: String(cString: path)).lastPathComponent
            if image == "Alfonso" || image.hasSuffix("Tests") {
                print("CHAT_LEVEL_IMAGE \(image) load=0x\(String(UInt(bitPattern: header), radix: 16))")
            }
        }
        let table = try #require(ChatLevelsTable.load())
        let domain = "ChatLevelTrial.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: scratch)
        }
        let wiring = ChatLevelWiring(agentID: "trial", profile: UserProfileStore(computers: { [] }),
            stores: .init(table: table, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning")))
        let copies = ChatListCopies(directory: scratch.appendingPathComponent("chats"))
        func makeChat(_ computer: ChatListComputer, _ session: String) -> AlfonChatViewController {
            AlfonChatViewController(agentLabel: "Harbour", session: session,
                client: computer,
                harness: ConversationHarness.chat, levelWiring: wiring,
                store: SentMessageStore(directory: scratch.appendingPathComponent("sent")), outbox: .scratch(), copies: copies,
                isForeground: { true }, readOnly: true, pacesWords: false)
        }
        let trial = ChatLevelTrialFixture()
        let computer = ChatListComputer(trial.entries, atOnce: trial.entries.count)
        let chat = makeChat(computer, domain)
        let window = UIWindow(windowScene: try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        defer { window.isHidden = true }
        let navigation = UINavigationController(rootViewController: chat)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let list = try #require(chat.collectionView)
        let meter = ChatLevelTrialMeter { [weak list] in list }
        defer { meter.stop() }

        let sheet = try #require(wiring.makeSheet(agentName: "Harbour"))
        sheet.loadViewIfNeeded()
        let buttons = ToolRowSamples.descendants(sheet.view, UIButton.self)
        func draws(_ style: ChatFoldLine.Style) -> Bool {
            chat.drawnRows.contains { if case .fold(let line) = $0 { line.style == style } else { false } }
        }
        func select(_ level: String, named name: StaticString? = nil) async throws {
            let button = try #require(buttons.first { $0.accessibilityIdentifier == "chat-detail.level.\(level)" })
            try await meter.run(name, budget: 50, done: {
                guard chat.look.level == level, chat.list.drawing.look == chat.look.number else { return false }
                return switch level {
                case "conversation": !draws(.call) && !draws(.stretch)
                case "everything": draws(.call)
                default: draws(.stretch)
                }
            }) { button.sendActions(for: .touchUpInside) }
        }
        try #require(wiring.level == "conversation")
        try await meter.waitUntil("the chat") { chat.list.drawing.state != nil && !chat.drawnRows.isEmpty }
        // A person opens the sheet before choosing, by when the lines a
        // denser level draws are made (`ChatLineViewPool.warmAhead`).
        try await meter.waitUntil("lines made ahead") { ChatLineViewPool.isWarm }
        try await select("everything", named: "Conversation to Everything")
        try await meter.waitUntil("all the work") { chat.list.drawing.entries.count == trial.entries.count - 1 }
        try await select("conversation", named: "Everything to Conversation")
        try await select("everything")
        try await select("activity", named: "Everything to Activity")
        try await select("work", named: "Activity to Work")
        try await select("everything")

        func rest() async throws {
            list.positionAtNewest()
            try await meter.run(nil, budget: 0) {}
        }
        try await rest()
        // Only call rows carry facts: the work box's top and end rows and
        // arrival rows have none.
        func factsLabels() -> [UILabel] {
            ChatLevelTrialMeter.visibleRows(in: list).compactMap { cell in
                ToolRowSamples.descendants(cell, UILabel.self).first { $0.accessibilityIdentifier == "chat-fold-call-facts" }
            }
        }
        let labels = factsLabels()
        try #require(labels.count > 1 && labels.allSatisfy { !($0.text ?? "").contains("tok") })
        let (contextReply, requested) = try trial.contextReply()
        try await meter.run("Context states fills visible calls", budget: 4, done: {
            labels.allSatisfy { $0.text == "1,234 tok" }
        }) { chat.toolContextDetails.apply(contextReply, requested: requested) }
        #expect(Set(labels.map { ObjectIdentifier($0) }) == Set(factsLabels().map { ObjectIdentifier($0) }))

        // A width change at the newest, as an iPad's split view makes, and
        // then the same while reading in the middle of 1,000 drawn rows.
        let fullWidth = navigation.view.frame.width
        func resize(_ name: StaticString, to width: CGFloat) async throws {
            let before = list.bounds.width
            try await meter.run(name, budget: 17, done: { list.bounds.width != before }) {
                navigation.view.frame.size.width = width
                navigation.view.layoutIfNeeded()
            }
        }
        try await resize("Everything narrowed", to: fullWidth - 58)
        try await rest()
        try await resize("Everything widened", to: fullWidth)
        let folded = chat.list.drawing.rows
        chat.renderWindow = chat.renderWindow.including(folded.count - 1_000, in: folded)
        chat.refreshScreen()
        try await meter.waitUntil("window grown") { chat.collectionController.drawnEntriesForTesting.count >= 1_000 }
        func readInTheMiddle() async throws {
            list.sticksToBottom = false
            list.contentOffset.y = max(0, list.contentSize.height / 2)
            list.layoutIfNeeded()
            try await meter.run(nil, budget: 0) {}
        }
        try await readInTheMiddle()
        try await resize("Everything narrowed reading older", to: fullWidth - 58)
        try await readInTheMiddle()
        try await resize("Everything widened reading older", to: fullWidth)
        // Back to the newest window, from which the steps below are timed.
        chat.renderWindow = TranscriptRenderWindow()
        list.positionAtNewest()
        chat.refreshScreen()
        try await meter.waitUntil("window reset") { chat.collectionController.drawnEntriesForTesting.count < 200 }

        func append(_ name: StaticString, _ entry: ChatListSample, shows: @escaping (AlfonChatEntry) -> Bool) async throws {
            try await rest()
            try await meter.run(name, budget: 4, done: {
                let drawn = chat.collectionController.drawnEntriesForTesting
                return list.indexPathsForVisibleItems.contains { drawn.indices.contains($0.item) && shows(drawn[$0.item]) }
            }) { computer.put(entry) }
        }
        let last = ChatLevelTrialFixture.count
        // Profiling only: many appends at one level give the sampler enough samples.
        let repeats = Int(ProcessInfo.processInfo.environment["ALFONSO_REPEAT_APPENDS"] ?? "") ?? 0
        for index in 1...(1 + repeats) {
            let path = "Notes/final-\(index).md"
            try await append("Everything appended call", .call("read", message: last + index, input: ["path": path])) {
                if case .fold(let line) = $0 { return line.call?.messageOrdinal == Int64(last + index) }
                return false
            }
        }
        try await select("activity")
        try await append("Activity appended call",
                         .call("bash", message: last + repeats + 2, input: ["command": "swift test"])) {
            if case .fold(let line) = $0 { return line.style == .stretch && line.title.contains("Ran 1 command") }
            return false
        }
        try await select("conversation")
        for index in 0...repeats {
            let message = last + repeats + 3 + index
            try await append("Conversation appended message",
                             .person("Run the final contrast check too.", message: message)) { $0.id == "s:m\(message)" }
        }

        // Opening a chat as the app does: from its kept copy, while the
        // computer's answer is on its way. First pushed over a plain page,
        // then as the home screen does when the reader moves the dock to
        // another agent: as a child of a page that shows already.
        func keep(_ session: String) async throws {
            let first = makeChat(computer, session)
            navigation.pushViewController(first, animated: false)
            try await meter.waitUntil("the chat to keep") { first.list.hasAnswered && !first.drawnRows.isEmpty }
            navigation.popViewController(animated: false)
            first.list.close()
            let key = ChatListCopies.Key(computer: computer.computerID, harness: ConversationHarness.chat, session: session)
            for _ in 0..<400 where !(await copies.has(key)) { try await Task.sleep(for: .milliseconds(25)) }
        }
        try await keep("\(domain).pushed")
        try await keep("\(domain).mounted")
        let page = UIViewController()
        page.view.backgroundColor = .systemBackground
        navigation.pushViewController(page, animated: false)
        try await meter.waitUntil("page on screen") { page.view.window != nil && navigation.transitionCoordinator == nil }
        try await meter.waitUntil("bubbles and replies made ahead") { ChatRowViewPool.isFull }
        let pushed = makeChat(computer, "\(domain).pushed")
        let pushMeter = ChatLevelTrialMeter { pushed.isViewLoaded ? pushed.collectionView : nil }
        defer { pushMeter.stop() }
        try await pushMeter.run("Chat opened from its kept copy", budget: 50, done: { !pushed.drawnRows.isEmpty }) {
            navigation.pushViewController(pushed, animated: true)
        }
        navigation.popViewController(animated: false)
        try await meter.waitUntil("page on screen again") { page.view.window != nil && navigation.transitionCoordinator == nil }
        try await meter.waitUntil("bubbles and replies made ahead") { ChatRowViewPool.isFull }
        // Until the chat has drawn what it holds, the home screen keeps the
        // chat it replaces above it (`HomeViewController.showChat`), so the
        // frames before that don't count as empty.
        let mounted = makeChat(computer, "\(domain).mounted")
        let mountMeter = ChatLevelTrialMeter { mounted.hasFirstPaint ? mounted.collectionView : nil }
        defer { mountMeter.stop() }
        try await mountMeter.run("Chat mounted on the home page from its kept copy", budget: 50, done: {
            !mounted.drawnRows.isEmpty
        }) {
            page.addChild(mounted)
            mounted.view.frame = page.view.bounds
            page.view.addSubview(mounted.view)
            mounted.didMove(toParent: page)
        }
        meter.checkBudgets()
        pushMeter.checkBudgets()
        mountMeter.checkBudgets()
    }
}

/// The longest chat that the phone holds, with every kind of work in it.
@MainActor
private struct ChatLevelTrialFixture {
    /// Ten messages make twelve entries, and the chat's own state is one more.
    static let count = 2_300
    /// The newest calls, for which Magic Context says what they cost.
    private static let costed = (count - ToolContextDetailsStore.maxMessages + 1)...count
    let entries: [ChatListSample]

    init() {
        entries = (1...Self.count).flatMap { message -> [ChatListSample] in
            func call(_ tool: String, _ input: [String: Any]) -> [ChatListSample] {
                [.call(tool, message: message, input: input)]
            }
            if Self.costed.contains(message) { return call("read", ["path": "Notes/check-\(message).md"]) }
            switch (message - 1) % 10 {
            case 0: return [.person("Review the next harbour preview and keep the labels clear.", message: message)]
            case 1:
                return [.passage("I'll check the current preview.", message: message, part: 0, final: false),
                        .thinking("Compare contrast around the lighthouse.", message: message, part: 1),
                        .call("read", message: message, part: 2, input: ["path": "Notes/harbour-\(message).md"])]
            case 2: return call("bash", ["command": "swift test --filter HarbourTests"])
            case 3: return call("edit", ["path": "Sources/HarbourPalette.swift"])
            case 4: return call("work", ["action": "run", "title": "Check contrast"])
            case 5: return call("peer_send", ["agent": "Harbour", "message": "Try the amber palette."])
            case 6: return [.arrival("The check came back clear.", message: message)]
            case 7: return call("board", ["verb": "show"])
            case 8: return call("harbour_preview", ["file": "latest.png"])
            default: return [.passage("The labels are readable and there is still detail in the fog.", message: message)]
            }
        } + [.chat(isWorking: false)]
    }

    func contextReply() throws -> (ToolContextStatesReply, [String]) {
        let messages: [[String: Any]] = Self.costed.map { message in
            ["message_id": "m\(message)", "items": [["kind": "tool", "state": "stamped", "tokens": 1_234,
              "part_ref": ["part_key": "0"]]]]
        }
        let reply = try MagicContextReads.contextStates(JSONSerialization.data(withJSONObject: [
            "state": "ready", "version": "trial-facts", "messages": messages,
        ]))
        return (reply, Self.costed.map { "m\($0)" })
    }
}

@MainActor
private final class ChatLevelTrialMeter: NSObject {
    enum Failure: Error { case noDraw(String) }

    private struct Frame {
        let timestamp: CFTimeInterval
        let rows: Int
        let ready: Bool
    }

    private struct Reading {
        let main: Double
        let wall: Double
    }

    /// The list measured; nil until the chat being opened loads its view.
    private var list: () -> UICollectionView?
    private let signposter = OSSignposter(logHandle: OSLog(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest))
    private var link: CADisplayLink?
    private var done: (() -> Bool)?
    private var frames: [Frame] = []
    private var cpuStart: UInt64 = 0
    private var wallStart: CFTimeInterval = 0
    private var reading: Reading?
    private var interval: (StaticString, OSSignpostIntervalState)?
    private var results: [(name: String, main: Double, budget: Double, blanks: Int)] = []

    init(list: @escaping () -> UICollectionView?) {
        self.list = list
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() { link?.invalidate(); link = nil }

    static func visibleRows(in list: UICollectionView) -> [TranscriptRowCell] {
        guard list.window != nil, !list.isHidden else { return [] }
        let viewport = list.bounds.inset(by: list.adjustedContentInset)
        return list.visibleCells.compactMap { cell in
            guard !cell.isHidden, cell.alpha > 0, cell.contentView.alpha > 0, cell.frame.intersects(viewport) else { return nil }
            return cell as? TranscriptRowCell
        }
    }

    @objc private func frame(_ link: CADisplayLink) {
        guard let done else { return }
        let list = list()
        let rows = list.map { Self.visibleRows(in: $0).count } ?? 0
        let ready = rows > 0 && done()
        let previousReady = frames.last?.ready == true
        frames.append(Frame(timestamp: link.timestamp, rows: list?.window == nil ? -1 : rows,
                            ready: ready))
        // Give UIKit a display turn after first seeing the new cells. The
        // next display callback also catches work deferred out of the apply.
        guard previousReady, ready else { return }
        reading = Reading(main: Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1e6,
                          wall: (CACurrentMediaTime() - wallStart) * 1_000)
        self.done = nil
        endInterval()
    }

    private func endInterval() {
        if let (name, state) = interval { signposter.endInterval(name, state) }
        interval = nil
    }

    func waitUntil(_ name: String = "setup", _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure.noDraw(name) }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func run(_ name: StaticString?, budget: Double, done: @escaping () -> Bool = { true },
             action: () async throws -> Void) async throws {
        frames.removeAll(keepingCapacity: true)
        reading = nil
        self.done = done
        defer { self.done = nil; endInterval() }
        if let name { interval = (name, signposter.beginInterval(name)) }
        wallStart = CACurrentMediaTime()
        cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try await action()
        try await waitUntil(name.map(String.init(describing:)) ?? "setup") { reading != nil }
        guard let name, let reading else { return }
        let blanks = frames.count { $0.rows == 0 }
        results.append(("\(name)", reading.main, budget, blanks))
        print(String(format: "CHAT_LEVEL_TRIAL %@ main_ms=%.3f wall_ms=%.3f frames=%d blanks=%d budget_ms=%.0f",
                     "\(name)", reading.main, reading.wall, frames.count, blanks, budget))
        for frame in frames {
            print(String(format: "CHAT_LEVEL_FRAME %@ at_ms=%.3f rows=%d ready=%d", "\(name)",
                         (frame.timestamp - wallStart) * 1_000, frame.rows, frame.ready ? 1 : 0))
        }
    }

    func checkBudgets() {
        for result in results {
            #expect(result.main <= result.budget, "\(result.name): \(result.main) ms exceeds \(result.budget) ms")
            if result.budget == 50 {
                #expect(result.blanks == 0, "\(result.name): \(result.blanks) frames lacked transcript rows")
            }
        }
    }
}
