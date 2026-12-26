import Foundation
import Testing
import UIKit
@testable import Alfonso

enum ChatTranscriptFixture {
    static let everything = ChatLevelsTable.load()!.levels.first { $0.id == "everything" }!.values

    /// A level that shows the messages and none of the work.
    @MainActor static var messagesOnly: ChatLevelsTable.Values {
        var messagesOnly = everything
        for kind in Array(messagesOnly.kinds.keys) { messagesOnly.kinds[kind]?.show = false }
        messagesOnly.tokens = false
        messagesOnly.seal = false
        return messagesOnly
    }

    @MainActor static func level(_ id: String) -> ChatLevelsTable.Values {
        ChatLevelWiring.fixtureTable.levels.first { $0.id == id }!.values
    }

    static func values(thinking: Bool = true, calls: Bool = true, arrivals: Bool = true) -> ChatLevelsTable.Values {
        var values = everything
        values.kinds["thinking"]?.show = thinking
        values.kinds["arrivals"]?.show = arrivals
        setCalls(calls, in: &values)
        return values
    }

    static func setCalls(_ show: Bool, in values: inout ChatLevelsTable.Values) {
        for kind in Array(values.kinds.keys) where ChatToolKinds.NonTool(rawValue: kind) == nil {
            values.kinds[kind]?.show = show
        }
    }

    static func calls(in entries: [AlfonChatEntry]) -> [AgentToolCall] {
        entries.flatMap { entry -> [AgentToolCall] in
            switch entry {
            case .fold(let row): row.call.map { [$0] } ?? []
            case .ask(_, let call, _): [call]
            case .turn(let turn): turn.toolCalls
            default: []
            }
        }
    }

    static func positioned(_ calls: [AgentToolCall]) -> [AgentToolCall] {
        calls.enumerated().map { index, call in
            var call = call
            call.index = index
            return call
        }
    }

    /// The entries of whole messages, each with everything its part holds:
    /// `ChatListSample.entries` writes only the usual members of a part.
    static func entries(of messages: [AgentTranscriptMessage]) -> [ChatListEntry] {
        var calls = messages.map { $0.toolCalls[...] }
        var said = messages.map { $0.spokenMessages[...] }
        return ChatListSample.entries(messages).compactMap { sample in
            guard var entry = ChatListEntry(sample.raw), let number = sample.raw["ordinal"] as? Int else { return nil }
            let turn = messages[number - 1]
            // Chat Views puts a result with its call, so a tool's own message is no entry.
            guard turn.role != "tool" else { return nil }
            entry.message.richUi = turn.richUi
            entry.message.network = turn.network
            entry.message.replyMethod = turn.replyMethod
            entry.message.wakeResolution = turn.wakeResolution ?? entry.message.wakeResolution
            switch entry.kind {
            case .person, .arrival:
                entry.message.files = turn.files
                entry.message.notice = turn.notice
            case .call: calls[number - 1].popFirst().map { entry.message.toolCalls = [$0] }
            case .say: said[number - 1].popFirst().map { entry.message.spokenMessages = [$0] }
            default: break
            }
            return entry
        }
    }

    /// The rows that whole messages draw in a chat at rest, without the ones
    /// that hold no words: the edges of a box of work, and the empty line at
    /// the chat's end.
    @MainActor static func foldedRows(of messages: [AgentTranscriptMessage], values: ChatLevelsTable.Values = everything,
                                      agentName: String = "the Fonso") -> [AlfonChatEntry] {
        foldedRows(of: entries(of: messages), values: values, agentName: agentName)
    }

    @MainActor static func foldedRows(of entries: [ChatListEntry], values: ChatLevelsTable.Values = everything,
                                      agentName: String = "the Fonso") -> [AlfonChatEntry] {
        var input = ChatFoldApplier.Inputs(table: ChatLevelWiring.fixtureTable, values: values)
        input.agentName = agentName
        var fold = ChatListFold()
        return fold.update(ChatListShown(entries), changedFrom: 0, chat: nil, input: input).rows.filter { row in
            guard case .fold(let line) = row else { return true }
            return line.style != .boxTop && line.style != .boxEnd && !(line.style == .now && line.title.isEmpty)
        }
    }
}

