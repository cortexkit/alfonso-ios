import Foundation
import Testing
import SwiftUI
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("instant optimistic send", .serialized)
@MainActor
struct InstantSendTests {
    final class WriteGate: Sendable {
        private let proceed = DispatchSemaphore(value: 0)
        private let entered = AsyncStream<Void>.makeStream()

        func hold(_ store: WrittenStore) async {
            await store.onWriter {
                self.entered.continuation.yield(())
                self.entered.continuation.finish()
                _ = self.proceed.wait(timeout: .now() + 30)
            }
        }
        func waitUntilHeld() async { for await _ in entered.stream { break } }
        func release() { proceed.signal() }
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

@MainActor private final class Foreground { var isOn = true }

struct Screen {
        let controller: AlfonChatViewController
        let rig: SendingRig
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
    nonisolated static let enqueue = "session.enqueue_user_message"

    func screen(session: String, store: SentMessageStore = .scratch(), rig: SendingRig = SendingRig(), rows: Int = 0,
                client: ChatListComputer? = nil, answer: PretendSendingComputer.Answer = .held(then: #"{"ok":true}"#),
                values: ChatLevelsTable.Values = ChatTranscriptFixture.everything,
                copies: ChatListCopies = .scratch,
                preparation: PhotoAttachmentPreparation? = nil) async throws -> Screen {
        let compositions = ChatCompositionCache(savedDrafts: rig.drafts)
        compositions.setDraft("Instant words", for: session, on: "studio")
        rig.studio.chat = client ?? InstantSendTestsHelpers.Client(rows: rows).chat
        rig.studio.answers(Self.enqueue, answer)
        rig.studio.comes(.init(serial: 1, wakesSleeping: true, pieceBytes: 1_048_576, photos: .pieces(maxBytes: 1_048_576)))
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: session))
        let foreground = Foreground()
        let controller = AlfonChatViewController(
            agentLabel: "Instant fixture", session: session, fonso: "mila", client: rig.studio, harness: ConversationHarness.chat,
            levelWiring: .fixture(values: values), store: store, outbox: rig.driver, compositions: compositions, copies: copies,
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
        return Screen(controller: controller, rig: rig, window: window, session: session,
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
        screen.controller.invalidateSessionRoute()
        screen.rig.studio.letGo()
        Task { await screen.rig.driver.stop() }
        screen.controller.viewWillDisappear(false)
        screen.window.isHidden = true
        screen.window.rootViewController = nil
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
            let screen = try await fixture.screen(session: UUID().uuidString, store: store, rows: 500)
            defer { fixture.finish(screen) }
            let gate = WriteGate()
            let writing = Task { await gate.hold(screen.rig.store) }
            defer { gate.release() }
            await gate.waitUntilHeld()
            fixture.sendButton(in: screen.controller)?.sendActions(for: .touchUpInside)
            #expect(screen.field.text.isEmpty)
            #expect(screen.controller.draft.isEmpty)
            #expect(await fixture.eventually { fixture.bubble(in: screen)?.text == "Instant words" })
            #expect(screen.rig.studio.asked(InstantSendTests.enqueue).isEmpty)
            gate.release()
            await writing.value
            try #require(await fixture.eventually { screen.rig.studio.asked(InstantSendTests.enqueue).count == 1 })
            #expect(fixture.bubble(in: screen)?.text == "Instant words")
            #expect(await fixture.eventually { screen.field.isEditable })
        }
    }


    /// In a long chat a send costs one row, drawn at the height it was
    /// measured at. Every other row stays as it is, and nothing is drawn again
    /// while the message is saved.
    @Test(arguments: [false, true]) func sendAppendsOnePremeasuredRowToLongTranscript(withPhoto: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)
        let screen = try await screen(session: UUID().uuidString, store: store, rows: 1_000)
        defer { finish(screen) }
        screen.rig.studio.answers("upload.begin", .held(then: "{}"))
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
        let gate = WriteGate()
        let writing = Task { await gate.hold(screen.rig.store) }
        defer { gate.release() }
        await gate.waitUntilHeld()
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

