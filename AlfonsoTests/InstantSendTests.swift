import CryptoKit
import Foundation
import Testing
import SwiftUI
import UIKit

@testable import Alfonso

@Suite("instant optimistic send", .serialized)
@MainActor
struct InstantSendTests {
    actor Sender: AlfonChatSender {
        private var continuation: CheckedContinuation<EnqueueMessageOutcome, Never>?
        private(set) var calls = 0
        private(set) var persistedBeforeSend = false
        private(set) var attachments: [MessageAttachment] = []
        let directory: URL?
        let session: String?
        let error: ManagementCallError?
        init(directory: URL? = nil, session: String? = nil, error: ManagementCallError? = nil) {
            self.directory = directory; self.session = session; self.error = error
        }
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment],
                  clientMessageID _: String) async throws -> EnqueueMessageOutcome {
            if let directory, let session {
                // A fresh actor observes disk, not the sending actor's cache.
                persistedBeforeSend = await SentMessageStore(directory: directory)
                    .messages(forSession: session).contains { $0.text == message }
            }
            self.attachments = attachments
            calls += 1
            let outcome = await withCheckedContinuation { continuation = $0 }
            if let error { throw error }
            return outcome
        }
        func finish(_ outcome: EnqueueMessageOutcome = .notAuthorized) {
            continuation?.resume(returning: outcome); continuation = nil
        }
    }

    actor Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var started = false
        func wait() async {
            started = true
            await withCheckedContinuation { continuation = $0 }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    actor PhotoGate {
        private var continuation: CheckedContinuation<MessageAttachment?, Never>?
        private(set) var started = false
        func prepare() async -> MessageAttachment? {
            started = true
            return await withCheckedContinuation { continuation = $0 }
        }
        func release(_ result: MessageAttachment?) { continuation?.resume(returning: result); continuation = nil }
    }

    /// A computer whose chat holds `rows` replies and nothing else.
    struct Client: ManagementClient {
        let chat: ChatListComputer

        init(rows: Int) {
            chat = ChatListComputer((0..<rows).map {
                .passage("Transcript row \($0) with some readable words.", message: $0 + 1)
            } + [.chat(isWorking: false)], atOnce: max(30, rows))
        }

        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try await chat.call(method: method, params: params)
        }
        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            try await chat.watch(method: method, params: params)
        }
    }

    @MainActor private final class Foreground { var isOn = true }

    struct Screen {
        let controller: AlfonChatViewController
        /// The screen's own outbox, so a message these tests leave unsent is
        /// never left in the shared one.
        let outbox: MessageOutbox
        let window: UIWindow
        let session: String
        let field: ComposerTextField
        let collection: TranscriptCollectionView
        let diagnostic: SendBubbleDiagnostics
    }

    func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await predicate()
    }

    func descendant<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }

    /// The chat's screen with "Instant words" in its message field, once it has
    /// drawn what the computer holds. The cloud that says that the Fonso
    /// thinks stays away: it moves the chat too, and has tests of its own.
    func screen(session: String, store: SentMessageStore, sender: any AlfonChatSender, rows: Int = 0,
                client: (any ManagementClient)? = nil,
                values: ChatLevelsTable.Values = ChatTranscriptFixture.everything,
                copies: ChatListCopies = .scratch,
                preparation: PhotoAttachmentPreparation? = nil) async throws -> Screen {
        ChatCompositionCache.shared.setDraft("Instant words", for: session)
        let outbox = MessageOutbox(retryInterval: .seconds(3600))
        let foreground = Foreground()
        let controller = AlfonChatViewController(
            agentLabel: "Instant fixture", session: session, sender: sender,
            client: client ?? Client(rows: rows), harness: ConversationHarness.chat,
            levelWiring: .fixture(values: values), store: store, outbox: outbox, copies: copies,
            photoPreparation: preparation ?? { data, filename, capability in
                await Task.detached { AttachmentPreparer.prepare(data: data, filename: filename, capability: capability) }.value
            }, isForeground: { foreground.isOn }, pacesWords: false)
        let diagnostic = SendBubbleDiagnostics()
        controller.sendBubbleDiagnostic = diagnostic
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewDidAppear(false)
        let ready = await eventually {
            controller.isReadyForSubmitTesting && !controller.isPreparingRows
                && controller.drawnRows.isEmpty == controller.list.drawing.rows.isEmpty
                && self.descendant(ScreenComposerContainer.self, in: controller.composerSearchRoot)?
                .subviews.isEmpty == false
                && self.descendant(ComposerTextField.self, in: controller.composerSearchRoot)?.isEditable == true
                && self.sendButton(in: controller)?.isEnabled == true
        }
        try #require(ready)
        foreground.isOn = false
        controller.updateThinkingVisibility()
        window.layoutIfNeeded()
        return Screen(controller: controller, outbox: outbox, window: window, session: session,
                      field: try #require(descendant(ComposerTextField.self, in: controller.composerSearchRoot)),
                      collection: try #require(descendant(TranscriptCollectionView.self, in: window)),
                      diagnostic: diagnostic)
    }

    func sendButton(in controller: AlfonChatViewController) -> UIButton? {
        func walk(_ root: UIView) -> UIButton? {
            if root.accessibilityIdentifier == "message-composer-send" { return root as? UIButton }
            for child in root.subviews { if let found = walk(child) { return found } }
            return nil
        }
        return walk(controller.composerSearchRoot)
    }

    func finish(_ screen: Screen) {
        screen.outbox.stop()
        screen.controller.viewWillDisappear(false)
        screen.window.isHidden = true
        screen.window.rootViewController = nil
        ChatCompositionCache.shared.removeComposition(for: screen.session)
    }

    func bubble(in screen: Screen) -> UserMessageBubbleView? {
        guard !screen.collection.isHidden else { return nil }
        screen.window.layoutIfNeeded()
        return descendant(UserMessageBubbleView.self, in: screen.collection)
    }

    func photo() -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: format).image {
            UIColor.orange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
    }

    func seedStore(directory: URL, session: String, count: Int = 3) throws {
        let preview = try #require(photo().jpegData(compressionQuality: 0.7))
        let records = (0..<count).map { index in
            var record = SentMessage(text: "Saved message \(index)", sentAt: Date().addingTimeInterval(-3600 + Double(index)),
                        attachments: index == count - 1 ? [SentAttachment(filename: "image.jpg", mime: "image/jpeg",
                            encodedByteCount: 100_000, thumbnail: preview)] : [])
            record.deliveredAt = Date()
            return record
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = SHA256.hash(data: Data(session.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        try data.write(to: directory.appendingPathComponent(name + ".json"))
    }
}

extension InstantSendTests {
    private struct SharedStoreTranscriptClient: ModuleRoutingClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data { Data() }
        func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { Data() }
        func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
        }
        func isOperationAvailable(_ method: String, module: String) async -> Bool { false }
    }

    @Suite("draw before await", .serialized)
    @MainActor
    struct DrawBeforeAwaitTests {
        @Test func bubbleAndEmptyComposerPrecedeHeldPersistence() async throws {
            let fixture = InstantSendTests()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = SentMessageStore(directory: directory)
            let sender = Sender()
            let screen = try await fixture.screen(session: UUID().uuidString, store: store, sender: sender, rows: 500)
            defer { fixture.finish(screen) }
            let gate = Gate()
            await store.holdAppend { await gate.wait() }
            fixture.sendButton(in: screen.controller)?.sendActions(for: .touchUpInside)
            #expect(screen.field.text.isEmpty)
            #expect(ChatCompositionCache.shared.composition(for: screen.session).draft.isEmpty)
            #expect(await fixture.eventually { fixture.bubble(in: screen)?.text == "Instant words" })
            #expect(await sender.calls == 0)
            let blocked = await fixture.eventually { await gate.started }
            #expect(blocked)
            #expect(await fixture.eventually { fixture.bubble(in: screen)?.text == "Instant words" })
            #expect(await sender.calls == 0)
            await gate.release()
            _ = await fixture.eventually { await sender.calls == 1 }
            #expect(fixture.bubble(in: screen)?.text == "Instant words")
            await sender.finish()
            #expect(await fixture.eventually { screen.field.isEditable })
        }
    }

    @Suite("persist before dispatch", .serialized)
    @MainActor
    struct PersistBeforeDispatchTests {
        @Test func durableRecordExistsWhenSenderIsEntered() async throws {
            let fixture = InstantSendTests()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let session = UUID().uuidString
            let sender = Sender(directory: directory, session: session)
            let screen = try await fixture.screen(session: session,
                store: SentMessageStore(directory: directory), sender: sender)
            defer { fixture.finish(screen) }
            let submit = screen.controller.submitForTesting()
            let entered = await fixture.eventually { await sender.calls == 1 }
            #expect(entered)
            #expect(await sender.persistedBeforeSend)
            await sender.finish()
            await submit?.value
        }
    }

    /// In a long chat a send costs one row, drawn at the height it was
    /// measured at. Every other row stays as it is, and nothing is drawn again
    /// while the message is saved.
    @Test(arguments: [false, true]) func sendAppendsOnePremeasuredRowToLongTranscript(withPhoto: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sender = Sender()
        let store = SentMessageStore(directory: directory)
        let screen = try await screen(session: UUID().uuidString, store: store, sender: sender, rows: 1_000)
        defer { finish(screen) }
        let chat = screen.controller
        if withPhoto {
            let image = try #require(photo().pngData())
            _ = chat.stagePickedPhotoData(image, filename: "sample.png")
            try #require(await eventually { chat.stagedAttachments.first?.preparedAttachment != nil })
        }
        chat.renderWindow = TranscriptRenderWindow.everything
        chat.refreshScreen()
        screen.window.layoutIfNeeded()
        let list = try #require(chat.collectionController)
        try #require(await eventually {
            list.drawnEntriesForTesting.count >= 1_000 && list.isOlderPagingSettledForTesting && !chat.isPreparingRows
        })
        let ids = list.drawnEntriesForTesting.map(\.id)
        let heights = list.drawnHeightsForTesting
        let tailSnapshots = list.tailSnapshotsForTesting
        // The chat ends with the empty line that keeps the working line's room.
        try #require(ids.last == ChatFoldApplier.nowLine("").id)

        var reloaded: [Set<String>] = []
        list.didReloadTranscriptEntriesForTesting = { reloaded.append($0) }
        defer { list.didReloadTranscriptEntriesForTesting = nil }
        let gate = Gate()
        await store.holdAppend { await gate.wait() }
        defer { Task { await gate.release() } }
        let submission = chat.submitForTesting()

        #expect(screen.field.text.isEmpty)
        try #require(await eventually { list.drawnEntriesForTesting.count == ids.count + 1 })
        // The sent row goes in above the room, which stays the chat's last row.
        let sentIndex = ids.count - 1
        let drawn = list.drawnEntriesForTesting.map(\.id)
        #expect(Array(drawn[..<sentIndex]) == Array(ids.dropLast()) && drawn.last == ids.last)
        let drawnHeights = list.drawnHeightsForTesting
        #expect(Array(drawnHeights[..<sentIndex]) == Array(heights.dropLast()) && drawnHeights.last == heights.last)
        let cachedHeight = drawnHeights[sentIndex]
        #expect(cachedHeight != nil)
        #expect(bubble(in: screen)?.text == "Instant words")
        let cellHeight = screen.collection.layoutAttributesForItem(at: IndexPath(item: sentIndex, section: 0))?.frame.height
        #expect(cellHeight == cachedHeight)

        // The row is drawn before the submission's save starts, and the gate
        // only holds a save that has started.
        try #require(await eventually { await gate.started })
        if !withPhoto {
            #expect(list.tailSnapshotsForTesting == tailSnapshots + 1)
        }
        // The empty last row goes back under the sent row unchanged, so it
        // keeps its cell instead of being drawn again.
        #expect(reloaded.allSatisfy { $0.isDisjoint(with: ids) })
        await gate.release()
        #expect(await eventually { await sender.calls == 1 })
        await sender.finish()
        await submission?.value
    }

    @Test func clearingMultilineDraftDoesOneComposerPassInTheTap() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sender = Sender()
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), sender: sender, rows: 16)
        defer { finish(screen) }
        screen.field.insertText("\nOne more line\nAnd another one")
        screen.window.layoutIfNeeded()
        let composer = screen.controller.composer
        let updatesBefore = composer.updatesForTesting

        let submission = screen.controller.submitForTesting()

        #expect(composer.updatesForTesting == updatesBefore + 1)
        #expect(screen.field.text.isEmpty)
        #expect(await eventually { bubble(in: screen)?.text.contains("And another one") == true })
        #expect(await eventually { await sender.calls == 1 })
        await sender.finish()
        await submission?.value
    }

    @Test func photoBubbleUsesChipImageWhilePreparationIsHeld() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sender = Sender()
        let gate = PhotoGate()
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), sender: sender,
            preparation: { _, _, _ in await gate.prepare() })
        defer { finish(screen) }
        let image = photo()
        let data = try #require(image.pngData())
        screen.controller.stageGridPhotos([PhotoGridPick(
            identifier: "selected-photo", image: image, isDegraded: false,
            loadFullImage: { PhotoGridFullImage(data: data, filename: "image.png") })])
        let ready = await eventually { await gate.started }
        try #require(ready)
        let submit = screen.controller.submitForTesting()
        #expect(screen.field.text.isEmpty)
        #expect(descendant(AttachmentTrayChip.self, in: screen.controller.composerSearchRoot) == nil)
        #expect(await eventually { bubble(in: screen)?.text == "Instant words" })
        #expect(descendant(UIImageView.self, in: screen.collection)?.image === image)
        #expect(await sender.calls == 0)
        await gate.release(MessageAttachment(mime: "image/jpeg", filename: "image.jpg", data: Data([1, 2])))
        _ = await eventually { await sender.calls == 1 }
        #expect(await sender.attachments.count == 1)
        await sender.finish()
        await submit?.value
    }

    @Test func failedPhotoPreparationRetractsBubbleAndRestoresChipAndDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)
        let sender = Sender()
        let gate = PhotoGate()
        let screen = try await screen(session: UUID().uuidString, store: store, sender: sender,
            preparation: { _, _, _ in await gate.prepare() })
        defer { finish(screen) }
        screen.controller.stagePickedPhotoData(try #require(photo().pngData()))
        let ready = await eventually { await gate.started }
        try #require(ready)
        let originalChip = try #require(descendant(AttachmentTrayChip.self, in: screen.controller.composerSearchRoot))
        let submit = screen.controller.submitForTesting()
        #expect(await eventually { bubble(in: screen)?.text == "Instant words" })
        await gate.release(nil)
        await submit?.value
        #expect(await eventually { bubble(in: screen) == nil })
        #expect(screen.field.text == "Instant words")
        let restored = try #require(descendant(AttachmentTrayChip.self, in: screen.controller.composerSearchRoot))
        #expect(restored.attachment.id == originalChip.attachment.id)
        #expect(restored.attachment.preparation == .failed)
        #expect(restored.detail == "Could not prepare")
        #expect(await sender.calls == 0)
        #expect(await store.messages(forSession: screen.session).isEmpty)
    }

    @Test func storeDecodesOnceAcrossReadsAndMutations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        try seedStore(directory: directory, session: session)
        let store = SentMessageStore(directory: directory)
        #expect(await store.messages(forSession: session).count == 3)
        let first = SentMessage(text: "first")
        _ = await store.append(first, forSession: session)
        _ = await store.append(SentMessage(text: "second"), forSession: session)
        _ = await store.markDelivered(id: first.id, forSession: session)
        _ = await store.remove(id: first.id, forSession: session)
        _ = await store.messages(forSession: session)
        #expect(await store.decodePasses[session] == 1)
        let reopened = SentMessageStore(directory: directory)
        let messages = await reopened.messages(forSession: session)
        #expect(messages.count == 4)
        #expect(messages.last?.text == "second")
        #expect(await reopened.decodePasses[session] == 1)
    }

    @Test func appendingAtTheRecordLimitEvictsOnlyTheOldest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        try seedStore(directory: directory, session: session, count: 200)
        let store = SentMessageStore(directory: directory)
        _ = await store.append(SentMessage(text: "newest"), forSession: session)
        let messages = await SentMessageStore(directory: directory).messages(forSession: session)
        #expect(messages.count == 200)
        #expect(messages.first?.text == "Saved message 1")
        #expect(messages.last?.text == "newest")
    }
}

