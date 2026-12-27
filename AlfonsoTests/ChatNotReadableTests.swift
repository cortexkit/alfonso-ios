import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ChatNotReadableTests {
    private let sentence = "This chat can't be shown in the app."

    /// Whichever question the computer answers with this refusal, the chat
    /// says the sentence and asks for nothing of the chat again.
    @Test(arguments: Refusal.allCases)
    fileprivate func eachRefusalClosesAllChatReads(_ refusal: Refusal) async throws {
        let fixture = try Fixture()
        let chat = fixture.chat
        defer { fixture.close() }
        try await fixture.open()
        try await fixture.meets(refusal)
        try #require(await ChatScreenSupport.eventually { chat.chatNotReadable })
        #expect(await ChatScreenSupport.eventually { visibleLabels(in: chat.emptyStateView) == [sentence] })
        await chat.sessionStop.detailsReadTaskForTesting?.value
        let asked = fixture.chatReads

        chat.reopenList()
        chat.followList()
        chat.tellListWhatIsInSight()
        await chat.refreshWhileHidden()
        #expect(await !chat.goTo(.message("m1")))
        #expect(await chat.wholeCall(for: Fixture.toolCall) == nil)
        chat.sessionStop.refreshDetails()
        #expect(chat.sessionStop.detailsReadTaskForTesting == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.chatReads == asked)
        #expect(visibleLabels(in: chat.emptyStateView) == [sentence])
    }

    @Test func aRefusedChatLeavesTheScreenAndThePhoneButItsUnsentMessagesStay() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.open()
        let chat = fixture.chat
        try #require(await ChatScreenSupport.eventually { !chat.collectionController.drawnEntriesForTesting.isEmpty })
        try #require(await WatchTestSupport.eventually(seconds: 20) { await fixture.copies.has(fixture.key) })
        let unsent = SentMessage(text: "A message the phone hasn't sent yet.")
        fixture.outbox.enqueue(record: unsent, session: fixture.session, computer: nil, attachments: [],
                                sender: fixture.sender, store: fixture.sentStore, route: .occipital)
        try #require(fixture.outbox.holds(recordID: unsent.id))

        try await fixture.meets(.chat)
        try #require(await ChatScreenSupport.eventually { chat.chatNotReadable })
        #expect(await ChatScreenSupport.eventually { chat.collectionView.isHidden })
        #expect(chat.heldMessages.isEmpty)
        #expect(await ChatScreenSupport.eventually { chat.collectionController.drawnEntriesForTesting.isEmpty })
        #expect(fixture.outbox.holds(recordID: unsent.id))
        #expect(await WatchTestSupport.eventually(seconds: 20) { await !fixture.copies.has(fixture.key) })
        // Nothing that was under way writes it again.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await !fixture.copies.has(fixture.key))
    }

    /// Home brings chats up to date that nobody has open. A copy that stayed
    /// would be shown the next time the chat opens without the computer.
    @Test func aRefusalMetInTheBackgroundRemovesTheKeptChat() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.open()
        try #require(await WatchTestSupport.eventually(seconds: 20) { await fixture.copies.has(fixture.key) })
        fixture.window.rootViewController = nil
        fixture.chat.list.close(keeping: false)

        fixture.computer.refuse(try RefusalSample("05-chat-read").code)
        await ChatListReader.catchUp(
            client: fixture.computer, session: fixture.session, harness: fixture.harness, copies: fixture.copies)
        #expect(await WatchTestSupport.eventually { await !fixture.copies.has(fixture.key) })
    }

    @Test func chatDetailsSharesTheRefusalAndDoesNotStartDiagnosticReadsAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.open()
        let details = DetailsScreen(
            route: DetailsRoute(computerKey: nil, harness: fixture.harness, session: fixture.session,
                agentName: "Ada", tint: .neutral), client: fixture.computer, routeRegistry: fixture.registry,
            sceneState: .foregroundInactive)
        fixture.window.rootViewController = details
        details.loadViewIfNeeded()
        fixture.window.layoutIfNeeded()
        let rendered = TestEvent()
        details.onRefusalRowsPlacedForTesting = { rendered.signal() }
        defer { details.onRefusalRowsPlacedForTesting = nil }
        try await fixture.meets(.details)
        try #require(fixture.chat.chatNotReadable)
        await rendered.wait()
        try #require(visibleLabels(in: details.view).contains(sentence))
        let asked = fixture.chatReads
        details.viewWillAppear(false)
        details.setSceneState(.foregroundActive)
        #expect(!details.isReadingForTesting)
        #expect(fixture.chatReads == asked)
    }

    /// The computer's own reason stands where the app's sentence stands, in the chat and on its Details page. Everything else about the
    /// refusal stays: the chat goes from the screen and from the phone.
    @Test func theComputersReasonTakesThePlaceOfTheSentence() async throws {
        let shared = "This chat doesn’t allow the app to read its messages."
        let fixture = try Fixture()
        defer { fixture.close() }
        try await fixture.open()
        let sample = try RefusalSample("05-chat-read")
        fixture.computer.refuse(sample.code, message: sample.message, detail: sample.detail)
        fixture.computer.loseConnection()
        fixture.chat.reopenList()
        try #require(await ChatScreenSupport.eventually { fixture.chat.chatNotReadable })
        #expect(await ChatScreenSupport.eventually { visibleLabels(in: fixture.chat.emptyStateView) == [shared] })
        #expect(await ChatScreenSupport.eventually { fixture.chat.collectionView.isHidden && fixture.chat.heldMessages.isEmpty })
        #expect(await WatchTestSupport.eventually(seconds: 20) { await !fixture.copies.has(fixture.key) })

        let details = DetailsScreen(
            route: DetailsRoute(computerKey: nil, harness: fixture.harness, session: fixture.session,
                agentName: "Ada", tint: .neutral), client: fixture.computer, routeRegistry: fixture.registry,
            sceneState: .foregroundInactive)
        fixture.window.rootViewController = details
        details.loadViewIfNeeded()
        fixture.window.layoutIfNeeded()
        #expect(await ChatScreenSupport.eventually { visibleLabels(in: details.view).contains(shared) })
        #expect(!visibleLabels(in: details.view).contains(sentence))
    }

    @Test func aFreshScreenCanReadAgain() async throws {
        let first = try Fixture()
        defer { first.close() }
        try await first.open()
        try await first.meets(.chat)
        try #require(await ChatScreenSupport.eventually { first.chat.chatNotReadable })

        first.computer.refuse(nil)
        let reopened = try Fixture(first.computer)
        defer { reopened.close() }
        try await reopened.open()
        #expect(!reopened.chat.chatNotReadable)
    }

    @Test func refusalRendersOnPhoneWithoutTruncatedLabelsInBothAppearances() async throws {
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let fixture = try Fixture()
            defer { fixture.close() }
            fixture.window.overrideUserInterfaceStyle = style
            try await fixture.open()
            try await fixture.meets(.chat)
            try #require(await ChatScreenSupport.eventually { visibleLabels(in: fixture.chat.emptyStateView) == [sentence] })
            fixture.window.layoutIfNeeded()
            #expect(UIKitComparison.truncations(in: fixture.window).isEmpty)
            if let folder = try TestRenders.folder("phone") {
                let capture = try UIKitComparison.capture(fixture.window)
                try capture.png.write(to: folder.appendingPathComponent("\(name).png"))
            }
        }
    }

    private func visibleLabels(in view: UIView) -> [String] {
        guard !view.isHidden else { return [] }
        if let label = view as? UILabel, let text = label.text, !text.isEmpty { return [text] }
        return view.subviews.flatMap { visibleLabels(in: $0) }
    }
}