        if !withPhoto {
            #expect(list.tailSnapshotsForTesting == tailSnapshots + 1)
        }
        // The empty last row goes back under the sent row unchanged, so it
        // keeps its cell instead of being drawn again.
        #expect(reloaded.allSatisfy { $0.isDisjoint(with: ids) })
        gate.release()
        await writing.value
        let operation = withPhoto ? "upload.begin" : Self.enqueue
        #expect(await eventually { screen.rig.studio.asked(operation).count == 1 })
        await submission?.value
    }

    @Test func clearingMultilineDraftDoesOneComposerPassInTheTap() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory), rows: 16)
        defer { finish(screen) }
        screen.field.insertText("\nOne more line\nAnd another one")
        screen.window.layoutIfNeeded()
        let composer = screen.controller.composer
        let updatesBefore = composer.updatesForTesting

        let submission = screen.controller.submitForTesting()

        #expect(composer.updatesForTesting == updatesBefore + 1)
        #expect(screen.field.text.isEmpty)
        #expect(await eventually { bubble(in: screen)?.text.contains("And another one") == true })
        #expect(await eventually { screen.rig.studio.asked(Self.enqueue).count == 1 })
        await submission?.value
    }

    @Test func photoBubbleUsesChipImageWhilePreparationIsHeld() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = PhotoGate()
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory),
            preparation: { _, _, _ in await gate.prepare() })
        defer { finish(screen) }
        screen.rig.studio.answers("upload.begin", .body(#"{"upload_id":"photo","chunk_bytes":2,"destination":"prompt"}"#))
        screen.rig.studio.answers("upload.chunk", .body(#"{"committed":2}"#))
        screen.rig.studio.answers("upload.finish", .body(#"{"attachment_id":"photo","size":2}"#))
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
        #expect(screen.rig.studio.asked(Self.enqueue).isEmpty)
        #expect(screen.rig.studio.asked("upload.begin").isEmpty)
        await gate.release(MessageAttachment(mime: "image/jpeg", filename: "image.jpg", data: Data([1, 2])))
        try #require(await eventually { screen.rig.studio.asked(Self.enqueue).count == 1 })
        #expect(screen.rig.studio.asked("upload.chunk").map(\.piece) == [Data([1, 2])])
        await submit?.value
    }

    @Test func failedPhotoPreparationRetractsBubbleAndRestoresChipAndDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SentMessageStore(directory: directory)
        let gate = PhotoGate()
        let screen = try await screen(session: UUID().uuidString, store: store,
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
        #expect(screen.rig.studio.asked(Self.enqueue).isEmpty)
        #expect(screen.rig.driver.messages().isEmpty)
        #expect(await store.messages(forSession: screen.session).isEmpty)
    }

}

extension InstantSendTests {
    /// After a send, its words and attachments never come back into the
    /// composer by themselves, and its bubble stays, also before the chat's
    /// list has the message. One that wasn't delivered is marked, and stays
    /// until the reader edits or deletes it or the outbox gets it through.
    @Test(arguments: ["delivered", "refused", "unknown"])
    func sendOutcomesKeepTheMessageOnScreen(_ scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = UUID().uuidString
        let answer: PretendSendingComputer.Answer
        switch scenario {
        case "refused": answer = .refused("session_released")
        case "unknown": answer = .lost
        default: answer = .body(#"{"ok":true}"#)
        }
        let screen = try await screen(session: session, store: SentMessageStore(directory: directory), answer: answer)
        defer { finish(screen) }
        let submit = try #require(screen.controller.submitForTesting())
        let id = try #require(screen.controller.sentMessages.last?.id)
        await submit.value
        if scenario == "unknown" { try await screen.rig.showsWaits(after: Self.enqueue) }
        try #require(await eventually {
            let state = screen.rig.driver.message(id)?.state
            switch (scenario, state) {
            case ("delivered", .taken?), ("refused", .stopped?), ("unknown", .waiting(_, _, true)?): return true
            default: return false
            }
        })
        #expect(screen.field.text == "", "the words came back into the composer")
        #expect(await eventually {
            screen.controller.drawnRows.filter { $0.id == AlfonChatEntry.sentID(id) }.count == 1
                && bubble(in: screen)?.text == "Instant words"
        })
        screen.field.text = "Next draft"
        screen.controller.textViewDidChange(screen.field)
        #expect(await eventually {
            screen.field.isEditable && self.sendButton(in: screen.controller)?.isEnabled == true
        }, "the composer did not reset after \(scenario)")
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
        await store.keep(old, forSession: session)
        let screen = try await screen(session: session, store: store, rows: 30)
        defer { finish(screen) }
        await screen.controller.own.reading?.value
        #expect(await store.messages(forSession: session).map(\.id) == [old.id])
        screen.controller.refreshScreen()
        #expect(!screen.controller.drawnRows.contains { $0.id == AlfonChatEntry.sentID(old.id) })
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
    @Test func connectionReadoutShowsLatestSendLatency() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let screen = try await screen(session: UUID().uuidString,
            store: SentMessageStore(directory: directory))
        defer { finish(screen) }
        #expect(screen.diagnostic.latest == nil)
        sendButton(in: screen.controller)?.sendActions(for: .touchUpInside)
        let measured = await eventually {
            screen.diagnostic.latest?.milliseconds != nil
        }
        try #require(measured)
        let sample = try #require(screen.diagnostic.latest)
        let milliseconds = try #require(sample.milliseconds)
        #expect(milliseconds >= 0)
        let facts = DiagnosticsLocalFacts.messageSnapshot(send: sample, interval: nil, refusals: [])
        #expect(facts.timeToAppearMilliseconds == .recorded(milliseconds))
        let root = TestFolders.repository
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Diagnostics/DiagnosticsLocalFacts.swift"),
                                encoding: .utf8)
        #expect(source.contains("let send = SendBubbleDiagnostics.shared.latest"),
                "the live Messages and files reader must use the recorded send measurement")
        _ = await eventually { screen.field.isEditable }
    }

    @Test func olderSendCannotOverwriteLatestDiagnostic() {
        let diagnostic = SendBubbleDiagnostics()
        diagnostic.begin(id: "older")
        diagnostic.begin(id: "newer")
        diagnostic.bubbleBecameVisible(id: "older", milliseconds: 800)
        #expect(diagnostic.latest == SendBubbleDiagnostics.Sample(id: "newer"))
        diagnostic.bubbleBecameVisible(id: "newer", milliseconds: 4)
        #expect(diagnostic.latest?.milliseconds == 4)
    }
}

