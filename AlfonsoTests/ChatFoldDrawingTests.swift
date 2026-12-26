import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct ChatFoldDrawingTests {
    typealias Sample = ChatListSample

    private static func level(_ id: String) throws -> ChatLevelsTable.Values {
        try #require(ChatLevelsTable.load()?.levels.first { $0.id == id }).values
    }

    private static func lines(_ rows: [AlfonChatEntry], _ style: ChatFoldLine.Style) -> [ChatFoldLine] {
        rows.compactMap { if case .fold(let line) = $0, line.style == style { line } else { nil } }
    }

    /// The only answer to the person's latest message shows no quote. While
    /// the Fonso still works another answer can come, so its quote stands
    /// until the turn is over, and comes back with a second answer.
    @Test func aSecondAnswerBringsTheHiddenQuoteBackInItsRow() async throws {
        func answer(_ message: Int, verified: Bool = true) -> Sample {
            .say("Answer \(message)", message: message,
                 ["replyTo": ["messageId": "m1", "quote": "Question", "verified": verified] as [String: Any]])
        }
        func quotes(_ drawing: ChatListDrawer.Drawing) -> [String?] {
            drawing.rows.compactMap { row -> String?? in
                if case .message(_, let words) = row { .some(words.verifiedQuote?.quote) } else { nil }
            }
        }
        let asked: [Sample] = [.person("Question", message: 1), .arrival("Notice", message: 2, sender: "service"), answer(3)]
        let drawer = ChatListDrawer(table: ChatLevelsTable.load())
        let working = await Sample.drawing(asked + [.chat(isWorking: true)], by: drawer)
        #expect(quotes(working) == ["Question"])
        let index = try #require(working.rows.firstIndex { $0.id == Sample.read([answer(3)]).first?.id })

        let over = await Sample.drawing(asked + [.chat(isWorking: false)], changedFrom: nil, by: drawer)
        #expect(quotes(over) == [nil])
        #expect(over.changedFrom <= index, "the row without its quote is another row to draw")
        guard case .message(_, let shown) = over.rows[index] else { Issue.record("Expected the answer"); return }
        #expect(shown.replyTo?.messageID == "m1", "the answer still knows what it answers")

        let both = await Sample.drawing(asked + [answer(4, verified: false), answer(5), .chat(isWorking: false)],
                                        changedFrom: 3, by: drawer)
        #expect(quotes(both) == ["Question", nil, "Question"])
        #expect(both.changedFrom <= index && both.rows[index].id == working.rows[index].id)
    }

    @Test func aMessageToAnotherFonsoStandsApartAndANoticeRidesItsCall() throws {
        let entries = Sample.read([
            .call("peer_send", message: 1, part: 0, input: ["agent": "ALF", "message": "Review the harbour"]),
            .call("bash_watch", message: 1, part: 1),
            try Self.recordedRide(message: 1, part: 1),
        ])
        let items = ChatListRows.pieces(entries).map(\.item)
        try #require(items.count == 2)
        guard case .sent(let sent) = items[0], case .call(let call) = items[1] else {
            Issue.record("Expected the outgoing message to stand apart from the watched call")
            return
        }
        #expect(sent.source.name == "peer_send" && sent.notices.isEmpty)
        #expect(call.notices.count == 1)
        #expect(call.notices.first?.source.deliveredAs == "tool_result")
        #expect(call.notices.first?.source.noticeRecord?.view == "nv1:aft:bash_watch:1")
    }

    /// At Work a notice riding a call is short. It keeps the notice's words on
    /// one line: its sender's name alone ("Agent Coordination") would say
    /// nothing about what came.
    @Test func aShortRideKeepsItsWordsOnOneLine() async throws {
        let rows = await Sample.drawing([.call("bash_watch", message: 1, part: 0), try Self.recordedRide(message: 1, part: 0)],
                                        values: try Self.level("work")).rows
        let rides = Self.lines(rows, .arrival).compactMap(\.arrival)
        try #require(!rides.isEmpty)
        for ride in rides {
            #expect(!ride.text.isEmpty && !ride.text.contains("\n"))
        }
    }

    /// A recorded notice that came with the result of the call at `part`.
    private static func recordedRide(message: Int, part: Int) throws -> Sample {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-wake-notice-record-v2/04-notices-riding.json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let calls = try #require((raw["result"] as? [String: Any])?["calls"] as? [String: [[String: Any]]])
        return .rode(try #require(calls["ck_one"]?.first), message: message, part: part)
    }

    /// The words that close a turn speak to the person. The ones between calls
    /// are work: Conversation leaves them out, Everything shows them where
    /// they were written.
    @Test func onlyWordsThatSpeakStandAtConversation() async throws {
        let entries: [Sample] = [
            .person("Run the check.", message: 1),
            .passage("Checking the gate.", message: 2, part: 0, final: false), .call("read", message: 2, part: 1),
            .say("Build 12", message: 3, part: 0), .passage("Told them.", message: 3, part: 1, final: false),
            .passage("It passed.", message: 4),
        ]
        func words(_ level: String) async throws -> [String] {
            await Sample.drawing(entries, values: try Self.level(level)).rows
                .compactMap(\.replyTurn).filter { $0.role == "assistant" }.map(\.text)
        }
        #expect(try await words("conversation") == ["Build 12", "It passed."])
        #expect(try await words("everything") == ["Checking the gate.", "Build 12", "Told them.", "It passed."])
    }

    /// Thinking still being written folds as it will when it is finished: a
    /// stretch it starts has its line, and the stretch before it shuts, as
    /// soon as the thinking starts. A stretch that only shut at the end would
    /// shut under the reader.
    @Test func thinkingFoldsWhileItIsWrittenAsItWillAfterwards() async throws {
        let work = try Self.level("work")
        func stretches(_ entries: [Sample]) async -> [Bool?] {
            Self.lines(await Sample.drawing(entries + [.chat(isWorking: true)], values: work).rows, .stretch).map(\.expanded)
        }
        #expect(await stretches(Self.asked) == [true])
        #expect(await stretches(Self.asked + [Self.thinking(writing: true)]) == [false, true])
        #expect(await stretches(Self.asked + [Self.thinking(writing: false)]) == [false, true])
    }

    /// At every level, words that are still being written stand in the rows and
    /// have the heights they have when they are finished, so nothing above or
    /// below them moves. The working line stays the last row.
    @Test(arguments: ["conversation", "activity", "work", "everything"])
    func wordsMeasureWhileTheyAreWrittenAsTheyWillAfterwards(level: String) async throws {
        let values = try Self.level(level)
        func rows(_ entries: [Sample]) async -> [AlfonChatEntry] {
            await Sample.drawing(Self.asked + entries + [.chat(isWorking: true)], values: values).rows
        }
        func heights(_ rows: [AlfonChatEntry]) -> [CGFloat] { rows.map { TranscriptRowView.height(entry: $0, width: 402) } }
        let thought = Self.thinking(writing: false)
        for (growing, finished) in [
            (await rows([Self.thinking(writing: true)]), await rows([thought])),
            (await rows([thought, Self.reply(writing: true)]), await rows([thought, Self.reply(writing: false)])),
        ] {
            #expect(growing.map(\.id) == finished.map(\.id))
            for (row, (now, then)) in zip(growing, zip(heights(growing), heights(finished))) {
                #expect(abs(now - then) < 0.5, "\(level), \(row.id): \(now) while it is written, then \(then)")
            }
            #expect(growing.last?.id == "now" && finished.last?.id == "now")
        }
        let written = await rows([thought, Self.reply(writing: true)])
        try #require(written.contains { if case .display = $0 { true } else { false } }, "the reply's words are coming")
    }

    /// At every level a working Fonso's chat ends with a line with a
    /// spinner, whose room stays when the run ends. It says "Working" where
    /// the chat shows the work's stretches, and at Conversation what the
    /// Fonso does: here it thinks, as no call came after its last words.
    /// While a send's thinking cloud waits for the reply's first words, the
    /// line keeps its room but says nothing, so the cloud and the line never
    /// show together.
    @Test(arguments: ["conversation", "activity", "work", "everything"])
    func aWorkingLineEndsTheChatOnceTheCloudHasFolded(level: String) async throws {
        let values = try Self.level(level)
        let entries = Self.asked + [Self.thinking(writing: false), Self.reply(writing: false)]
        func nowLines(working: Bool, waiting: Bool = false) async -> [String] {
            let rows = await Sample.drawing(entries + [.chat(isWorking: working)], values: values,
                                            settings: { $0.waitsForFirstWords = waiting }).rows
            #expect(rows.last?.id == "now")
            return Self.lines(rows, .now).map(\.title)
        }
        #expect(await nowLines(working: true) == [level == "conversation" ? "Thinking" : ChatFoldApplier.workingWords])
        #expect(await nowLines(working: true, waiting: true) == [""])
        #expect(await nowLines(working: false) == [""])

        guard case .fold(let working) = ChatFoldApplier.nowLine(ChatFoldApplier.workingWords),
              case .fold(let resting) = ChatFoldApplier.nowLine("") else { return }
        for line in [working, resting] {
            #expect(ChatFoldLineView.height(for: line, width: 402, size: .large) == ChatFoldLineView.workingLineHeight)
        }
        let view = ChatFoldLineView(working) {}
        view.frame = CGRect(x: 0, y: 0, width: 402, height: ChatFoldLineView.workingLineHeight)
        view.layoutIfNeeded()
        let spinner = try #require(view.subviews.compactMap { $0 as? WorkingSpinner }.first)
        #expect(spinner.frame.midX == 16 && abs(spinner.frame.midY - view.bounds.midY) <= 0.5)
        let words = try #require(view.subviews.compactMap { $0 as? UILabel }.first { $0.text == ChatFoldApplier.workingWords })
        #expect(words.frame.minX == 36)
        #expect(abs(words.frame.midY - view.bounds.midY) <= 0.5)
        view.configure(resting) {}
        #expect(!view.subviews.contains { $0 is WorkingSpinner })
    }

    /// A question, a stretch of work and its answer, and a second question.
    private static let asked: [Sample] = [
        .person("Which build passed?", message: 1),
        .call("read", message: 2, part: 0, input: ["path": "logs/build.log"]), .passage("Build 12.", message: 2, part: 1),
        .person("And the one after it?", message: 3),
    ]

    private static func thinking(writing: Bool) -> Sample {
        .thinking("Read the next build's log.\nCompare the palette test with build 12.\nThe fog colour changed.\n"
                  + "Check the night preview.", message: 4, part: 0, writing: writing)
    }

    private static func reply(writing: Bool) -> Sample {
        .passage("Build 13 failed on the palette test. The amber beam no longer separates from the fog at night.",
                 message: 4, part: 1, writing: writing)
    }

    @Test func damagedTableShowsOnlyMessagesAndDisablesTheGear() async throws {
        var failures = 0
        let table = ChatLevelsTable.load(readResource: { _ in Data("broken".utf8) }, onFailure: { _ in failures += 1 })
        let mounted = try await mount(level: "everything", table: table)
        defer { mounted.window.isHidden = true }
        #expect(failures == 1)
        #expect(mounted.screen.chat.levelWiring.gearEnabled == false)
        let entries = mounted.screen.chat.collectionController.drawnEntriesForTesting
        #expect(entries.compactMap(\.replyTurn?.text).contains("It is warmer now."))
        #expect(entries.allSatisfy { if case .fold = $0 { false } else { true } })
        // Without its levels the chat asks the computer only for what was said, so it holds no work either.
        #expect(mounted.screen.chat.heldMessages.flatMap(\.toolCalls).isEmpty)
    }

    @Test func replyBubbleAndPlainReplyUseTheirMeasuredHeight() throws {
        var turn = AgentTranscriptMessage(ordinal: 1, role: "assistant", messageID: "reply",
            text: "I found two good palettes. Amber is warmer; the cooler one keeps a little more detail in the fog.",
            blockSummaries: [])
        let width: CGFloat = 402
        var heights: [CGFloat] = []
        for bubbles in [false, true] {
            turn.drawsReplyBubble = bubbles
            let entry = AlfonChatEntry.turn(turn)
            let height = TranscriptRowView.height(entry: entry, width: width)
            heights.append(height)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            row.render(entry: entry, onSelectCall: { _ in })
            row.setNeedsLayout()
            row.layoutIfNeeded()
            let body = try #require(views(in: row).compactMap { $0 as? AgentTurnBodyView }.first)
            let bubble = views(in: row).first { $0.accessibilityIdentifier == "transcript-reply-bubble" }
            #expect((bubble != nil) == bubbles)
            let bodyHeight = AgentTurnBodyView.height(for: turn.text, width: body.bounds.width)
            #expect(abs(body.bounds.height - bodyHeight) <= 1)
            if let bubble {
                #expect(abs(bubble.bounds.width - 316) <= 1)
                #expect(abs(bubble.bounds.height - body.bounds.height - 16) <= 1)
            }
        }
        #expect(heights[1] > heights[0])
    }

    /// The chat's floating header covers the top of the screen, so a reply
    /// scrolled up under it lies outside the safe area. Its bubble keeps the
    /// margins its height counted: UIKit grows a margins-relative view's
    /// margins by the safe area it overlaps, which pushed the words about
    /// 100 pt down, past the bubble and over the next row.
    @Test func aReplyBubbleUnderTheHeaderKeepsItsWordsInside() async throws {
        var turn = AgentTranscriptMessage(ordinal: 1, role: "assistant", messageID: "reply",
            text: "I found two good palettes. Amber is warmer; the cooler one keeps a little more detail in the fog. "
                + "Both read well at the small sizes, and neither needs a darker outline in the dark theme.",
            blockSummaries: [])
        turn.drawsReplyBubble = true
        let entry = AlfonChatEntry.turn(turn)
        let width: CGFloat = 402
        let height = TranscriptRowView.height(entry: entry, width: width)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIViewController()
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 300, left: 0, bottom: 0, right: 0)
        try await AppearanceProbe.withWindow(in: scene, make: { host }) { _, host in
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            host.view.addSubview(row)
            row.render(entry: entry, onSelectCall: { _ in })
            row.setNeedsLayout()
            row.layoutIfNeeded()
            #expect(row.safeAreaInsets.top > 0)
            let bubble = try #require(views(in: row).first { $0.accessibilityIdentifier == "transcript-reply-bubble" })
            let body = try #require(views(in: row).compactMap { $0 as? AgentTurnBodyView }.first)
            let inBubble = body.convert(body.bounds, to: bubble)
            #expect(abs(inBubble.minY - ChatReplyBubble.vertical) <= 0.5)
            #expect(abs(bubble.bounds.height - body.bounds.height - ChatReplyBubble.vertical * 2) <= 1)
            #expect(body.convert(body.bounds, to: row).maxY <= height + 0.5)
        }
    }

    private func views(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views(in:)) }

    /// The levels a person tries while the chat is covered end in the one they
    /// chose last when it is seen again.
    @Test func aLevelChosenWhileTheChatIsHiddenStandsWhenItIsSeen() async throws {
        let table = try #require(ChatLevelsTable.load())
        let mounted = try await mount(level: "activity", table: table)
        defer { mounted.window.isHidden = true }
        let whole = try await mount(level: "everything", table: table)
        defer { whole.window.isHidden = true }
        let chat = mounted.screen.chat
        let sheet = try #require(chat.levelWiring.makeSheet(agentName: "CKIOS"))
        sheet.loadViewIfNeeded()
        #expect(chat.drawnRows != whole.screen.chat.drawnRows)
        chat.isInView = false
        for id in ["work", "everything"] {
            let button = try #require(views(in: sheet.view).compactMap { $0 as? UIControl }
                .first { $0.accessibilityIdentifier == "chat-detail.level.\(id)" })
            button.sendActions(for: .touchUpInside)
            try #require(await ChatScreenSupport.eventually { chat.look.level == id })
        }
        chat.isInView = true
        #expect(await ChatScreenSupport.eventually {
            chat.collectionController.drawnEntriesForTesting == whole.screen.chat.collectionController.drawnEntriesForTesting
        })
    }

    @Test func mountedFoldRendersActivityWorkAndEverything() async throws {
        let folder = try TestRenders.folder("s09-fold")
        let table = try #require(ChatLevelsTable.load())
        for style in [UIUserInterfaceStyle.light, .dark] {
            for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                for level in ["conversation", "activity", "work", "everything"] {
                    let mounted = try await mount(level: level, table: table, style: style, size: size)
                    defer { mounted.window.isHidden = true }
                    let chat = mounted.screen.chat
                    let geometry = "\(Int(mounted.window.bounds.width))x\(Int(mounted.window.bounds.height))"
                    let name = "\(level)-\(geometry)-\(style == .light ? "light" : "dark")-\(size == .large ? "default" : "axxxl")"
                    // Conversation draws no work; its one line is the empty
                    // line that keeps the doing line's room.
                    #expect(chat.collectionController.drawnEntriesForTesting.contains {
                        if case .fold(let line) = $0 { line.style != .now } else { false }
                    } == (level != "conversation"))
                    try capture(name, window: mounted.window, folder: folder)
                    if level == "activity" {
                        let stretch = try #require(Self.lines(chat.drawnRows, .stretch).last { $0.expanded == false })
                        chat.toggleChatStretch(stretch.id, open: true)
                        #expect(await ChatScreenSupport.eventually {
                            Self.lines(chat.drawnRows, .stretch).contains { $0.id == stretch.id && $0.expanded == true }
                        })
                        try capture(name + "-open", window: mounted.window, folder: folder)
                    }
                }
            }
        }
    }

    /// The layout draws one box behind each block's rows, from inside its
    /// top row's room to inside its end row's, across the rows' content.
    @Test(arguments: ["work", "everything"])
    func eachBlockStandsInOneBoxBehindItsRows(level: String) async throws {
        let mounted = try await mount(level: level, table: try #require(ChatLevelsTable.load()))
        defer { mounted.window.isHidden = true }
        let chat = mounted.screen.chat
        let collection = try #require(chat.collectionView as TranscriptCollectionView?)
        collection.layoutIfNeeded()
        let controller = try #require(chat.collectionController as TranscriptCollectionController?)
        let boxes = controller.workBoxes()
        try #require(!boxes.isEmpty && boxes.allSatisfy { !$0.open })
        let entries = controller.drawnEntriesForTesting
        let layout = collection.collectionViewLayout
        for box in boxes.map(\.rows) {
            let top = try #require(layout.layoutAttributesForItem(at: IndexPath(item: box.lowerBound, section: 0)))
            let end = try #require(layout.layoutAttributesForItem(at: IndexPath(item: box.upperBound, section: 0)))
            let drawn = try #require(layout.layoutAttributesForDecorationView(
                ofKind: TranscriptWorkBoxView.kind, at: IndexPath(item: box.lowerBound, section: 0)))
            let side = TranscriptRowView.horizontalPadding
            #expect(drawn.frame == CGRect(x: top.frame.minX + side, y: top.frame.maxY - TranscriptWorkBoxView.cap,
                width: top.frame.width - side * 2,
                height: end.frame.minY - top.frame.maxY + TranscriptWorkBoxView.cap * 2))
            #expect(drawn.zIndex < 0)
            for index in box.dropFirst().dropLast() {
                guard case .fold(let line) = entries[index] else {
                    Issue.record("a box holds only work rows")
                    continue
                }
                #expect(line.boxed)
            }
        }
        let shown = collection.subviews.compactMap { $0 as? TranscriptWorkBoxView }.filter { !$0.isHidden }
        #expect(!shown.isEmpty)
    }

    @Test func waitingApprovalsStayVisibleWithHiddenToolCallsAndClearOnWithdrawal() async throws {
        let folder = try TestRenders.folder("waiting-approval")
        let table = try #require(ChatLevelsTable.load())
        for level in ["conversation", "activity", "work", "everything"] {
            let mounted = try await mount(level: level, table: table)
            let window = mounted.window
            defer { window.isHidden = true }
            let chat = mounted.screen.chat
            func approval(_ worker: Bool) -> ChatApproval {
                let job = AwaitedApprovals.Job(module: "colliculus", key: worker ? "cover" : "clip")
                let row = AwaitedApprovals.Row(job: job, agentId: "render",
                    chat: .init(harness: chat.harness, session: chat.session),
                    from: .init(kind: worker ? "worker" : "head", taskId: worker ? "task-a" : nil, workItemId: nil),
                    openedAtMs: worker ? 1_700_000_060_000 : 1_700_000_000_000, cardId: worker ? "el_2" : "el_1")
                return ChatApproval(computerID: "studio", row: row, round: 0, kind: worker ? "image" : "video",
                    output: worker ? "an image" : "an 8-second video", name: "CKIOS")
            }
            let both = [approval(true), approval(false)]
            var opened: [ChatApproval] = []
            chat.openChatApproval = { opened.append($0) }
            func buttons() -> [UIControl] {
                window.layoutIfNeeded()
                return chat.collectionView.visibleSupplementaryViews(ofKind: TranscriptCollectionController.footerViewKind)
                    .flatMap(\.subviews).compactMap { $0 as? ChatApprovalSectionView }
                    .flatMap(\.subviews).compactMap { $0 as? UIControl }
            }
            // Hit testing already sees the jump's destination while the last
            // button is still sliding into view. Capture the drawn frame too.
            func settledButtons(_ count: Int) -> Bool {
                let links = buttons()
                guard links.count == count else { return false }
                return links.allSatisfy { link in
                    guard link.layer.presentation() != nil else { return false }
                    let drawn = SendMorph.presentedFrame(of: link, in: window)
                    let target = link.convert(link.bounds, to: window)
                    return !drawn.isEmpty && window.safeAreaLayoutGuide.layoutFrame.contains(drawn)
                        && abs(drawn.minY - target.minY) < 1 && abs(drawn.maxY - target.maxY) < 1
                }
            }
            chat.setChatApprovals(both)
            chat.jumpTapped()
            try #require(await ChatScreenSupport.eventually { settledButtons(2) })
            let visible = buttons()
            try capture("\(level)-both", window: window, folder: folder)
            for button in visible {
                let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
                #expect(window.hitTest(point, with: nil) === button)
                button.sendActions(for: .touchUpInside)
            }
            #expect(opened == both)
            chat.setChatApprovals([both[1]])
            try #require(await ChatScreenSupport.eventually { settledButtons(1) })
            #expect(buttons().first?.accessibilityLabel?.contains("8-second video") == true)
            try capture("\(level)-one", window: window, folder: folder)
            let remaining = try #require(buttons().first)
            let center = remaining.convert(CGPoint(x: remaining.bounds.midX, y: remaining.bounds.midY), to: window)
            try #require(window.hitTest(center, with: nil) === remaining)
            remaining.sendActions(for: .touchUpInside)
            #expect(opened == both + [both[1]])
            chat.setChatApprovals([])
            try #require(await ChatScreenSupport.eventually { buttons().isEmpty })
            #expect(chat.collectionController.drawnEntriesForTesting.last?.id == "now")
        }
    }

    private func capture(_ name: String, window: UIWindow, folder: URL?) throws {
        window.layoutIfNeeded()
        guard let folder else { return }
        let capture = try UIKitComparison.capture(window)
        try capture.png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        try capture.writeAccessibility(to: folder, named: name)
    }

    private func mount(level: String, table: ChatLevelsTable?, style: UIUserInterfaceStyle = .light,
                       size: UIContentSizeCategory = .large) async throws -> (screen: ConversationScreenController, window: UIWindow) {
        let domain = "ChatFoldDrawing.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        if let table { ChatLevelStore(defaults: defaults, table: table).pick(level, for: "render") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stores = ChatLevelWiring.Stores(table: table, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning"))
        let client = ChatListComputer(Self.harbour)
        let screen = ConversationScreenController(label: "CKIOS", session: domain,
            sender: LiveAlfonChatSender(client: client, session: domain), client: client, harness: "pi",
            store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("chat")),
            readOnly: true, levelWiring: ChatLevelWiring(agentID: nil, profile: UserProfileStore(computers: { [] }), stores: stores))
        screen.chat.levelWiring.resolveAgentID("render")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UINavigationController(rootViewController: screen)
        window.rootViewController?.traitOverrides.preferredContentSizeCategory = size
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return screen.chat.collectionController?.drawnEntriesForTesting.contains { $0.replyTurn?.text == "It is warmer now." } == true
        })
        defaults.removePersistentDomain(forName: domain)
        return (screen, window)
    }

    /// Two requests about a preview, the work on them and their answers.
    private static let harbour: [Sample] = [
        .person("Can you warm up the evening harbor preview? Keep the lighthouse beam readable.", message: 1),
        .call("read", message: 2, part: 0, input: ["path": "Notes/harbor-review.md", "lines": "1-28"]),
        .call("edit", message: 2, part: 1, input: ["path": "Sources/HarborPalette.swift"]),
        .passage("I found two good palettes. Amber is warmer; the cooler one keeps a little more detail in the fog.", message: 3),
        .person("Try amber. Keep the labels as clear as they are now, and run the contrast check.", message: 4),
        .thinking("Amber should separate the beam from the fog.\nCheck the labels on the new background.\n"
                  + "Compare against the earlier preview.\nThe path markers can stay cool so they don't compete with the beam.",
                  message: 5, part: 0),
        .call("bash", message: 5, part: 1, input: ["command": "swift test --filter HarborPaletteTests"]),
        .call("read", message: 5, part: 2,
              input: ["path": "Sources/Harbor/HarborPalette.swift", "startLine": 40, "endLine": 90]),
        .call("peer_send", message: 5, part: 3, input: ["agent": "ALF", "message": "The amber preview is ready."]),
        .passage("It is warmer now.", message: 6),
        .person("Thanks. Keep that version for the review.", message: 7),
        .chat(isWorking: false),
    ]
}
