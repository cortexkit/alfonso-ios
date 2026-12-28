import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The send effect on a real chat screen, stepped one display frame at a time
/// on the effect's own clock, so every drawn frame can be checked.
extension InstantSendTests {
    /// How many messages the long chat has. The last two ask the person
    /// something.
    private static let longChatLength = 2_002

    private static func longChat() -> ChatListComputer {
        let asks = (longChatLength - 1...longChatLength).map { message -> ChatListSample in
            var ask = ChatListSample.call("ask", message: message, input: ["question": "Approve request \(message)?"])
            ask.raw["simple"] = true
            return ask
        }
        return ChatListComputer((1...longChatLength - 2).map {
            .passage("Transcript row \($0) with some readable words.", message: $0)
        } + asks + [.chat(isWorking: false)], atOnce: longChatLength)
    }

    /// Opens the long chat at a level without the Fonso's work, with all of
    /// its rows drawn and the keyboard up.
    private func openLongChat(_ computer: ChatListComputer, directory: URL, sender: InstantSendTestsHelpers.Sender) async throws -> Screen {
        let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                      sender: sender, client: computer, values: ChatTranscriptFixture.level("conversation"))
        let chat = screen.controller
        chat.renderWindow = TranscriptRenderWindow.everything
        chat.refreshScreen()
        #expect(screen.field.becomeFirstResponder())
        let list = try #require(chat.collectionController)
        try #require(await eventually {
            screen.window.layoutIfNeeded()
            return Self.messageRows(list) == Self.longChatLength && !chat.isPreparingRows
                && list.isOlderPagingSettledForTesting && screen.collection.isAtNewest
        })
        return screen
    }

    /// The sent row is drawn in the frame of the tap, as one row more, and the
    /// chat stays on the screen while the message flies there. So it does when
    /// a reply comes to the chat before the message has landed.
    @Test(arguments: [false, true]) func firstSendKeepsLongChatDrawn(whileAReplyComes: Bool) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let sender = InstantSendTestsHelpers.Sender()
            let computer = Self.longChat()
            let screen = try await openLongChat(computer, directory: directory, sender: sender)
            defer { finish(screen) }
            let chat = screen.controller
            let list = try #require(chat.collectionController)

            try await withSteppedClock(screen.window) { clock in
                SendMorph.holdsLandingForTesting = true
                defer { SendMorph.holdsLandingForTesting = false; SendMorph.heldLandingForTesting = nil }
                let askRows = screen.collection.visibleCells.compactMap { descendant(TranscriptAskCard.self, in: $0) }
                #expect(askRows.count == 2)
                let tails = list.tailSnapshotsForTesting
                try press(screen)
                let flight = chat.sendMorphFlight
                #expect(list.tailSnapshotsForTesting == tails + 1)
                #expect(Self.messageRows(list) == Self.longChatLength + 1)
                #expect(Self.sentRow(list) != nil)

                if whileAReplyComes {
                    let reply = Self.longChatLength + 1
                    computer.put(.passage("Transcript row \(reply) with some readable words.", message: reply))
                    try #require(await eventually { Self.messageRows(list) == reply + 1 })
                }
                try #require(await eventually { bubble(in: screen) != nil })
                let land = try #require(SendMorph.heldLandingForTesting)
                land()

                // Allow the row to lay out before counting the 90 flight frames.
                for _ in 0..<92 {
                    await step(clock, frames: 1)
                    #expect(!screen.collection.isHidden && !screen.collection.visibleCells.isEmpty)
                    let model = screen.collection.convert(screen.collection.bounds, to: chat.view)
                    let presented = SendMorph.presentedFrame(of: screen.collection, in: chat.view)
                    #expect(presented.intersects(model), "the collection's drawing remains in the viewport")
                }
                let visibleAskRows = screen.collection.visibleCells.compactMap { descendant(TranscriptAskCard.self, in: $0) }
                #expect(askRows.allSatisfy { card in visibleAskRows.contains { $0 === card } })
                #expect(flight?.drawnForTesting.last?.pose?.size == 1)
                #expect(chat.sendMorphFlight == nil)
                #expect(bubble(in: screen)?.text == "Instant words")
            }
            #expect(await eventually { await sender.calls == 1 })
            await sender.finish()
        }
    }

    /// A send that comes while the chat prepares other rows, such as a rich
    /// reply, gets its row when they are ready, a few frames after the tap.
    /// The effect lands on that row rather than letting the words fade where
    /// the field was.
    @Test func aSentRowDrawnAfterTheTapStillGetsTheEffect() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, rows: 40)
            defer { finish(screen) }
            let chat = screen.controller
            let list = try #require(chat.collectionController)
            try #require(await eventually { list.isOlderPagingSettledForTesting && !chat.isPreparingRows })

            try await withSteppedClock(screen.window) { clock in
                chat.isPreparingRows = true
                try press(screen)
                let flight = try #require(chat.sendMorphFlight)
                // The effect looks for its row on the main queue's next turn,
                // before the row is there; the clock stands still meanwhile.
                for _ in 0..<2 {
                    await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
                }
                #expect(Self.sentRow(list) == nil, "the row comes with the prepared rows, after the tap's frame")
                chat.isPreparingRows = false
                chat.refreshScreen()
                try #require(await eventually { Self.sentRow(list) != nil && bubble(in: screen) != nil })
                for _ in 0..<100 { await step(clock, frames: 1) }
                #expect(flight.drawnForTesting.last?.pose?.size == 1, "the bubble landed on its row")
                #expect(chat.sendMorphFlight == nil)
                #expect(bubble(in: screen)?.text == "Instant words")
            }
            #expect(await eventually { await sender.calls == 1 })
            await sender.finish()
        }
    }

    /// The computer can take almost all of a chat away, as when its history is
    /// written anew. The rows that are left and the message on its way stay on
    /// the screen, and the message lands on its row.
    @Test func aChatThatShrinksDuringASendStaysDrawn() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let sender = InstantSendTestsHelpers.Sender()
            let computer = Self.longChat()
            let screen = try await openLongChat(computer, directory: directory, sender: sender)
            defer { finish(screen) }
            let chat = screen.controller
            let list = try #require(chat.collectionController)

            try await withSteppedClock(screen.window) { clock in
                SendMorph.holdsLandingForTesting = true
                defer { SendMorph.holdsLandingForTesting = false; SendMorph.heldLandingForTesting = nil }
                try press(screen)
                let flight = chat.sendMorphFlight
                await step(clock, frames: 3)
                computer.withdraw((1...Self.longChatLength - 8).map { "m\($0)#0" })
                try #require(await eventually { Self.messageRows(list) == 9 && bubble(in: screen) != nil })
                let land = try #require(SendMorph.heldLandingForTesting)
                land()
                var lowestIntersection = CGFloat.infinity
                for _ in 0..<90 {
                    await step(clock, frames: 1)
                    let model = screen.collection.convert(screen.collection.bounds, to: chat.view)
                    let presented = SendMorph.presentedFrame(of: screen.collection, in: chat.view)
                    lowestIntersection = min(lowestIntersection, model.intersection(presented).height)
                }
                let poses = flight?.drawnForTesting.compactMap(\.pose) ?? []
                #expect(lowestIntersection > 0, "the transcript never slides out of the viewport")
                #expect(poses.allSatisfy { chat.view.bounds.contains($0.words.origin) },
                        "the flight does not chase a translated row outside the screen")
                #expect(!screen.collection.isHidden)
                #expect(chat.sendMorphFlight == nil)
                let bubble = try #require(bubble(in: screen))
                #expect(bubble.text == "Instant words")
                let landed = try #require(poses.last?.fill)
                let row = bubble.capsule.convert(bubble.capsule.bounds, to: chat.view)
                #expect(abs(landed.minY - row.minY) < 1 && abs(landed.maxY - row.maxY) < 1)
            }
            #expect(await eventually { await sender.calls == 1 })
            await sender.finish()
        }
    }

    @Test func aSentRowOutsideTheViewportLetsTheWordsSettleInPlace() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, rows: 80)
            defer { finish(screen) }
            let chat = screen.controller
            let list = try #require(chat.collectionController)
            try await withSteppedClock(screen.window) { clock in
                SendMorph.holdsLandingForTesting = true
                defer {
                    SendMorph.holdsLandingForTesting = false
                    SendMorph.heldLandingForTesting = nil
                    chat.sendMorphFlight?.finish()
                }
                try press(screen)
                let flight = try #require(chat.sendMorphFlight)
                try #require(await eventually { list.isOlderPagingSettledForTesting })
                let sentID = try #require(Self.sentRow(list))
                screen.collection.sticksToBottom = false
                screen.collection.contentOffset.y = -screen.collection.adjustedContentInset.top
                screen.collection.layoutIfNeeded()
                try #require(list.sendMorphCell(id: sentID) == nil)
                let land = try #require(SendMorph.heldLandingForTesting)
                land()
                #expect(chat.sendMorphFlight === flight && flight.drawsBubbleForTesting)
                await step(clock, frames: 10)
                #expect(chat.sendMorphFlight == nil)
                screen.collection.positionAtNewest()
                #expect(bubble(in: screen)?.text == "Instant words")
            }
            #expect(await eventually { await sender.calls == 1 })
            await sender.finish()
        }
    }

    /// Sends to a computer whose chat has twelve replies. It says that a
    /// message was delivered, and gives it its place in the chat, when told to.
    actor EchoSender: AlfonChatSender {
        nonisolated let computer = InstantSendTestsHelpers.Client(rows: 12).chat
        private var sent: (text: String, id: String)?
        private var continuation: CheckedContinuation<EnqueueMessageOutcome, Never>?
        var hasSent: Bool { sent != nil }

        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment],
                  clientMessageID: String) async throws -> EnqueueMessageOutcome {
            sent = (message, clientMessageID)
            return await withCheckedContinuation { continuation = $0 }
        }
        func deliver() {
            continuation?.resume(returning: .delivered)
            continuation = nil
        }
        func store() {
            guard let sent else { return }
            computer.put(.person(sent.text, message: 13, id: sent.id))
        }
    }

    /// A draft of about eight lines, longer than the field shows, so the
    /// field has scrolled and no picture of the field holds all its words.
    static let longDraft = "Your message reached me. If the send effect is on, it's under Settings → Diagnostics → "
        + "Send effect, where you can switch colours between sends. Once 459 is installed, tap \"Build 459 is "
        + "installed\" on the install question, so I can tell SUKI and CLOVER the new settings-card words are on "
        + "your phone."

    /// Freezes the window's time for the effect's stepped clock, and lets it
    /// run again afterwards.
    private func withSteppedClock<T>(_ window: UIWindow,
                                     _ body: (SendMorph.SteppedClock) async throws -> T) async rethrows -> T {
        let clock = SendMorph.SteppedClock(freezing: window)
        SendMorph.recordingClock = clock
        defer {
            SendMorph.recordingClock = nil
            window.layer.speed = 1
            window.layer.timeOffset = 0
        }
        return try await body(clock)
    }

    /// Moves the effect on `frames` display frames, letting the main queue run
    /// between them as it does between real frames.
    private func step(_ clock: SendMorph.SteppedClock, frames: Int) async {
        for _ in 0..<frames {
            clock.advance()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private func type(_ text: String, into screen: Screen) {
        screen.field.text = ""
        screen.field.insertText(text)
        screen.window.layoutIfNeeded()
    }

    /// The rows the reader reads: the drawn rows without the empty line
    /// Conversation keeps for the doing line's room.
    private static func messageRows(_ list: TranscriptCollectionController) -> Int {
        list.drawnEntriesForTesting.filter { entry in
            if case .fold(let line) = entry, line.style == .now, line.title.isEmpty { return false }
            return true
        }.count
    }

    /// The row of a message that the chat's list doesn't have yet.
    private static func sentRow(_ list: TranscriptCollectionController) -> String? {
        list.drawnEntriesForTesting.first { if case .sent = $0 { true } else { false } }?.id
    }

    private func press(_ screen: Screen) throws {
        let button = try #require(sendButton(in: screen.controller))
        button.sendActions(for: .touchDown)
        button.sendActions(for: .touchUpInside)
    }

    @Test(arguments: [false, true])
    func captionlessSendOnlyHidesThePlaceholderWhileAnEffectIsFlying(effectOn: Bool) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: effectOn, landingTime: 0.5) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, rows: 4)
            defer { finish(screen) }
            type("", into: screen)
            screen.controller.textViewDidChange(screen.field)
            let data = try #require(photo().pngData())
            try #require(screen.controller.stagePickedPhotoData(data) == nil)
            try #require(await eventually { screen.controller.stagedAttachments.first?.preparedAttachment != nil })
            let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
                $0.text == screen.field.placeholder
            })
            try await withSteppedClock(screen.window) { clock in
                try press(screen)
                #expect(placeholder.isHidden == effectOn)
                #expect((screen.controller.sendMorphFlight != nil) == effectOn)
                if effectOn {
                    await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
                    var frames = 0
                    while screen.controller.sendMorphFlight != nil && frames < 125 {
                        #expect(placeholder.isHidden, "the placeholder must not draw over the attachment flight")
                        clock.advance()
                        frames += 1
                    }
                    #expect(screen.controller.sendMorphFlight == nil)
                    #expect(abs(Double(frames) * SendMorph.SteppedClock.frame - 0.5) <= SendMorph.SteppedClock.frame + 0.001)
                    #expect(!placeholder.isHidden && placeholder.alpha == 0, "landing starts the return from invisible")
                    for _ in 0..<12 { clock.advance() }
                }
                #expect(!placeholder.isHidden && placeholder.alpha == 1)
            }
            try #require(await eventually { await sender.calls == 1 })
            await sender.finish(.delivered)
        }
    }

    @Test(arguments: [false, true])
    func hardwareAndRecordedDraftSendsShareThePlaceholderHold(fromRecording: Bool) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: fromRecording ? 2 : 0.5) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, rows: 4)
            defer { finish(screen) }
            if fromRecording {
                type("", into: screen)
                screen.controller.insertTranscribedTextForTesting("Recorded words")
            } else {
                try #require(screen.field.becomeFirstResponder())
            }
            let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
                $0.text == screen.field.placeholder
            })
            try await withSteppedClock(screen.window) { clock in
                if fromRecording {
                    try press(screen)
                } else {
                    let send = try #require(screen.controller.keyCommands?.first {
                        $0.input == "\r" && $0.modifierFlags == .command
                    })
                    _ = screen.controller.perform(send.action)
                }
                try #require(screen.controller.sendMorphFlight != nil)
                #expect(screen.controller.sentMessages.last?.fromRecording == fromRecording)
                #expect(screen.field.text.isEmpty && placeholder.isHidden)
                await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
                for _ in 0..<125 where screen.controller.sendMorphFlight != nil {
                    #expect(placeholder.isHidden)
                    clock.advance()
                }
                #expect(screen.controller.sendMorphFlight == nil)
                #expect(!placeholder.isHidden && placeholder.alpha == 0)
                for _ in 0..<12 { clock.advance() }
                #expect(placeholder.alpha == 1)
            }
            try #require(await eventually { await sender.calls == 1 })
            await sender.finish(.delivered)
        }
    }

    @Test func aThreeLineSendMovesOlderRowsWithoutAJump() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: 0.5) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, rows: 16)
            let chat = screen.controller
            defer { chat.sendMorphFlight?.finish(); finish(screen) }
            #expect(screen.field.becomeFirstResponder())
            type("Can you check the report\nand see if the totals match\nthe figures in the appendix?", into: screen)
            try #require(SendMorph.lines(of: screen.field)?.starts.count == 3)
            let list = try #require(chat.collectionController)
            try #require(await eventually {
                screen.window.layoutIfNeeded()
                let bar = chat.composerContainer
                return list.isOlderPagingSettledForTesting && screen.collection.isAtNewest
                    && abs(SendMorph.presentedFrame(of: bar, in: screen.window).minY
                           - bar.convert(bar.bounds, to: screen.window).minY) < 0.5
            })
            let position = try #require(screen.collection.indexPathsForVisibleItems.sorted().last { index in
                guard list.drawnEntriesForTesting.indices.contains(index.item) else { return false }
                switch list.drawnEntriesForTesting[index.item] {
                case .turn, .message: return true
                default: return false
                }
            })
            let row = try #require(screen.collection.cellForItem(at: position))
            @MainActor func drawnY() -> CGFloat { SendMorph.presentedFrame(of: row, in: screen.window).minY }
            try await withSteppedClock(screen.window) { clock in
                var ys = [drawnY()]
                try press(screen)
                try #require(chat.sendMorphFlight != nil)
                await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
                screen.window.layoutIfNeeded()
                CATransaction.flush()
                ys.append(drawnY())
                for _ in 0..<66 {
                    await step(clock, frames: 1)
                    ys.append(drawnY())
                }
                #expect(screen.collection.indexPath(for: row) == position, "the samples follow the same older row")
                #expect(screen.collection.isAtNewest)
                #expect(chat.sendMorphFlight == nil)
                let restingY = row.convert(row.bounds, to: screen.window).minY
                #expect(ys[0] - restingY > 30, "the new row must make real room in the transcript")
                let lastY = try #require(ys.last)
                #expect(abs(lastY - restingY) < 0.5)
                let steps = zip(ys, ys.dropFirst()).map { abs($1 - $0) }
                let largest = try #require(steps.max())
                let frame = try #require(steps.firstIndex(of: largest))
                // Messages' older bubble peaks at 28 px per 30 fps frame on a 3× screen.
                // At 60 fps that is about 4.7 pt per frame; allow 1.3 pt for sampling.
                #expect(largest <= 6, "Older row moved \(largest) pt on display step \(frame)→\(frame + 1)")
            }
            try #require(await eventually { await sender.calls == 1 })
            await sender.finish(.delivered)
        }
    }

    @Test func threeLinePlainSend() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: "send-three-lines-\(UUID().uuidString)",
                                          store: SentMessageStore(directory: directory), sender: sender, rows: 4)
            defer { finish(screen) }
            screen.window.overrideUserInterfaceStyle = .light
            screen.window.traitOverrides.preferredContentSizeCategory = .large
            let text = ChatRowRenderExportTestsHelpers.threeLineChatDraft
            type(text, into: screen)
            let page = try #require(screen.controller.view)
            try #require(await eventually {
                let final = screen.field.convert(screen.field.bounds, to: page)
                let drawn = SendMorph.presentedFrame(of: screen.field, in: page)
                return !final.isEmpty && abs(drawn.width - final.width) < 0.5
                    && abs(drawn.minX - final.minX) < 0.5 && abs(drawn.minY - final.minY) < 0.5
            })
            let fieldLines = try #require(SendMorph.lines(of: screen.field)?.starts)
            try #require(fieldLines.count == 3, "the draft wraps to three lines: \(fieldLines)")
            try #require(!screen.field.isFirstResponder, "send with the keyboard dismissed")
            let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
                $0.text == screen.field.placeholder
            })
            let stage = screen.controller.composerContainer
            let writingCapsule = stage.capsuleFrame(in: page)
            #expect(abs(writingCapsule.maxX - page.bounds.maxX + ComposerMetrics.editingSideMargin) < 0.5)
            let folder = try TestRenders.folder("send")
            @MainActor func capture(_ name: String) throws {
                guard let folder else { return }
                let picture = try UIKitComparison.capture(screen.window)
                try picture.png.write(to: folder.appendingPathComponent(name + ".png"))
            }
            try capture("00-draft")
            try await withSteppedClock(screen.window) { clock in
                let button = try #require(sendButton(in: screen.controller))
                button.sendActions(for: .touchDown)
                await step(clock, frames: 4)
                button.sendActions(for: .touchUpInside)
                let flight = try #require(screen.controller.sendMorphFlight)
                #expect(!flight.reflowsForTesting, "the release frame should still draw the draft's lines")
                let collection = try #require(screen.controller.collectionController)
                try #require(await eventually { Self.sentRow(collection) != nil })
                let sentID = try #require(Self.sentRow(collection))
                @MainActor func checkWritingMargins() {
                    let capsule = stage.capsuleFrame(in: page)
                    #expect(abs(capsule.minX - writingCapsule.minX) < 0.5 && abs(capsule.maxX - writingCapsule.maxX) < 0.5,
                            "the glass keeps its width while the words are flying")
                    #expect(placeholder.isHidden, "the empty field must not draw a placeholder under the flying words")
                }
                checkWritingMargins()
                try capture("01-release")
                for (frames, name) in [(6, "02-lift"), (12, "03-flight"), (12, "04-approach"), (90, "05-landed")] {
                    await step(clock, frames: frames)
                    if screen.controller.sendMorphFlight === flight { checkWritingMargins() }
                    try capture(name)
                }
                #expect(screen.controller.sendMorphFlight == nil, "the words have landed")
                #expect(!placeholder.isHidden && placeholder.alpha == 1, "the placeholder returns after landing")
                if screen.controller.sendMorphFlight != nil { flight.finish() }
                let release = try #require(flight.drawnForTesting.first?.pose)
                #expect(page.bounds.insetBy(dx: -0.5, dy: -0.5).contains(release.words),
                        "the release frame keeps the whole draft on screen: \(release.words)")
                let bubble = try #require(collection.sendMorphCell(id: sentID)?.sendMorphBubble)
                #expect(bubble.sendMorphLines()?.starts == fieldLines, "the landed row should start every line at the same word")
            }
            try #require(await eventually {
                screen.window.layoutIfNeeded()
                return abs(stage.capsuleFrame(in: page).maxX - page.bounds.maxX + ComposerMetrics.restingSideMargin) < 0.5
            }, "the cleared capsule returns to its resting margins after landing")
            try capture("06-empty-rest")
            await sender.finish(.delivered)
        }
    }

    @Test func aDraftKeepsItsWidthWhenFocusLeavesAndReturns() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let screen = try await screen(session: "chat-draft-width-\(UUID().uuidString)",
                                      store: SentMessageStore(directory: directory), sender: InstantSendTestsHelpers.Sender())
        defer { finish(screen) }
        try #require(screen.field.becomeFirstResponder())
        type(ChatRowRenderExportTestsHelpers.threeLineChatDraft, into: screen)
        let width = screen.field.bounds.width
        let lines = try #require(SendMorph.lines(of: screen.field)?.starts)
        #expect(abs(width - (screen.controller.view.bounds.width - 133)) < 0.1)
        try #require(screen.field.resignFirstResponder())
        screen.window.layoutIfNeeded()
        #expect(screen.field.bounds.width == width)
        #expect(SendMorph.lines(of: screen.field)?.starts == lines)
        try #require(screen.field.becomeFirstResponder())
        screen.window.layoutIfNeeded()
        #expect(screen.field.bounds.width == width)
        #expect(SendMorph.lines(of: screen.field)?.starts == lines)
    }

    /// A draft that the field had to scroll has no picture of its words in the
    /// field. It flies in the row's layout instead, starting whole inside the
    /// field, and its words stay inside the bubble in every frame.
    @Test func aDraftLongerThanTheFieldFliesWholeInsideItsBubble() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: "send-effect-long-\(UUID().uuidString)",
                                          store: SentMessageStore(directory: directory), sender: sender, rows: 12)
            defer { finish(screen) }
            type(Self.longDraft, into: screen)
            try #require(await eventually { screen.field.contentSize.height > screen.field.bounds.height + 1 },
                         "the field shows only part of the draft")
            #expect(SendMorph.wordsPicture(of: screen.field) == nil)
            let field = screen.field.convert(screen.field.bounds, to: screen.controller.view)
            try await withSteppedClock(screen.window) { clock in
                try press(screen)
                let flight = try #require(screen.controller.sendMorphFlight, "the long draft runs the effect")
                await step(clock, frames: 120)
                let poses = flight.drawnForTesting.compactMap(\.pose)
                try #require(poses.count > 60, "the effect draws its frames")
                let first = try #require(poses.first)
                #expect(first.words.minY >= field.minY - 0.5 && first.words.maxY <= field.maxY + 0.5,
                        "the words start whole inside the field: \(first.words) in \(field)")
                for pose in poses {
                    #expect(pose.words.minX >= pose.fill.minX - 1 && pose.words.maxX <= pose.fill.maxX + 1
                            && pose.words.minY >= pose.fill.minY - 1 && pose.words.maxY <= pose.fill.maxY + 1,
                            "every line stays inside the bubble: \(pose.words) in \(pose.fill)")
                }
                let last = try #require(poses.last)
                #expect(last.size == 1, "the bubble ends at the row's size")
                if screen.controller.sendMorphFlight != nil { flight.finish() }
            }
            await sender.finish(.delivered)
        }
    }

    /// Under the glass the bubble was drawn in ink, which iOS 27's glass
    /// frosts less than 26's, so the field read dark grey while the bubble
    /// was in it. It is now drawn in the bubble's own colour for the frame,
    /// whichever colour is chosen, and the glass only lightens it.
    @Test func theBubbleUnderTheGlassWearsTheChosenColour() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        for colour in [SendEffectSettings.Colour.ours, .clearGlass, .deeperTint] {
            try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, colour: colour) {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let sender = InstantSendTestsHelpers.Sender()
                let screen = try await screen(session: "send-effect-colour-\(UUID().uuidString)",
                                              store: SentMessageStore(directory: directory), sender: sender, rows: 12)
                defer { finish(screen) }
                type("Change color setting and trying couple more, the long text didn't work well.", into: screen)
                try await withSteppedClock(screen.window) { clock in
                    try press(screen)
                    let flight = try #require(screen.controller.sendMorphFlight)
                    var checked = 0
                    for _ in 0..<20 {
                        await step(clock, frames: 1)
                        let colours = flight.coloursForTesting
                        guard let under = colours.underGlass, let bubble = colours.bubble else { continue }
                        checked += 1
                        var (a, b) = ((CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)),
                                      (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)))
                        under.getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
                        bubble.getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
                        #expect(abs(a.0 - b.0) < 0.002 && abs(a.1 - b.1) < 0.002 && abs(a.2 - b.2) < 0.002,
                                "\(colour): under the glass \(under), outside \(bubble)")
                    }
                    #expect(checked > 10, "\(colour): the bubble is under the glass in the first frames")
                    if screen.controller.sendMorphFlight != nil { flight.finish() }
                }
                await sender.finish(.delivered)
            }
        }
    }

    /// Once the computer has stored the message, its row is drawn from the
    /// chat's list instead of this phone's record, which can give it another
    /// cell. The effect carries on with that row and lands it, rather than
    /// losing it and drawing its first frame again.
    @Test func theEffectCarriesOnWhenTheComputerStoresTheMessage() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = EchoSender()
            let screen = try await screen(session: "send-effect-echo-\(UUID().uuidString)",
                                          store: SentMessageStore(directory: directory), sender: sender,
                                          client: sender.computer)
            defer { finish(screen) }
            let collection = try #require(screen.controller.collectionController)
            type("Change color setting and trying couple more, the long text didn't work well.", into: screen)
            try await withSteppedClock(screen.window) { clock in
                try press(screen)
                let flight = try #require(screen.controller.sendMorphFlight)
                // Past the hand-over, while the row's own bubble draws the flight.
                await step(clock, frames: 40)
                let sentID = try #require(Self.sentRow(collection))
                try #require(await eventually { await sender.hasSent })
                await sender.store()
                await sender.deliver()
                try #require(await eventually { collection.isDrawingStoredTurn(messageID: "m13") },
                             "the chat's list has the message")
                #expect(collection.drawnEntriesForTesting.filter { $0.id == sentID }.count == 1, "the message keeps its row")
                let drawn = flight.drawnForTesting.count
                await step(clock, frames: 3)
                #expect(screen.controller.sendMorphFlight === flight)
                #expect(flight.drawnForTesting.count == drawn + 3, "the effect goes on drawing its poses")
                let cell = try #require(collection.sendMorphCell(id: sentID), "it finds the message's row")
                let bubble = try #require(cell.sendMorphBubble?.capsule)
                let pose = try #require(flight.drawnForTesting.last?.pose)
                let shown = SendMorph.presentedFrame(of: bubble, in: screen.controller.view)
                #expect(abs(shown.minX - pose.fill.minX) < 1 && abs(shown.minY - pose.fill.minY) < 1
                        && abs(shown.width - pose.fill.width) < 1 && abs(shown.height - pose.fill.height) < 1,
                        "the row's bubble is drawn on the pose: \(shown) against \(pose.fill)")
                #expect(cell.contentView.alpha == 1, "and shown")
                await step(clock, frames: 90)
                #expect(screen.controller.sendMorphFlight == nil, "the effect ends")
                #expect(bubble.transform == .identity && cell.contentView.alpha == 1, "with the row at rest")
            }
        }
    }

    @Test(arguments: [1, 3, 4, 16])
    func flightDurationUsesTheActualSentRowsWraps(minimumLines: Int) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: 0.5) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = InstantSendTestsHelpers.Sender()
            let screen = try await screen(session: "send-effect-duration-\(UUID().uuidString)",
                                          store: SentMessageStore(directory: directory), sender: sender, rows: 12)
            defer { finish(screen) }
            let text: String
            let duration: TimeInterval
            switch minimumLines {
            case 1: (text, duration) = ("A one-line message", 0.5)
            case 3: (text, duration) = ("Something causing the keyboard to dismiss and come back randomly on ask screeen", 0.7)
            case 4: (text, duration) = (String(repeating: "**Hello** ", count: 18), 0.8)
            default: (text, duration) = (String(repeating: "Wrap this sentence across the sent bubble. ", count: 18), 2)
            }
            type(text, into: screen)
            let fieldLineCount = try #require(SendMorph.lines(of: screen.field)?.starts.count)
            try await withSteppedClock(screen.window) { clock in
                SendMorph.holdsLandingForTesting = true
                defer {
                    SendMorph.holdsLandingForTesting = false
                    SendMorph.heldLandingForTesting = nil
                    screen.controller.sendMorphFlight?.finish()
                }
                let beforeTap = clock.now
                try press(screen)
                let flight = try #require(screen.controller.sendMorphFlight)
                #expect(screen.field.text.isEmpty, "the composer clears on tap")
                let land = try #require(SendMorph.heldLandingForTesting)
                try #require(await eventually { bubble(in: screen) != nil })
                land()
                let row = try #require(bubble(in: screen))
                let lineCount = try #require(row.sendMorphLines()?.starts.count)
                if minimumLines == 16 {
                    #expect(lineCount > 16, "the message must reach the cap")
                } else {
                    #expect(lineCount == minimumLines)
                }
                if minimumLines == 4 {
                    #expect(fieldLineCount != lineCount, "the Markdown draft must wrap differently from the sent row")
                }

                let frame = SendMorph.SteppedClock.frame
                for _ in 0..<(Int(duration / frame) - 1) { clock.advance() }
                #expect(screen.controller.sendMorphFlight === flight)
                for _ in 0..<3 where screen.controller.sendMorphFlight != nil {
                    clock.advance()
                }
                #expect(screen.controller.sendMorphFlight == nil)
                #expect(abs(clock.now - beforeTap - duration) <= frame + 0.001)
            }
            try #require(await eventually { await sender.calls == 1 })
            await sender.finish(.delivered)
        }
    }

    @Test func flightIgnoresTheLandingRowsPreviousLayout() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = EchoSender()
            let screen = try await screen(session: UUID().uuidString, store: SentMessageStore(directory: directory),
                                          sender: sender, client: sender.computer)
            defer { finish(screen); try? FileManager.default.removeItem(at: directory) }
            let collection = try #require(screen.controller.collectionController)
            let page = try #require(screen.controller.view)
            type("Change color setting and trying couple more, the long text didn't work well.", into: screen)
            SendMorph.holdsLandingForTesting = true
            defer {
                SendMorph.holdsLandingForTesting = false
                SendMorph.heldLandingForTesting = nil
            }
            try await withSteppedClock(screen.window) { clock in
                try press(screen)
                let flight = try #require(screen.controller.sendMorphFlight)
                try #require(await eventually { await sender.hasSent })
                defer { Task { await sender.deliver() } }
                let sentID = try #require(Self.sentRow(collection))
                let land = try #require(SendMorph.heldLandingForTesting)
                land()
                for _ in 0..<11 { clock.advance() }
                let before = try #require(flight.drawnForTesting.last?.pose?.fill.minY)
                let cell = try #require(collection.sendMorphCell(id: sentID))
                let capsule = try #require(cell.sendMorphBubble?.capsule)
                let settledFrame = cell.frame
                let settledY = capsule.convert(capsule.bounds, to: page).minY
                // Publish the row at the viewport origin without advancing the
                // flight. The row is hidden; only the flight's fill is visible.
                UIView.performWithoutAnimation { cell.frame.origin.y = screen.collection.bounds.minY }
                CATransaction.flush()
                try #require(await eventually {
                    SendMorph.presentedFrame(of: capsule, in: page).minY < settledY - 500
                })
                // The next commit will put the row back in place. Tick before
                // Core Animation has published that layout to its presentation tree.
                UIView.performWithoutAnimation { cell.frame = settledFrame }
                try #require(abs(capsule.convert(capsule.bounds, to: page).minY - settledY) < 0.5)
                try #require(SendMorph.presentedFrame(of: capsule, in: page).minY < settledY - 500)
                clock.advance()
                let next = try #require(flight.drawnForTesting.last?.pose?.fill.minY)
                try #require(flight.drawsBubbleForTesting)
                try #require(await eventually { abs(flight.presentedFillFrameForTesting(in: page).minY - next) < 0.5 })
                let step = flight.presentedFillFrameForTesting(in: page).minY - before
                #expect(abs(step) < 10, "the visible fill moved \(step) pt while the hidden row caught up")
            }
        }
    }

    /// The moments of the flight at which the stored message can come.
    enum StoringPhase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Before the flight has found its row.
        case beforeLanding
        /// While the flight's own bubble rises out of the field.
        case midRise
        /// The first frame after the flight has handed the bubble to its row.
        case justAfterRowShown
        /// While the row eases out the last fraction of a point.
        case settling
        var testDescription: String { rawValue }
    }

    /// Whenever in the flight the chat's list gets the message, every frame
    /// draws the bubble exactly once, by the flight or by a visible row, and a
    /// visible row sits on the pose drawn for that frame. A cell that comes
    /// after the flight has shown its row must be placed at once: hidden until
    /// the flight's next tick, it would leave a frame without a bubble.
    @Test(arguments: StoringPhase.allCases)
    func aMessageStoredAtAnyMomentIsDrawnOnceAndInPlace(_ phase: StoringPhase) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let sender = EchoSender()
            let screen = try await screen(session: "send-effect-phase-\(UUID().uuidString)",
                                          store: SentMessageStore(directory: directory), sender: sender,
                                          client: sender.computer)
            defer { finish(screen) }
            let collection = try #require(screen.controller.collectionController)
            let page = try #require(screen.controller.view)
            type("Change color setting and trying couple more, the long text didn't work well.", into: screen)
            SendMorph.holdsLandingForTesting = phase == .beforeLanding
            defer {
                SendMorph.holdsLandingForTesting = false
                SendMorph.heldLandingForTesting = nil
            }
            try await withSteppedClock(screen.window) { clock in
                try press(screen)
                let flight = try #require(screen.controller.sendMorphFlight)
                let sentID = try #require(Self.sentRow(collection))
                /// The bubble drawn in each frame, and the pose drawn for it.
                var drawn: [(label: String, frame: CGRect)] = []
                // The row's cell, kept for the frame after the effect ends, when
                // the collection no longer follows the sent message.
                var rowCell: TranscriptRowCell?
                @MainActor func check(_ label: String) {
                    // The layout pass that runs before a frame is drawn.
                    screen.window.layoutIfNeeded()
                    let flying = screen.controller.sendMorphFlight === flight
                    let cell = flying ? collection.sendMorphCell(id: sentID) : rowCell
                    if flying { rowCell = cell }
                    let bubble = cell?.sendMorphBubble?.capsule
                    let rowDraws = cell.map { $0.window != nil && !$0.isHidden && $0.contentView.alpha > 0.5 } == true
                        && (bubble?.alpha ?? 0) > 0.5
                    let flightDraws = flight.drawsBubbleForTesting
                    #expect(rowDraws != flightDraws,
                            "\(phase), \(label): the row draws the bubble \(rowDraws), the flight \(flightDraws)")
                    guard screen.controller.sendMorphFlight === flight, let pose = flight.drawnForTesting.last?.pose else {
                        return
                    }
                    if rowDraws, let bubble {
                        let shown = bubble.convert(bubble.bounds, to: page)
                        #expect(abs(shown.minX - pose.fill.minX) < 0.5 && abs(shown.minY - pose.fill.minY) < 0.5
                                && abs(shown.width - pose.fill.width) < 0.5 && abs(shown.height - pose.fill.height) < 0.5,
                                "\(phase), \(label): the row \(shown) sits on the pose \(pose.fill)")
                    }
                    drawn.append((label, pose.fill))
                }
                @MainActor func store() async throws {
                    try #require(await eventually { await sender.hasSent })
                    await sender.store()
                    await sender.deliver()
                    try #require(await eventually { collection.isDrawingStoredTurn(messageID: "m13") },
                                 "the chat's list has the message")
                    #expect(collection.drawnEntriesForTesting.filter { $0.id == sentID }.count == 1,
                            "the message keeps its row")
                    // Let the run loop reach the point where it sends the frame
                    // to the screen, with no tick of the effect's clock.
                    try? await Task.sleep(for: .milliseconds(20))
                    check("the stored message")
                }
                switch phase {
                case .beforeLanding:
                    try await store()
                    let land = try #require(SendMorph.heldLandingForTesting)
                    land()
                case .midRise:
                    for frame in 1...15 {
                        await step(clock, frames: 1)
                        check("frame \(frame)")
                    }
                    #expect(!flight.rowShownForTesting, "still the flight's own bubble")
                    try await store()
                case .justAfterRowShown:
                    var frame = 0
                    while !flight.rowShownForTesting, frame < 60 {
                        frame += 1
                        await step(clock, frames: 1)
                        check("frame \(frame)")
                    }
                    try #require(flight.rowShownForTesting, "the flight hands the bubble to its row")
                    try await store()
                case .settling:
                    for frame in 1...78 {
                        await step(clock, frames: 1)
                        check("frame \(frame)")
                    }
                    try await store()
                }
                var frame = 0
                while screen.controller.sendMorphFlight === flight, frame < 120 {
                    frame += 1
                    await step(clock, frames: 1)
                    check("after it was stored, frame \(frame)")
                }
                #expect(screen.controller.sendMorphFlight == nil, "the effect ends")
                let cell = try #require(rowCell)
                #expect(cell.window != nil && cell.contentView.alpha == 1
                        && cell.sendMorphBubble?.capsule.transform == .identity,
                        "with the message's row shown at rest")
                // No frame jumps: each step of the drawn bubble's top and left
                // edge stays near the steps either side of it.
                for (edge, track) in [("minY", \CGRect.minY), ("minX", \CGRect.minX), ("maxX", \CGRect.maxX)] {
                    let steps = zip(drawn.dropFirst(), drawn).map {
                        ($0.label, $0.frame[keyPath: track] - $1.frame[keyPath: track])
                    }
                    for index in steps.indices.dropFirst().dropLast() {
                        let around = max(abs(steps[index - 1].1), abs(steps[index + 1].1))
                        let note = "\(phase), \(steps[index].0), \(edge): a step of \(steps[index].1) pt between steps of "
                            + "\(steps[index - 1].1) and \(steps[index + 1].1)"
                        #expect(abs(steps[index].1) <= around * 1.5 + 1, Comment(rawValue: note))
                    }
                }
            }
        }
    }
}