extension ChatListCopies {
    /// Kept chats of one test, in a folder of their own.
    static var scratch: ChatListCopies {
        ChatListCopies(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
}

/// Opens a chat's screen in a window and reads what its rows draw.
@MainActor
enum ChatScreenSupport {
    // MARK: Screen access

    /// What the rows on the screen say, from top to bottom.
    static func rowTexts(in root: UIView) -> [String] {
        var cells: [UICollectionViewCell] = []
        func walk(_ view: UIView) {
            if let cell = view as? UICollectionViewCell {
                if isShown(cell) { cells.append(cell) }
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        func top(_ cell: UICollectionViewCell) -> CGFloat { cell.convert(cell.bounds, to: root).minY }
        return cells.sorted { top($0) < top($1) }.flatMap(texts)
    }

    /// Drags the chat by `distance`, up toward older messages when it's
    /// negative, and lets go.
    static func drag(_ screen: Screen, by distance: CGFloat) throws {
        let list = try #require(screen.controller.collectionView)
        list.delegate?.scrollViewWillBeginDragging?(list)
        let top = -list.adjustedContentInset.top
        list.setContentOffset(CGPoint(x: 0, y: max(top, list.contentOffset.y + distance)), animated: false)
        list.delegate?.scrollViewDidScroll?(list)
        list.delegate?.scrollViewDidEndDragging?(list, willDecelerate: false)
    }

    /// Whether the collection view shows `view`. UIKit keeps the cells and
    /// footers it takes off screen as hidden subviews waiting for reuse, and
    /// they still hold what they last drew. Reading those would find rows the
    /// screen no longer has, or miss that a row has gone. A cell must also
    /// have an index path: one without is not part of the list.
    private static func isShown(_ view: UICollectionReusableView) -> Bool {
        guard !view.isHidden else { return false }
        guard let cell = view as? UICollectionViewCell else { return true }
        var ancestor = cell.superview
        while let current = ancestor, !(current is UICollectionView) { ancestor = current.superview }
        guard let list = ancestor as? UICollectionView else { return true }
        return list.indexPath(for: cell) != nil
    }

    private static func texts(in view: UIView) -> [String] {
        guard view.accessibilityIdentifier != TranscriptInFlightRowView.accessibilityIdentifier
        else { return [] }
        var out: [String] = []
        if let label = view as? UILabel, let text = label.text, !text.isEmpty { out.append(text) }
        if let textView = view as? UITextView, let text = textView.text, !text.isEmpty {
            out.append(text)
        }
        for sub in view.subviews { out.append(contentsOf: texts(in: sub)) }
        return out
    }

    /// The words of the reply that is still coming, or nil when none is.
    static func inFlightText(in root: UIView) -> String? {
        var found: String?
        func walk(_ view: UIView) {
            if let reusable = view as? UICollectionReusableView, !isShown(reusable) { return }
            if view.accessibilityIdentifier == TranscriptInFlightRowView.accessibilityIdentifier, view.window != nil, !view.isHidden {
                let text = words(in: view).joined(separator: "\n")
                found = text.isEmpty ? nil : text
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return found
    }

    /// What labels and text views under `view` say, top to bottom.
    static func words(in view: UIView) -> [String] {
        var out: [String] = []
        if let label = view as? UILabel, let text = label.text, !text.isEmpty { out.append(text) }
        if let textView = view as? UITextView, let text = textView.text, !text.isEmpty { out.append(text) }
        for sub in view.subviews where !sub.isHidden { out += words(in: sub) }
        return out
    }

    // MARK: Fixture

    struct Screen {
        let window: UIWindow
        let controller: AlfonChatViewController
    }

    actor SilentSender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(
            _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
        ) async throws -> EnqueueMessageOutcome { .delivered }
    }

    /// A chat with stores of its own. `paced` words come at a reading pace, as
    /// on a phone; without it an answer stands at once.
    static func makeScreen(
        client: any ManagementClient, session: String = UUID().uuidString, sender: any AlfonChatSender = SilentSender(),
        paced: Bool = false, values: ChatLevelsTable.Values? = nil, levelWiring: ChatLevelWiring? = nil,
        store: SentMessageStore? = nil, outbox: MessageOutbox = .shared, copies: ChatListCopies? = nil,
        width: CGFloat = 390, height: CGFloat = 844
    ) throws -> Screen {
        func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
        let controller = AlfonChatViewController(
            agentLabel: "Sable", session: session, sender: sender, client: client, harness: ConversationHarness.chat,
            levelWiring: levelWiring ?? .fixture(values: values ?? ChatTranscriptFixture.everything),
            store: store ?? SentMessageStore(directory: folder()), outbox: outbox,
            copies: copies ?? ChatListCopies(directory: folder()), isForeground: { true }, pacesWords: paced)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, "no window scene to show the chat in")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return Screen(window: window, controller: controller)
    }

    /// The rows that the chat's screen draws for `entries` on the phone that
    /// sent `records` in this chat, without the empty line at the chat's end.
    static func drawnRows(_ entries: [ChatListSample], sent records: [SentMessage]) async throws -> [AlfonChatEntry] {
        let session = UUID().uuidString
        let store = SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for record in records { _ = await store.append(record, forSession: session) }
        let screen = try makeScreen(client: ChatListComputer(entries + [.chat(isWorking: false)]), session: session, store: store)
        defer {
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }
        let chat = screen.controller
        await chat.sentReadTask?.value
        try #require(await eventually { chat.list.hasAnswered && !chat.drawnRows.isEmpty && !chat.isPreparingRows })
        chat.refreshScreen()
        return chat.drawnRows.filter { $0 != ChatFoldApplier.nowLine("") }
    }

    /// Polls until `condition` holds. The wait is long because the full suite
    /// on a busy computer can hold the main thread for seconds; a condition
    /// that holds sooner costs no more than before.
    static func eventually(seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// Shows a controller made by a test or by the fleet coordinator.
    static func mountChat(_ controller: AlfonChatViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }
}

extension ChatTranscriptFixture {
    /// Recorded `queuedSends` receipts as entries of a chat list. The entry's
    /// state says whether a message waits, is unknown or was refused, and its
    /// content keeps the receipt's fields.
    static func waitingSamples(from object: [String: Any], text: String = "") -> [ChatListSample] {
        let receipts = object["queuedSends"] as? [[String: Any]] ?? []
        return receipts.map { receipt in
            let id = receipt["clientMessageId"] as? String ?? ""
            let state: String = switch receipt["state"] as? String {
            case "unsent": "refused"
            case "unknown": "unknown"
            default: "waiting"
            }
            let acceptedAtMs = (receipt["acceptedAtMs"] as? NSNumber)?.intValue ?? 0
            return .waiting(text, id: id, sentAtMs: acceptedAtMs, state: state, receipt)
        }
    }

    /// The receipts above, read through the chat list entry's own decoding.
    static func queuedSends(from object: [String: Any]) -> TranscriptQueuedSends {
        TranscriptQueuedSends(
            entries: ChatListSample.read(waitingSamples(from: object)).compactMap(\.queued),
            truncated: object["queuedSendsTruncated"] as? Bool ?? false)
    }
}

extension ChatScreenSupport {
    /// The rows a real screen draws for `entries` on a computer and `records`
    /// this phone sent, once `condition` holds of the settled screen. `outbox`
    /// holds what is still on its way.
    @MainActor static func drawnRows(
        _ entries: [ChatListSample], sent records: [SentMessage], outbox: MessageOutbox,
        session: String = UUID().uuidString,
        until condition: @MainActor (AlfonChatViewController) -> Bool = { _ in true }
    ) async throws -> [AlfonChatEntry] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SentMessageStore(directory: folder)
        for record in records { _ = await store.append(record, forSession: session) }
        let samples = entries.contains { $0.id == "chat" } ? entries : entries + [.chat(isWorking: false)]
        let screen = try makeScreen(client: ChatListComputer(samples), session: session, store: store, outbox: outbox)
        defer {
            screen.controller.invalidateSessionRoute()
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }
        let chat = screen.controller
        await chat.sentReadTask?.value
        try #require(await eventually {
            guard chat.list.hasAnswered, !chat.isPreparingRows else { return false }
            chat.refreshScreen()
            return !chat.isPreparingRows && condition(chat)
        })
        return chat.drawnRows.filter { $0 != ChatFoldApplier.nowLine("") }
    }
}