/// The questions a chat can be refused at.
private enum Refusal: CaseIterable, Sendable {
    /// The chat is asked for again after the connection was lost.
    case chat
    /// The watch that keeps it up to date ends with the refusal.
    case openWatch
    /// Another stretch of it is asked for.
    case stretch
    case details
    /// One whole message, for the page of a call.
    case wholeMessage
}

/// The refusal as the computer wrote it, by the question it answered.
private struct RefusalSample: Decodable {
    let code: String
    let message: String
    let detail: FedJSONValue?

    init(_ name: String) throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-chat-not-readable-v3")
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent(name + ".json")))
    }

    /// The connection throws a module's refusal rather than returning a reply.
    func error(for operation: FedOperation) -> any Error {
        FedManagementClient.moduleSource(for: operation.rawValue).attributing(
            FedFailure.moduleError(code: code, message: message, detail: detail))
    }
}

private struct UnsentFixtureSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        throw UndispatchedCallError(URLError(.notConnectedToInternet))
    }
}

private struct TestEvent: Sendable {
    private let events: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() { (events, continuation) = AsyncStream.makeStream() }

    func signal() { continuation.finish() }

    func wait() async {
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
    }
}

@MainActor
private final class Fixture {
    static let toolCall: AgentToolCall = {
        var call = AgentToolCall(name: "edit", argumentsJSON: "{}", argumentsTruncated: false, outputBytes: nil, index: 0)
        call.messageOrdinal = 1
        return call
    }()