extension InstantSendTests {
    /// After a send, its words and attachments never come back into the
    /// composer by themselves, and its bubble stays, also before the chat's
    /// list has the message. One that wasn't delivered is marked, and stays
    /// until the reader edits or deletes it or the outbox gets it through.
    @Test(arguments: ["delivered", "refused", "notEnqueued", "unknown"])
    func sendOutcomesKeepTheMessageOnScreen(_ scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        let attachment = MessageAttachment(mime: "image/jpeg", filename: "selected.jpg", data: Data([1]))
        ChatCompositionCache.shared.setAttachments([attachment], for: session)
        let error: ManagementCallError?
        switch scenario {
        case "notEnqueued": error = ManagementCallError(message: "refused", code: "invalid_request")
        case "unknown": error = ManagementCallError(message: "connection lost")
        default: error = nil
        }
        let sender = Sender(error: error)
        let screen = try await screen(session: session, store: SentMessageStore(directory: directory), sender: sender)
        defer { finish(screen) }
        let submit = screen.controller.submitForTesting()
        #expect(await eventually { bubble(in: screen)?.text == "Instant words" })
        let entered = await eventually { await sender.calls == 1 }
        #expect(entered)
        await sender.finish(scenario == "delivered" ? .delivered : .notAuthorized)
        await submit?.value
        #expect(screen.field.text == "", "the words came back into the composer")
        #expect(descendant(AttachmentTrayChip.self, in: screen.controller.composerSearchRoot) == nil,
                "the attachment came back into the composer")
        let saved: @MainActor () async -> [SentMessage] = {
            await SentMessageStore(directory: directory).messages(forSession: session)
        }
        let record = try #require(await saved().first, "the message's record was dropped")
        if scenario == "delivered" {
            #expect(await eventually { await saved().first?.deliveredAt != nil })
        } else {
            #expect(await eventually { screen.outbox.visibleProblem(for: record.id) != nil },
                    "a message that didn't get through was not marked")
            #expect(await saved().first?.deliveredAt == nil)
        }
        #expect(screen.controller.drawnRows.filter { $0.id == AlfonChatEntry.sentID(record.id) }.count == 1)
        #expect(bubble(in: screen)?.text == "Instant words")
        screen.field.text = "Next draft"
        screen.controller.textViewDidChange(screen.field)
        #expect(await eventually {
            screen.field.isEditable && self.sendButton(in: screen.controller)?.isEnabled == true
        }, "the composer did not reset after \(scenario)")
    }

    /// From the tap until the Fonso has answered it, a message is one row that
    /// never goes away: drawn from this phone's record at first, then waiting
    /// in the chat's list, then at its place in the chat. When the answer to
    /// the send was lost, the message is marked only until the list shows that
    /// it arrived.
    @Test(arguments: [false, true])
    func aSentMessageIsOneRowUntilItHasItsPlace(answerIsLost: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client(rows: 3)
        let computer = client.chat
        let sender = Sender(error: answerIsLost ? ManagementCallError(message: "connection lost") : nil)
        let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                      sender: sender, client: client)
        defer { finish(screen) }
        let chat = screen.controller
        let submission = chat.submitForTesting()
        let id = try #require(chat.sentMessages.last?.id)
        let row = AlfonChatEntry.sentID(id)
        try #require(await eventually { chat.drawnRows.contains { $0.id == row } })
        var drawings: [[String]] = []
        chat.onTranscriptRedrawForTesting = { [weak chat] in
            guard let chat else { return }
            drawings.append(chat.drawnRows.map(\.id))
        }
        defer { chat.onTranscriptRedrawForTesting = nil }

        try #require(await eventually { await sender.calls == 1 })
        await sender.finish(.delivered)
        await submission?.value
        if answerIsLost { try #require(await eventually { screen.outbox.visibleProblem(for: id) != nil }) }
        computer.put(.waiting("Instant words", id: id), .chat(isWorking: true))
        try #require(await eventually { chat.waitingEntries[id] != nil })
        #expect(await eventually {
            guard case .sent(let record)? = chat.drawnRows.first(where: { $0.id == row }) else { return false }
            return record.outboxStanding?.problem == nil && screen.outbox.visibleProblem(for: id) == nil
        }, "a message that arrived still says that it may not have")
        #expect(bubble(in: screen)?.text == "Instant words")
        computer.store(id, message: 4)
        computer.put(.passage("Here is the answer.", message: 5), .chat(isWorking: false))
        try #require(await eventually { chat.drawnRows.contains { $0.id == "e:passage:m5#0" } })
        #expect(bubble(in: screen)?.text == "Instant words")
        #expect(chat.drawnRows.map(\.id).filter { $0 == row || $0.hasPrefix("e:passage:") }
                == ["e:passage:m1#0", "e:passage:m2#0", "e:passage:m3#0", row, "e:passage:m5#0"])
        #expect(drawings.allSatisfy { rows in rows.filter { $0 == row }.count == 1 }, "the message went away or stood twice")
    }

    /// The computer has the message, but the copy of the chat that this phone
    /// keeps is from before it. Somebody who opens the chat again sees what
    /// they wrote while the computer hasn't answered yet.
    @Test func aDeliveredMessageStandsInAChatThatIsOpenedAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        let store = SentMessageStore(directory: directory)
        let copies = ChatListCopies.scratch
        let conversation: [ChatListSample] = [
            .person("How is the build?", message: 1), .passage("All tests pass.", message: 2), .chat(isWorking: false),
        ]
        let first = try ChatScreenSupport.makeScreen(client: ChatListComputer(conversation), session: session,
                                                     store: store, copies: copies)
        try #require(await eventually { first.controller.drawnRows.contains { $0.id == "e:passage:m2#0" } })
        first.controller.viewWillDisappear(false)
        first.window.rootViewController = nil
        first.controller.viewDidDisappear(false)
        first.window.isHidden = true
        first.controller.list.close()
        let kept = ChatListCopies.Key(computer: nil, harness: ConversationHarness.chat, session: session)
        try #require(await eventually { await copies.has(kept) })
        // The outbox gets it through while no screen shows the chat.
        let sentAt = Date(timeIntervalSince1970: 1_797_940_860)
        let record = SentMessage(text: "And the release?", sentAt: sentAt)
        _ = await store.append(record, forSession: session)
        _ = await store.markDelivered(id: record.id, forSession: session)

        let silent = ChatListComputer(conversation)
        silent.refuse("runner_unavailable")
        let second = try ChatScreenSupport.makeScreen(client: silent, session: session, store: store, copies: copies)
        defer { second.window.isHidden = true }
        try #require(await eventually { second.controller.drawnRows.contains { $0.id == "e:passage:m2#0" } })
        await second.controller.sentReadTask?.value
        #expect(await eventually {
            second.controller.drawnRows.filter { $0.id == AlfonChatEntry.sentID(record.id) }.count == 1
        }, "a message that was delivered is missing until the computer answers")
    }

    /// Nothing says of an old record whether its message arrived. It's from
    /// long before anything the screen holds, so it must not stand at the
    /// chat's end as if it had just been written.
    @Test func anOldRecordWithoutAnAnswerDoesNotStandAtTheChatsEnd() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        let store = SentMessageStore(directory: directory)
        let old = SentMessage(text: "Earlier send", sentAt: Date(timeIntervalSince1970: 1_700_000_000))
        _ = await store.append(old, forSession: session)
        let screen = try await screen(session: session, store: store, sender: Sender(), rows: 30)
        defer { finish(screen) }
        await screen.controller.sentReadTask?.value
        #expect(screen.controller.sentMessages.map(\.id) == [old.id])
        screen.controller.refreshScreen()
        #expect(!screen.controller.drawnRows.contains { $0.id == AlfonChatEntry.sentID(old.id) })
    }

    @Test func failedLocalWriteDoesNotRefuseTransport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a directory".utf8).write(to: directory)
        let sender = Sender()
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), sender: sender)
        defer { finish(screen) }
        let submit = screen.controller.submitForTesting()
        let entered = await eventually { await sender.calls == 1 }
        #expect(entered)
        await sender.finish(.delivered)
        await submit?.value
        #expect(screen.field.text.isEmpty)
    }

    @Test func chipDisplayImageIsTransientInPersistedAttachments() throws {
        var attachment = SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 0, thumbnail: nil)
        attachment.displayImage = photo()
        let data = try JSONEncoder().encode(attachment)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["filename", "mime", "encodedByteCount"])
        let decoded = try JSONDecoder().decode(SentAttachment.self, from: data)
        #expect(decoded.displayImage == nil)
        #expect(decoded.filename == attachment.filename)
    }
}