extension InstantSendTests {
    @Test func reopenedControllersShareTheSameStoreForSentPreviews() async throws {
        let session = "shared-default-\(UUID().uuidString)"
        let client = InstantSendTestsHelpers.Client(rows: 0)
        let (first, reopened, route, transcript) = withIsolatedChatStores {
            let first = AlfonChatViewController(agentLabel: "First screen", session: session,
                client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
            let reopened = AlfonChatViewController(agentLabel: "Reopened screen", session: session,
                client: client, harness: ConversationHarness.chat, levelWiring: .fixture())
            let route = ConversationScreenController(label: "Route", session: session, client: client, levelWiring: .fixture())
            let transcript = WorkTranscriptViewController.make(
                route: .init(computerKey: nil, harness: ConversationHarness.chat, session: session, title: "Read only"),
                client: SharedStoreTranscriptClient(), levelWiring: .fixture(), pushPeerThread: { _ in })
            return (first, reopened, route, transcript)
        }
        let readOnly = try #require(transcript as? ConversationScreenController)
        let original = SentMessage(text: "First screen's message", sentAt: Date(timeIntervalSince1970: 1))
        let newer = SentMessage(text: "Reopened screen's message", sentAt: Date(timeIntervalSince1970: 2))
        await reopened.store.keep(newer, forSession: session)
        await first.store.keep(original, forSession: session)
        for chat in [route.chat, readOnly.chat] {
            #expect(chat.store === first.store)
            #expect(await chat.store.messages(forSession: session).map(\.id) == [original.id, newer.id])
        }
    }
}