    let session = "ses_head"
    let harness = ConversationHarness.chat
    let computer: ChatListComputer
    let registry = SessionRouteRegistry()
    let chat: AlfonChatViewController
    let window: UIWindow
    let outbox: MessageOutbox
    let sentStore: SentMessageStore
    let copies: ChatListCopies
    let sender = UnsentFixtureSender()
    private let directory: URL

    var key: ChatListCopies.Key { .init(computer: computer.computerID, harness: harness, session: session) }

    /// What the computer was asked about the chat, in order.
    var chatReads: [String] {
        computer.calls.map(\.method).filter {
            ModuleRoutedClient.sessionReadOperations.contains($0) || $0.hasPrefix("usage.")
                || $0 == FedOperation.sessionDataRead.rawValue || $0 == FedOperation.contextCacheWhy.rawValue
        }
    }

    init(_ computer: ChatListComputer? = nil) throws {
        self.computer = computer ?? ChatListComputer([
            .person("Hello", message: 1), .passage("A held row", message: 2), .chat(isWorking: false),
        ])
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("chat-not-readable-\(UUID())")
        copies = ChatListCopies(directory: directory.appendingPathComponent("chats"))
        sentStore = SentMessageStore(directory: directory.appendingPathComponent("sent"))
        outbox = MessageOutbox(persistence: OutboxPersistence(directory: directory.appendingPathComponent("outbox")))
        let binding = SessionRouteBinding(computer: 0, harness: harness, session: session, route: .occipital)
        registry.publish(binding, computerID: nil)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        chat = AlfonChatViewController(agentLabel: "Ada", session: session, sender: sender, client: self.computer,
            harness: harness, levelWiring: .fixture(), store: sentStore, outbox: outbox, copies: copies,
            isForeground: { true }, routeLifetime: binding.lifetime, pacesWords: false)
    }

    func open() async throws {
        window.rootViewController = chat
        window.isHidden = false
        window.layoutIfNeeded()
        let isThere = await ChatScreenSupport.eventually { [chat] in
            chat.list.hasAnswered && chat.heldMessages.contains(where: { $0.text == "A held row" })
        }
        try #require(isThere)
        await chat.sessionStop.detailsReadTaskForTesting?.value
    }

    /// Asks the question that is answered with the refusal.
    func meets(_ refusal: Refusal) async throws {
        let chatRefusal = try RefusalSample("05-chat-read").code
        switch refusal {
        case .chat:
            computer.refuse(chatRefusal)
            computer.loseConnection()
            chat.reopenList()
        case .openWatch:
            computer.endWatches(refusing: chatRefusal)
        case .stretch:
            computer.refuse(chatRefusal)
            #expect(await !chat.goTo(.message("a message far above")))
        case .details:
            let error = try RefusalSample("02-details").error(for: .sessionDetails)
            computer.answer(.sessionDetails) { _ in throw error }
            chat.sessionStop.refreshDetails()
            let read = try #require(chat.sessionStop.detailsReadTaskForTesting)
            await read.value
        case .wholeMessage:
            let error = try RefusalSample("03-exact-read").error(for: .sessionTranscriptPage)
            computer.answer(.sessionTranscriptPage) { _ in throw error }
            #expect(await chat.wholeCall(for: Self.toolCall) == nil)
        }
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        chat.list.close(keeping: false)
        outbox.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}