extension InstantSendTests {
    @Test func connectionReadoutShowsLatestSendLatencyAndStoreSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sender = Sender()
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), sender: sender)
        defer { finish(screen) }
        #expect(screen.diagnostic.latest == nil)
        sendButton(in: screen.controller)?.sendActions(for: .touchUpInside)
        let measured = await eventually {
            screen.diagnostic.latest?.milliseconds != nil && screen.diagnostic.latest?.storeBytes != nil
        }
        try #require(measured)
        let sample = try #require(screen.diagnostic.latest)
        #expect(try #require(sample.milliseconds) >= 0)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil).first)
        let bytes = try Data(contentsOf: file).count
        #expect(sample.storeBytes == bytes)
        let facts = DiagnosticsLocalFacts.messageSnapshot(send: sample, interval: nil, refusals: [])
        let milliseconds = try #require(sample.milliseconds)
        #expect(facts.timeToAppearMilliseconds == .recorded(milliseconds))
        #expect(facts.sendHistoryBytes == .recorded(bytes))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Diagnostics/DiagnosticsLocalFacts.swift"),
                                encoding: .utf8)
        #expect(source.contains("let send = SendBubbleDiagnostics.shared.latest"),
                "the live Messages and files reader must use the recorded send measurement")
        await sender.finish()
        _ = await eventually { screen.field.isEditable }
    }

    @Test func olderSendCannotOverwriteLatestDiagnostic() {
        let diagnostic = SendBubbleDiagnostics()
        diagnostic.begin(id: "older")
        diagnostic.begin(id: "newer")
        diagnostic.bubbleBecameVisible(id: "older", milliseconds: 800)
        diagnostic.recordStoreSize(id: "older", bytes: 3000)
        #expect(diagnostic.latest == SendBubbleDiagnostics.Sample(id: "newer"))
        diagnostic.bubbleBecameVisible(id: "newer", milliseconds: 4)
        diagnostic.recordStoreSize(id: "newer", bytes: 200)
        #expect(diagnostic.latest?.milliseconds == 4)
        #expect(diagnostic.latest?.storeBytes == 200)
    }
}

extension InstantSendTests {
    @Test func reopenedDefaultControllersRetainBothRecordsAfterLateDelivery() async throws {
        let session = "shared-default-\(UUID().uuidString)"
        let sender = Sender()
        let client = Client(rows: 0)
        let first = AlfonChatViewController(
            agentLabel: "First screen", session: session, sender: sender,
            client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
        let reopened = AlfonChatViewController(
            agentLabel: "Reopened screen", session: session, sender: sender,
            client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
        let route = ConversationScreenController(
            label: "Route", session: session,
            sender: sender, client: client, levelWiring: .fixture())
        let transcript = WorkTranscriptViewController.make(
            route: .init(computerKey: nil, harness: ConversationHarness.chat, session: session, title: "Read only"),
            client: SharedStoreTranscriptClient(), levelWiring: .fixture(), pushPeerThread: { _ in })
        let readOnly = try #require(transcript as? ConversationScreenController)
        #expect(first.sentStoreForTesting === SentMessageStore.shared)
        #expect(reopened.sentStoreForTesting === SentMessageStore.shared)
        #expect(route.chat.sentStoreForTesting === SentMessageStore.shared)
        #expect(readOnly.chat.sentStoreForTesting === SentMessageStore.shared)

        let original = SentMessage(text: "First screen's in-flight message")
        let newer = SentMessage(text: "Reopened screen's message")
        _ = await first.sentStoreForTesting.append(original, forSession: session)
        _ = await reopened.sentStoreForTesting.append(newer, forSession: session)
        // The older screen finishes last, after the reopened screen's append.
        let afterDelivery = await first.sentStoreForTesting.markDelivered(id: original.id, forSession: session)
        #expect(afterDelivery.map(\.id) == [original.id, newer.id])
        #expect(afterDelivery.first?.deliveredAt != nil)
        let onDisk = await SentMessageStore().messages(forSession: session)
        #expect(onDisk.map(\.id) == [original.id, newer.id])
        #expect(onDisk.first?.deliveredAt != nil)
        _ = await first.sentStoreForTesting.remove(id: original.id, forSession: session)
        _ = await reopened.sentStoreForTesting.remove(id: newer.id, forSession: session)
    }
}
