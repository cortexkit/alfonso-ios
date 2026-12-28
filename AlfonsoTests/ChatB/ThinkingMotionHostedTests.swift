import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private actor ThinkingReceiptGate: AlfonChatSender {
    private var continuation: CheckedContinuation<EnqueueMessageOutcome, any Error>?
    private(set) var messageID: String?
    private let acceptsImmediately: Bool

    init(acceptsImmediately: Bool) { self.acceptsImmediately = acceptsImmediately }

    func availability() async -> AlfonChatAvailability { .available }
    func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
        messageID = clientMessageID
        if acceptsImmediately { return .delivered }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func release(_ outcome: EnqueueMessageOutcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }
    func dropConnection() {
        continuation?.resume(throwing: FedFailure.indeterminateMutation)
        continuation = nil
    }
}

@MainActor
@Suite(.serialized)
struct ThinkingMotionHostedTests {
    @Test func aWaitingCloudClearsTheNextDraftAndItsPhoto() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.acceptSend()
        // The same layout must clear the cloud with and without the keyboard.
        let withKeyboard = ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1"
        let guide = screen.controller.view.keyboardLayoutGuide
        if withKeyboard {
            try #require(screen.field.becomeFirstResponder())
            try #require(await screen.until { guide.layoutFrame.height > 100 && screen.field.isFirstResponder })
        }
        @MainActor func checkField(_ name: String) async throws {
            guard withKeyboard || TestRenders.isEnabled else { return }
            try #require(await screen.until {
                let shown = SendMorph.presentedFrame(of: screen.field, in: screen.window)
                let model = screen.field.convert(screen.field.bounds, to: screen.window)
                return abs(shown.minY - model.minY) < 0.5 && abs(shown.minX - model.minX) < 0.5
                    && abs(shown.width - model.width) < 0.5 && abs(shown.height - model.height) < 0.5
            })
            if withKeyboard {
                try #require(guide.layoutFrame.height > 100 && screen.field.isFirstResponder)
                let keyboard = screen.controller.view.convert(guide.layoutFrame, to: screen.window)
                let shown = SendMorph.presentedFrame(of: screen.field, in: screen.window)
                #expect(shown.maxY <= keyboard.minY + 1)
            }
            if TestRenders.isEnabled {
                try screen.renderCloud(name: withKeyboard ? "\(name)-after-keyboard" : "next-\(name)")
            }
        }
        let motion = screen.bar.thinkingMotion
        try #require(await screen.until {
            !screen.controller.thinkingSliding && screen.controller.sendMorphFlight == nil && screen.list.isAtNewest
        })
        // Bring the cloud back at its settled size, without its growth animation.
        screen.bar.receiveThinking(.visibility(false))
        screen.bar.receiveThinking(.visibility(true))
        try #require(motion.state.presentation == .formed)
        let lobes = try (0..<5).map { index in try #require(screen.view("thinking-lobe-\(index)")) }
        @MainActor func clearance() throws -> CGFloat {
            screen.window.layoutIfNeeded()
            try #require(lobes.allSatisfy { $0.window === screen.window && $0.alpha == 1 && $0.bounds.height > 10 })
            let cloudTop = try #require(lobes.map { $0.convert($0.bounds, to: screen.list).minY }.min())
            #expect(screen.list.sticksToBottom && screen.list.isAtNewest)
            #expect(screen.list.contentSize.height <= cloudTop + 1, "The cloud covered the last message")
            let bottom = try #require(lobes.map { $0.convert($0.bounds, to: screen.bar).maxY }.max())
            return ComposerMetrics.topGap - bottom
        }
        let original = try clearance()
        try #require(original > ComposerMetrics.attachmentGlassBlendSpacing)
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 100)).image { canvas in
            UIColor.systemTeal.setFill()
            canvas.fill(CGRect(x: 0, y: 0, width: 120, height: 100))
        }
        // Use the real picking path: it moves both the composer and the transcript.
        // A pending photo must already have room before its full image arrives.
        let pending = AsyncStream<Void>.makeStream()
        defer { pending.continuation.finish() }
        screen.controller.stageGridPhotos([PhotoGridPick(identifier: UUID().uuidString, image: sample, isDegraded: false) {
            for await _ in pending.stream {}
            return nil
        }])
        let id = try #require(screen.controller.stagedAttachments.first?.id)
        try #require(await screen.until { screen.bar.heightAboveResting >= ComposerMetrics.photoThumbnailSide })
        let abovePhoto = try clearance()
        #expect(abs(abovePhoto - original) < 1, "A staged photo covered the cloud")
        try await checkField("photo")
        screen.controller.removeStagedAttachment(id: id)
        screen.field.text = "One\nTwo\nThree\nFour\nFive"
        screen.controller.textViewDidChange(screen.field)
        try #require(await screen.until { screen.bar.heightAboveResting > 50 && screen.bar.heightAboveResting < 110 })
        let aboveDraft = try clearance()
        #expect(abs(aboveDraft - original) < 1, "A tall draft covered the cloud")
        try await checkField("draft")
        screen.field.text = ""
        screen.controller.textViewDidChange(screen.field)
        try #require(await screen.until { screen.bar.heightAboveResting < 1 })
        let restored = try clearance()
        #expect(abs(restored - original) < 1)
        #expect(motion.state.presentation == .formed && motion.shotAt == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func thinkingStartsOnTheFrameOfTheSend(effectOn: Bool, focused: Bool) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: effectOn) {
            let screen = try Screen()
            defer { screen.close() }
            try await prepareSend(screen, text: "A new turn", focused: focused)
            let spinner = try #require(screen.sendButton.subviews.compactMap { $0 as? UIActivityIndicatorView }.first)
            let motion = screen.bar.thinkingMotion
            let clock = SendMorph.SteppedClock(freezing: screen.window)
            SendMorph.recordingClock = clock
            defer {
                SendMorph.recordingClock = nil
                screen.window.layer.timeOffset = 0
                screen.window.layer.speed = 1
            }

            #expect(!spinner.isAnimating && motion.shotAt == nil)
            let sendFrame = clock.now
            screen.sendButton.sendActions(for: .touchUpInside)

            // With an empty field and no reply to stop, the send button goes,
            // and its spinner with it.
            #expect(spinner.isAnimating && spinner.superview === screen.sendButton && screen.sendButton.isHidden)
            #expect(motion.shotAt == sendFrame)
            #expect(motion.state.phase == .sending)
            #expect(screen.field.text.isEmpty)
            #expect((screen.controller.sendMorphFlight != nil) == effectOn)
            clock.advance()
            #expect(motion.shotAt == sendFrame)
        }
    }

    @Test func focusedThreeLineSendHidesThePlaceholderThroughLanding() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let screen = try Screen(agentLabel: "CORAL")
        defer { screen.close() }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: 0.5) {
            try await prepareSend(screen, text: Self.threeLineDraft, focused: true)
            try #require(SendMorph.lines(of: screen.field)?.starts.count == 3)
            let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
                $0.text == "Message CORAL"
            })
            let folder = try TestRenders.folder("three-lines-keyboard")
            var wasFlying = false
            let flightStart = try await recordSend(screen, folder: folder) { frame in
                if screen.controller.sendMorphFlight != nil {
                    #expect(placeholder.isHidden, "the placeholder cannot draw under the words (frame \(frame))")
                    wasFlying = true
                } else if wasFlying {
                    #expect(!placeholder.isHidden && placeholder.alpha == 0)
                    wasFlying = false
                }
            }
            try #require(flightStart)
            #expect(screen.controller.sendMorphFlight == nil)
            #expect(!placeholder.isHidden && placeholder.alpha == 1)
            #expect(screen.field.isFirstResponder)
        }
    }

    @Test func renderSendChoreography() async throws {
        guard TestRenders.isEnabled, !UIAccessibility.isReduceMotionEnabled else { return }
        let inputs = [
            ("one-line-on", "Testing the send effect", true),
            ("one-line-off", "Testing the send effect", false),
            ("three-lines-off", Self.threeLineDraft, false),
            ("long-on", String(repeating: "Wrap this sentence across the sent bubble. ", count: 18), true),
        ]
        for (name, text, effectOn) in inputs {
            try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: effectOn, landingTime: 0.5) {
                let screen = try Screen(agentLabel: "CORAL")
                defer { screen.close() }
                try await prepareSend(screen, text: text, focused: name != "long-on")
                let flew = try await recordSend(screen, folder: TestRenders.folder(name)) { _ in }
                #expect(flew == effectOn)
            }
        }
    }

    /// A send starts the thinking pieces while its flight still holds the
    /// bar three lines tall. The pieces are drawn for the bar at rest: the
    /// bulge at the capsule's end is as tall as the capsule it is given, and
    /// sized from the tall bar it drew a glass blob over the chat.
    @Test func aTallDraftsShotIsDrawnForTheBarAtRest() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let screen = try Screen(agentLabel: "CORAL")
        defer { screen.close() }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: 0.5) {
            try await prepareSend(screen, text: Self.threeLineDraft, focused: true)
            try #require(SendMorph.lines(of: screen.field)?.starts.count == 3)
            try #require(screen.bar.heightAboveResting > 10)
            screen.sendButton.sendActions(for: .touchUpInside)
            let motion = screen.bar.thinkingMotion
            try #require(motion.shotAt != nil)
            #expect(abs(motion.capsuleForTesting.height - ComposerMetrics.restingCapsuleHeight) <= 0.5)
        }
    }

    /// The shot's dark disc crosses the field on its way to the creature. A
    /// shot can start after the send's flight has landed and brought the
    /// placeholder back (the spinner shows late after a photo upload), and
    /// its disc then ran across "Message CORAL". The placeholder stays back
    /// until the disc has passed.
    @Test func aLateShotKeepsThePlaceholderBackUntilItsDiscHasPassed() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let screen = try Screen(agentLabel: "CORAL")
        defer { screen.close() }
        try #require(await screen.ready())
        try #require(await screen.until { screen.bar.thinkingMotion.state.visible })
        let placeholder = try #require(screen.field.subviews.compactMap { $0 as? UILabel }.first {
            $0.text == "Message CORAL"
        })
        try #require(!placeholder.isHidden)
        let clock = SendMorph.SteppedClock(freezing: screen.window)
        SendMorph.recordingClock = clock
        defer {
            SendMorph.recordingClock = nil
            screen.window.layer.timeOffset = 0
            screen.window.layer.speed = 1
        }
        screen.bar.receiveThinking(.send(id: "late", busy: false))
        try #require(screen.bar.thinkingMotion.shotAt != nil)
        #expect(placeholder.isHidden)
        for _ in 0..<Int((ThinkingMotion.shotDuration * 60).rounded(.down)) - 1 {
            clock.advance()
            #expect(placeholder.isHidden)
        }
        for _ in 0..<3 { clock.advance() }
        #expect(!placeholder.isHidden)
    }

    /// A send's flight holds the bar's glass tall while its words fly up,
    /// but the jump arrow's band sits on the bar's one-line top: an arrow
    /// left on drew inside that glass and then over the landed bubble. A send
    /// ends at the newest message, so the arrow goes at once.
    @Test func theJumpArrowIsOffWhileASendFlies() async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let screen = try Screen(agentLabel: "CORAL")
        defer { screen.close() }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: true, landingTime: 0.5) {
            try #require(await screen.ready())
            screen.list.delegate?.scrollViewWillBeginDragging?(screen.list)
            screen.list.contentOffset.y -= 600
            screen.list.delegate?.scrollViewDidScroll?(screen.list)
            screen.list.delegate?.scrollViewDidEndDragging?(screen.list, willDecelerate: false)
            try #require(await screen.until { screen.controller.isAwayFromNewest && screen.jump.alpha > 0.99 })
            try await prepareSend(screen, text: "A new turn", focused: false)
            screen.sendButton.sendActions(for: .touchUpInside)
            try #require(screen.controller.sendMorphFlight != nil)
            #expect(screen.jump.isHidden || (screen.jump.layer.presentation()?.opacity ?? Float(screen.jump.alpha)) == 0)
            #expect(screen.jump.alpha == 0)
        }
    }

    private static let threeLineDraft = "Something causing the keyboard to dismiss and come back randomly on ask screeen"

    private func prepareSend(_ screen: Screen, text: String, focused: Bool) async throws {
        try #require(await screen.ready())
        try #require(await screen.until { screen.bar.thinkingMotion.state.visible })
        if focused {
            try #require(screen.field.becomeFirstResponder())
            if ProcessInfo.processInfo.environment["ALFONSO_SOFTWARE_KEYBOARD_TESTS"] == "1" {
                try #require(await screen.until { screen.controller.view.keyboardLayoutGuide.layoutFrame.height > 100 })
            }
        }
        screen.field.insertText(text)
        screen.window.layoutIfNeeded()
        try #require(await screen.until {
            let model = screen.field.convert(screen.field.bounds, to: screen.window)
            let shown = SendMorph.presentedFrame(of: screen.field, in: screen.window)
            return abs(shown.width - model.width) < 0.5 && abs(shown.minY - model.minY) < 0.5
        })
        try #require(screen.sendButton.isEnabled)
    }

    private func recordSend(_ screen: Screen, folder: URL?, inspect: (Int) -> Void) async throws -> Bool {
        func capture(_ name: String) throws {
            guard let folder else { return }
            let picture = try UIKitComparison.capture(screen.window)
            try picture.png.write(to: folder.appendingPathComponent(name + ".png"))
        }
        try capture("draft")
        let clock = SendMorph.SteppedClock(freezing: screen.window)
        SendMorph.recordingClock = clock
        defer {
            SendMorph.recordingClock = nil
            screen.window.layer.timeOffset = 0
            screen.window.layer.speed = 1
        }
        screen.sendButton.sendActions(for: .touchUpInside)
        let flew = screen.controller.sendMorphFlight != nil
        inspect(0)
        try capture("frame-000")
        await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
        var framesAfterLanding = 0
        for frame in 1...140 {
            clock.advance()
            inspect(frame)
            if frame == 10 {
                let deadline = ContinuousClock.now + .seconds(30)
                while await screen.gate.messageID == nil, ContinuousClock.now < deadline { await Task.yield() }
                try #require(await screen.gate.messageID != nil)
                await screen.gate.release(.delivered)
                try #require(await screen.until { !screen.controller.isSending })
            }
            if folder != nil, frame > 10 {
                await withCheckedContinuation { finished in DispatchQueue.main.async { finished.resume() } }
            }
            if screen.controller.sendMorphFlight == nil { framesAfterLanding += 1 }
            if frame <= 24 || (25...54).contains(frame) || (114...134).contains(frame)
                || frame % 10 == 0 || framesAfterLanding > 0 {
                try capture(String(format: "frame-%03d", frame))
            }
            if frame >= 60 && framesAfterLanding >= 14 { break }
        }
        return flew
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func immediateReceiptDoesNotMoveTheShotOffTheSendFrame(effectOn: Bool) async throws {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let screen = try Screen(acceptsImmediately: true)
        defer { screen.close() }
        try await SendEffectSettingsTestsHelpers.withSharedSettings(isOn: effectOn) {
            try await prepareSend(screen, text: "A new turn", focused: true)
            let clock = SendMorph.SteppedClock(freezing: screen.window)
            SendMorph.recordingClock = clock
            defer {
                SendMorph.recordingClock = nil
                screen.window.layer.timeOffset = 0
                screen.window.layer.speed = 1
            }

            let (receipts, receipt) = AsyncStream<Void>.makeStream()
            screen.controller.thinkingTracker.observe(owner: screen) { event in
                if case .accepted = event {
                    receipt.yield(())
                    receipt.finish()
                }
            }
            defer { receipt.finish() }
            let sendFrame = clock.now
            let submit = try #require(screen.controller.submitForTesting())

            let motion = screen.bar.thinkingMotion
            let entries = screen.controller.collectionController.drawnEntriesForTesting
            // The sent row goes in above the working line's room, which stays
            // the chat's last row.
            let newest = entries.last { if case .fold(let line) = $0 { return line.style != .now }; return true }
            guard case .sent(let message)? = newest else {
                Issue.record("Frame one needs the optimistic row ready behind any send effect: \(entries.suffix(3).map(\.id))")
                return
            }
            #expect(message.text == "A new turn")
            #expect(screen.field.text.isEmpty)
            #expect((screen.controller.sendMorphFlight != nil) == effectOn)
            await submit.value
            var arrivals = receipts.makeAsyncIterator()
            try #require(await arrivals.next() != nil)
            #expect(screen.controller.composerSlot != .send)
            #expect(motion.state.phase == .accepted)
            #expect(motion.shotAt == sendFrame)
            clock.advance()
            #expect(motion.shotAt == sendFrame)
        }
    }

    /// Work that the chat didn't show comes into sight when the person chooses
    /// a level with more of it. It is of the reply, so the cloud goes first, and
    /// the drawing after that shows it.
    @Test(arguments: [Unseen.thought, .call, .growingThought])
    func showingTheWorkLetsTheCloudGoFirst(work: Unseen) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.acceptSend()
        try await screen.takeMessage()
        screen.computer.put(work.entries)
        try #require(await screen.until { screen.controller.heldMessages.contains { $0.messageID == "m26" } })
        #expect(screen.bar.thinkingMotion.state.phase == .accepted)
        let first = screen.firstDrawing { $0.id.hasPrefix("e:") && $0.id.contains(":m26#") }
        screen.controller.levelWiring.tuneFixture(ChatTranscriptFixture.everything)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .folding })
        #expect(first.cloud == nil)
        try #require(await screen.until { first.cloud != nil })
        #expect(first.cloud == .idle)
    }

    /// A message sent while the Fonso's words stream is in the chat in the
    /// frame of the tap, below those words, as a message sent at rest is.
    @Test func aSendDuringALiveReplyIsDrawnInTheTapFrame() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.acceptSend()
        try await screen.takeMessage()
        screen.writeReply()
        try #require(await screen.until { screen.growingWords != nil })
        screen.field.text = "One more thing"
        screen.controller.textViewDidChange(screen.field)
        screen.window.layoutIfNeeded()
        let submit = try #require(screen.controller.submitForTesting())
        let entries = screen.controller.collectionController.drawnEntriesForTesting
        let sent = entries.lastIndex { if case .sent(let message) = $0 { message.text == "One more thing" } else { false } }
        #expect(sent != nil, "the message is drawn in the frame it is sent")
        let words = entries.lastIndex { if case .display = $0 { true } else { false } }
        #expect(words != nil && sent.map { words! < $0 } == true,
                "the words it followed stay above it: \(entries.suffix(4).map(\.id))")
        await submit.value
    }

    /// A Fonso at rest proves nothing by itself: it can be at rest before it
    /// has taken the message. A thought of its own below the message proves
    /// that the run is over, also when the phone never heard that it worked.
    @Test func aRunNobodySawWorkingEndsTheCloudByWhatItLeft() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.acceptSend()
        try await screen.takeMessage(isWorking: false)
        #expect(screen.bar.thinkingMotion.state.phase == .accepted)
        screen.computer.put(Unseen.thought.entries)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
    }

    /// While the chat shows nothing of the reply, the cloud is all that says
    /// the Fonso is at it. Another message of the person's below changes
    /// nothing in that. Once the run is over, no cloud may stay behind.
    @Test(arguments: Unseen.allCases)
    func aRunThatShowsNothingKeepsTheCloudUntilItEnds(work: Unseen) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.acceptSend()
        try await screen.takeMessage()
        screen.computer.put(work.entries + [.person("One more thing", message: 27)])
        try #require(await screen.until { ChatScreenSupport.rowTexts(in: screen.window).contains("One more thing") })
        #expect(screen.bar.thinkingMotion.state.phase == .accepted, "nothing of the reply is in sight yet")
        if work == .halfAWord { screen.computer.withdraw("m26#0") }
        screen.computer.put(.chat(isWorking: false))
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        #expect(screen.workingLine == "")
    }

    /// What reaches the Fonso from others before it answers is no part of its
    /// reply, so the cloud waits on for the first words.
    @Test func anArrivalBelowTheMessageIsNotTheReply() async throws {
        let screen = try Screen(values: ChatTranscriptFixture.everything)
        defer { screen.close() }
        try await screen.acceptSend()
        try await screen.takeMessage()
        screen.computer.put(.arrival("The harbour check is done.", message: 26))
        try #require(await screen.until {
            screen.controller.drawnRows.contains { $0.id.hasPrefix("e:arrival:m26") }
        })
        #expect(screen.bar.thinkingMotion.state.phase == .accepted, "the cloud ended without a word of the reply")
        screen.computer.put(.passage(screen.reply, message: 27, writing: true))
        try #require(await screen.until { screen.growingWords != nil && screen.bar.thinkingMotion.state.phase == .idle })
    }

    /// A glass piece that is hidden by its track keeps a tenth of a point,
    /// never zero. A zero-size piece in the composer's glass container that
    /// starts to grow can make the container draw, for one frame, a pale
    /// square with sharp edges around the thinking cloud.
    @Test func aHiddenGlassPieceShrinksToATenthOfAPointNeverToZero() {
        let rect = CGRect(x: 10, y: 20, width: 8, height: 8)
        let hidden = ThinkingMotion.shownRect(rect, alpha: 0)
        #expect(hidden.width > 0 && hidden.height > 0)
        #expect(hidden.width <= 0.1 + 1e-9 && hidden.height <= 0.1 + 1e-9)
        #expect(abs(hidden.midX - rect.midX) < 1e-9 && abs(hidden.midY - rect.midY) < 1e-9)
        let vanishing = ThinkingMotion.shownRect(CGRect(x: 10, y: 20, width: 0.01, height: 0.01), alpha: 1)
        #expect(vanishing.width > 0 && vanishing.height > 0)
        #expect(ThinkingMotion.shownRect(rect, alpha: 1) == rect)
    }

    @Test func theRealBarOwnsTenHiddenGlassPiecesAtRestAndDoesNotCatchTouchesAboveIt() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let pieces = screen.descendants.filter { $0.accessibilityIdentifier?.hasPrefix("thinking-") == true }
        #expect(pieces.count == 10)
        #expect(pieces.allSatisfy { $0 is UIVisualEffectView && $0.alpha == 0 && !$0.isUserInteractionEnabled })
        let parent = try #require(pieces.first?.superview)
        #expect(pieces.allSatisfy { $0.superview === parent })
        #expect(parent.bounds.height >= screen.bar.bounds.height + 130)
        #expect(screen.bar.hitTest(CGPoint(x: 80, y: -30), with: nil) == nil)
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
    }

    private func screenForExpiredSend() throws -> (Screen, OutboxTestClock) {
        let clock = OutboxTestClock()
        return (try Screen(outbox: MessageOutbox(retryInterval: .seconds(3600), now: { clock.now })), clock)
    }

    @Test func uncertainSendFoldsTheBudAndStaysHiddenWhenReopened() async throws {
        let (screen, clock) = try screenForExpiredSend()
        defer { screen.close() }
        try await screen.send()
        try await Task.sleep(for: .milliseconds(700))
        try screen.renderCloud(name: "uncertain-in-flight")
        clock.now += MessageOutbox.resendWindow
        await screen.gate.dropConnection()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        let id = try #require(await screen.gate.messageID)
        #expect(screen.outbox.visibleProblem(for: id)?.kind == .uncertain)
        try screen.renderCloud(name: "uncertain-ended")
        screen.controller.viewWillDisappear(false)
        let reopened = try Screen(outbox: screen.outbox, session: screen.controller.session)
        defer { reopened.close() }
        try #require(await reopened.ready())
        #expect(reopened.bar.thinkingMotion.state.phase == .idle)
        #expect(reopened.thinkingPiecesAreHidden)
    }

    @Test func waitingSendFoldsTheBudBeforeTheAlertDelay() async throws {
        let screen = try Screen()
        defer { screen.close() }
        let clock = QueueClock(tracker: screen.controller.thinkingTracker)
        try await screen.send()
        await screen.gate.release(.notSent)
        try #require(await screen.until { clock.sleeps == [.seconds(3)] })
        #expect(screen.bar.thinkingMotion.state.phase == .sending)
        clock.advance(by: 3)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        #expect(screen.descendants.filter { $0.accessibilityIdentifier?.hasPrefix("thinking-") == true }.allSatisfy { $0.alpha == 0 })
    }

    @Test func aSendBehindAnAlreadyWaitingAttemptFoldsBeforeTheAlertDelay() async throws {
        let outbox = MessageOutbox(retryInterval: .seconds(3600), now: { .distantPast })
        let screen = try Screen(outbox: outbox)
        defer { screen.close() }
        let clock = QueueClock(tracker: screen.controller.thinkingTracker)
        try await screen.send()
        await screen.gate.release(.notSent)
        try #require(await screen.until { clock.sleeps == [.seconds(3)] })
        clock.advance(by: 3)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        try await screen.send()
        try #require(await screen.until { clock.sleeps == [.seconds(3), .seconds(3)] })
        #expect(screen.bar.thinkingMotion.state.phase == .sending)
        clock.advance(by: 3)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        try screen.renderCloud(name: "waiting-behind-ended-attempt")
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        #expect(screen.thinkingPiecesAreHidden)
    }

    @Test func deletingAnInFlightSendFoldsItsBud() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.send()
        try await Task.sleep(for: .milliseconds(700))
        let id = try #require(await screen.gate.messageID)
        try screen.renderCloud(name: "delete-in-flight")
        await screen.outbox.delete(recordID: id)
        try await Task.sleep(for: .milliseconds(150))
        try screen.renderCloud(name: "delete-folding")
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        #expect(screen.thinkingPiecesAreHidden)
        try screen.renderCloud(name: "delete-ended")
    }

    @Test func queuedAcceptanceFoldsUntilThePendingSendBecomesActive() async throws {
        let screen = try Screen()
        defer { screen.close() }
        let tracker = screen.controller.thinkingTracker
        let clock = QueueClock(tracker: tracker)
        let motion = screen.bar.thinkingMotion
        var presentations: [ThinkingState.Presentation] = []
        var shots: Set<TimeInterval> = []
        tracker.observe(owner: screen) { [weak motion] _ in
            guard let motion else { return }
            presentations.append(motion.state.presentation)
            if let at = motion.shotAt { shots.insert(at) }
        }
        try await screen.send()
        let id = try #require(await screen.gate.messageID)
        screen.computer.put(.waiting("A new turn", id: id))
        try #require(await screen.until { screen.controller.waitingEntries[id] != nil })
        let queuedGraceStarted = await screen.until { clock.sleeps == [.seconds(3)] && motion.state.phase == .accepted }
        try #require(queuedGraceStarted, "sleeps \(clock.sleeps), phase \(motion.state.phase), wait \(tracker.wait.map { "\($0.id) accepted \($0.acceptedAt != nil)" } ?? "none")")
        clock.advance(by: 2.75)
        tracker.reconcile()
        #expect(motion.state.presentation == .formed)
        try #require(await screen.until { clock.sleeps == [.seconds(3), .milliseconds(250)] })
        clock.advance(by: 0.25)
        // The model can go idle before Core Animation presents the hidden layers.
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        try screen.renderCloud(name: "queued-pending")
        #expect(screen.thinkingPiecesAreHidden)
        screen.computer.put(.chat(isWorking: true))
        try #require(await screen.until { screen.controller.isWorking })
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        screen.computer.store(id, message: 25)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
        #expect(motion.state.visible && motion.state.presentation == .formed)
        #expect(await screen.until { screen.workingLine == "" }, "the working line spoke beside the cloud that came back")
        #expect(shots.count == 1)
        #expect(presentations.filter { $0 == .shotAndBud }.count == 1)
        try screen.renderCloud(name: "queued-active")
    }

    /// The computer took the message and gave it back, because the account is at its limit. The Fonso never got it.
    @Test(arguments: ["refused", "unknown"]) func aSendThatTheComputerGivesBackFoldsItsCloud(state: String) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.send()
        let id = try #require(await screen.gate.messageID)
        await screen.gate.release(.delivered)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
        let now = Int(Date().timeIntervalSince1970 * 1000)
        screen.computer.put(.waiting("A new turn", id: id, state: state, state == "unknown" ? [:] : [
            "endedAtMs": now, "retryAfterMs": 900_000, "runnerCode": "account_limit_exhausted",
        ]))
        try #require(await screen.until { screen.controller.waitingEntries[id] != nil })
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        #expect(screen.controller.thinkingTracker.wait == nil)
        try screen.renderCloud(name: "given-back-\(state)")
    }

    @Test func shortQueueDoesNotFoldOrMoveTheConversation() async throws {
        let screen = try Screen()
        defer { screen.close() }
        let tracker = screen.controller.thinkingTracker
        let clock = QueueClock(tracker: tracker)
        let motion = screen.bar.thinkingMotion
        var events: [ThinkingState.Event] = []
        var presentations: [ThinkingState.Presentation] = []
        tracker.observe(owner: screen) { [weak motion] event in
            events.append(event)
            if let motion { presentations.append(motion.state.presentation) }
        }
        try await screen.send()
        let id = try #require(await screen.gate.messageID)
        try #require(await screen.until { screen.controller.thinkingClearance == ThinkingMotion.clearance })
        let inset = screen.list.contentInset.bottom
        let slideGeneration = screen.controller.thinkingSlideGeneration

        screen.computer.put(.chat(isWorking: true), .waiting("A new turn", id: id))
        try #require(await screen.until {
            screen.controller.waitingEntries[id] != nil && !screen.outbox.holds(recordID: id) && tracker.replyWait == nil
        })
        #expect(tracker.wait?.id == id)
        clock.advance(by: 2.75)
        screen.computer.store(id, message: 25)
        try #require(await screen.until {
            screen.controller.waitingEntries.isEmpty
                && tracker.replyWait?.id == id && motion.state.phase == .accepted
        })
        clock.advance(by: 1)
        tracker.reconcile()

        #expect(!events.contains(.failed(id: id)))
        #expect(!presentations.contains(.fold))
        #expect(screen.controller.thinkingSlideGeneration == slideGeneration)
        #expect(screen.list.contentInset.bottom == inset)
    }

    @Test func uncertainSendCanResumeOnlyAfterAcceptanceWhileWorking() async throws {
        let (screen, clock) = try screenForExpiredSend()
        defer { screen.close() }
        try await screen.send()
        let id = try #require(await screen.gate.messageID)
        clock.now += MessageOutbox.resendWindow
        await screen.gate.dropConnection()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        screen.computer.put(.waiting("A new turn", id: id))
        try #require(await screen.until { !screen.outbox.holds(recordID: id) })
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        screen.computer.put(.chat(isWorking: true))
        try #require(await screen.until { screen.controller.isWorking })
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        screen.computer.store(id, message: 25)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
    }

    @Test(arguments: [EnqueueMessageOutcome.notAuthorized, .notDelivered])
    func refusalAndNotDeliveredFoldTheBud(outcome: EnqueueMessageOutcome) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try await screen.send()
        await screen.gate.release(outcome)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        #expect(screen.thinkingPiecesAreHidden)
    }

    @Test func editingAnUncertainSendCannotReviveItsBudOnReturn() async throws {
        let (screen, clock) = try screenForExpiredSend()
        defer { screen.close() }
        try await screen.send()
        let id = try #require(await screen.gate.messageID)
        clock.now += MessageOutbox.resendWindow
        await screen.gate.dropConnection()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        try #require(await screen.outbox.takeForEditing(recordID: id) != nil)
        screen.controller.viewWillDisappear(false)
        screen.controller.viewDidAppear(false)
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        #expect(screen.thinkingPiecesAreHidden)
    }

    @Test func backgroundedUncertainSendStaysHiddenAfterRestoring() async throws {
        let (screen, clock) = try screenForExpiredSend()
        defer { screen.close() }
        try await screen.send()
        screen.visibility.foreground = false
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try #require(await screen.until { !screen.bar.thinkingMotion.state.visible })
        clock.now += MessageOutbox.resendWindow
        await screen.gate.dropConnection()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle && screen.thinkingPiecesAreHidden })
        screen.visibility.foreground = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try #require(await screen.until { screen.bar.thinkingMotion.state.visible })
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        #expect(screen.thinkingPiecesAreHidden)
    }

    @Test func roomOpensAndFailureClosesItWithoutEverShowingJump() async throws {
        let screen = try Screen()
        defer { screen.close() }
        let clock = QueueClock(tracker: screen.controller.thinkingTracker)
        let motion = screen.bar.thinkingMotion
        let (foldCompletion, completeFold) = AsyncStream<Void>.makeStream()
        defer { completeFold.finish() }
        var foldIsWaiting = false
        motion.waitForFold = {
            foldIsWaiting = true
            var completion = foldCompletion.makeAsyncIterator()
            guard await completion.next() != nil else { throw CancellationError() }
        }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.send()
        #expect(screen.bar.thinkingMotion.state.phase == .sending)
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        #expect(screen.list.sticksToBottom)
        #expect(screen.list.isAtNewest)
        // A retryable outcome starts the queue grace period before it can fold the bud.
        await screen.gate.release(.notSent)
        try #require(await screen.until { clock.sleeps == [.seconds(3)] })
        #expect(motion.state.phase == .sending)
        clock.advance(by: 3)
        try #require(await screen.until { foldIsWaiting })
        #expect(motion.state.phase == .folding)
        completeFold.yield(())
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        #expect(abs(screen.list.contentInset.bottom - inset) < 0.5)
        #expect(screen.list.isAtNewest)
        #expect(!screen.jumpWasShown)
        #expect(screen.descendants.filter { $0.accessibilityIdentifier?.hasPrefix("thinking-") == true }.allSatisfy { $0.alpha == 0 })
    }

    /// The room that the cloud held closes in the drawing that puts the
    /// reply's words into it, whether they are still being written or come all
    /// at once with the end of the run. Closed earlier, it leaves the chat
    /// for a moment with neither the cloud nor a word.
    @Test(arguments: [false, true])
    func firstWordsSpendTheRoomInTheSameDrawingThatShowsThem(live: Bool) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.acceptSend()
        try await screen.takeMessage()
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        let before = screen.list.contentOffset.y
        var closedWithoutWords = false
        screen.controller.onTranscriptRedrawForTesting = {
            if screen.controller.thinkingClearance == 0, !screen.drawsReply { closedWithoutWords = true }
        }
        if live { screen.writeReply() } else { screen.finishReply() }
        #expect(await screen.until {
            let hasWords = live ? screen.growingWords != nil : ChatScreenSupport.rowTexts(in: screen.window).contains(screen.reply)
            return hasWords && abs(screen.list.contentInset.bottom - inset) < 0.5
                && screen.bar.thinkingMotion.state.phase == .idle
        }, "\(screen.bar.thinkingMotion.state.phase), room \(screen.list.contentInset.bottom - inset), \(ChatScreenSupport.rowTexts(in: screen.window).suffix(4))")
        #expect(!closedWithoutWords, "the room closed before the reply had a row")
        #expect(screen.list.contentOffset.y >= before - 1, "the conversation moved down before making room for the reply")
        #expect(screen.list.isAtNewest)
        #expect(!screen.jumpWasShown)
    }

    /// While a send's cloud waits for the reply's first words, the chat's
    /// working line keeps its room but says nothing, so the cloud and the line
    /// never say the same thing twice. Once the first words are there, the
    /// line speaks below them for as long as the run goes on.
    @Test(arguments: ["everything", "conversation"])
    func theWorkingLineSpeaksOnlyOnceTheFirstWordsAreThere(level: String) async throws {
        let screen = try Screen(values: ChatTranscriptFixture.level(level))
        defer { screen.close() }
        try await screen.acceptSend()
        var spokeBesideTheCloud = false
        screen.controller.onTranscriptRedrawForTesting = {
            if screen.controller.thinkingTracker.wait != nil, screen.workingLine?.isEmpty == false { spokeBesideTheCloud = true }
        }
        try await screen.takeMessage()
        #expect(screen.workingLine == "", "the working line keeps its room and says nothing")
        #expect(screen.bar.thinkingMotion.state.phase == .accepted)

        screen.writeReply()
        #expect(await screen.until {
            guard screen.bar.thinkingMotion.state.phase == .idle, screen.growingWords != nil,
                  let line = screen.workingLine, !line.isEmpty else { return false }
            return ChatScreenSupport.rowTexts(in: screen.window).contains { $0.hasPrefix(line) }
        })
        #expect(!spokeBesideTheCloud, "the working line spoke while the cloud waited for the first words")
    }

    /// A first chunk shorter than the room fills the space the bubble used:
    /// the conversation above it doesn't move, at any point of the handover.
    @Test func aShortFirstChunkFillsTheRoomWithoutMovingTheConversation() async throws {
        let screen = try Screen(reply: "Yes. ")
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.acceptSend()
        try await screen.takeMessage()
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        try #require(await screen.until { !screen.list.isDecelerating && screen.list.isAtNewest })
        let before = screen.list.contentOffset.y
        screen.writeReply()
        var lowest = before
        let handedOver = await screen.until {
            lowest = min(lowest, screen.list.contentOffset.y)
            return screen.growingWords != nil && abs(screen.list.contentInset.bottom - inset) < 0.5
        }
        #expect(handedOver)
        #expect(lowest >= before - 1, "the conversation moved down \(before - lowest)pt when the reply took the room")
        // The working line speaks in a drawing of its own; the conversation
        // stays where it was.
        #expect(await screen.until { screen.workingLine?.isEmpty == false })
        screen.window.layoutIfNeeded()
        #expect(abs(screen.list.contentOffset.y - before) < 1, "a reply shorter than the room moved the conversation")
        #expect(!screen.jumpWasShown)
    }

    @Test func aSteeringSendHasNeitherShotNorBubbles() async throws {
        let screen = try Screen()
        defer { screen.close() }
        screen.computer.put(.chat(isWorking: true))
        screen.writeReply()
        try #require(await screen.until { screen.growingWords != nil })
        try await screen.send()
        #expect(screen.bar.thinkingMotion.state.phase == .idle)
        #expect(screen.bar.thinkingMotion.state.presentation == .hidden)
        await screen.gate.release(.delivered)
    }

    @Test func openingAndClosingRoomPreservesAReaderWhoScrolledUp() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.send()
        try #require(await screen.until {
            screen.list.allowsEndReporting && ChatScreenSupport.rowTexts(in: screen.window).contains("A new turn")
        })
        screen.controller.isInView = false
        screen.list.delegate?.scrollViewWillBeginDragging?(screen.list)
        screen.list.contentOffset.y -= 180
        let offset = screen.list.contentOffset.y
        screen.controller.isInView = true
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        #expect(abs(screen.list.contentOffset.y - offset) < 1)
        #expect(!screen.list.sticksToBottom)
        await screen.gate.release(.notSent)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        #expect(abs(screen.list.contentOffset.y - offset) < 1)
        #expect(!screen.list.sticksToBottom)
    }

    @Test func leavingStopsAllTracksAndReturningShowsFormedGlassWithoutAShot() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        try await screen.send()
        screen.controller.isInView = false
        #expect(screen.bar.thinkingMotion.state.presentation == .hidden)
        #expect(screen.descendants.filter { $0.accessibilityIdentifier?.hasPrefix("thinking-") == true }
            .allSatisfy { $0.layer.animationKeys() == nil && $0.alpha == 0 })
        await screen.gate.release(.delivered)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
        screen.controller.isInView = true
        #expect(screen.bar.thinkingMotion.state.presentation == .formed)
        #expect(screen.view("thinking-bridge")?.alpha == 0)
        #expect(screen.view("thinking-lobe-0")?.alpha == 1)
        try await screen.takeMessage()
        screen.finishReply()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
    }

    /// While the reader reads back up the chat, the cloud would float over the
    /// messages they scrolled to. It tucks into the creature and keeps its room
    /// under the last message, and grows again, without the send's shot, once
    /// the reader is back at the newest message.
    @Test func scrollingAwayTucksTheCloudInAndComingBackGrowsItAgain() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.send()
        await screen.gate.release(.delivered)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        // The room's own slide never counts as the reader leaving.
        try #require(await screen.until { !screen.controller.thinkingSliding })
        screen.list.delegate?.scrollViewWillBeginDragging?(screen.list)
        screen.list.contentOffset.y -= 180
        screen.list.delegate?.scrollViewDidScroll?(screen.list)
        screen.list.delegate?.scrollViewDidEndDragging?(screen.list, willDecelerate: false)
        try #require(await screen.until { screen.controller.isAwayFromNewest })
        #expect(screen.bar.thinkingMotion.state.presentation == .hidden)
        #expect(screen.bar.thinkingMotion.state.phase == .accepted)
        #expect(abs(screen.list.contentInset.bottom - inset - 62) < 0.5)
        try #require(await screen.until { screen.view("thinking-lobe-0")?.alpha == 0 })
        screen.controller.jumpTapped()
        try #require(await screen.until { !screen.controller.isAwayFromNewest })
        #expect(screen.bar.thinkingMotion.state.presentation == .formed)
        try #require(await screen.until { screen.view("thinking-lobe-0")?.alpha == 1 })
        try await screen.takeMessage()
        screen.finishReply()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
    }

    @Test func theTapBuildsTheShotAndLeavesTheBudForTheNextTurn() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        screen.field.text = "A new turn"
        screen.controller.textViewDidChange(screen.field)
        screen.window.layoutIfNeeded()
        // UIKit's keyframes land on the piece's layer under their own keys;
        // the thinking motion's own Core Animation tracks are "thinking." keys.
        func uikitKeys(_ id: String) -> [String] {
            (screen.view(id)?.layer.animationKeys() ?? []).filter { !$0.hasPrefix("thinking.") }
        }
        screen.sendButton.sendActions(for: .touchUpInside)
        #expect(!uikitKeys("thinking-stretch").isEmpty)
        #expect(uikitKeys("thinking-dot-1").isEmpty)
        try #require(await screen.until { !uikitKeys("thinking-dot-1").isEmpty })
    }

    @Test func reduceMotionUsesOnlyTheHaloAndFadesItOnFailure() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        screen.bar.receiveThinking(.reduceMotion(true))
        try await screen.send()
        #expect(screen.bar.thinkingMotion.state.presentation == .glow)
        #expect(screen.view("thinking-halo")?.alpha == 1)
        #expect(screen.view("thinking-dot-1")?.alpha == 0)
        #expect(screen.view("thinking-stretch")?.layer.animationKeys() == nil)
        #expect(screen.list.contentInset.bottom == inset)
        await screen.gate.release(.notAuthorized)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .idle })
        #expect(screen.view("thinking-halo")?.alpha == 0)
    }

    /// The first words stand where the cloud was, so a paced reply waits with
    /// them until the cloud has gone back into the creature. Drawn earlier,
    /// they lie under its glass for the third of a second that takes. With
    /// Reduce Motion there is no cloud to wait for.
    @Test(arguments: [false, true])
    func firstWordsWaitForTheFoldUnlessMotionIsReduced(reduced: Bool) async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        screen.bar.receiveThinking(.reduceMotion(reduced))
        try await screen.send()
        await screen.gate.release(.delivered)
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .accepted })
        if !reduced {
            try #require(await screen.until { screen.list.contentInset.bottom > 100 })
        }
        try await screen.takeMessage()
        let first = screen.firstDrawing { $0.id == Screen.replyID }
        screen.writeReply()
        try #require(await screen.until { first.cloud != nil })
        if reduced {
            #expect(first.cloud == .folding, "Reduce Motion should show the words before the fold timer finishes")
        } else {
            #expect(first.cloud == .idle, "the first words stood under the cloud while it was still folding")
        }
    }

    /// A failed attempt at a reply is taken back, and that can happen while
    /// the cloud goes over into its first words.
    @Test func aReplyTakenBackDuringTheFoldLeavesNeitherWordsNorRoom() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.acceptSend()
        try await screen.takeMessage()
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        screen.writeReply()
        try #require(await screen.until { screen.bar.thinkingMotion.state.phase == .folding })
        screen.computer.withdraw("m26#0")
        try #require(await screen.until {
            abs(screen.list.contentInset.bottom - inset) < 0.5
                && screen.bar.thinkingMotion.state.phase == .idle && screen.workingLine?.isEmpty == false
        })
        #expect(!screen.drawsReply && screen.growingWords == nil)
        #expect(!screen.jumpWasShown)
    }

    @Test func roomHandoverNeverReportsLeavingNewest() async throws {
        let screen = try Screen(reply: "Yes. ", paced: false)
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.acceptSend()
        try await screen.takeMessage()
        try #require(await screen.until { abs(screen.list.contentInset.bottom - inset - 62) < 0.5 })
        let transcript = try #require(screen.list.delegate as? TranscriptCollectionController)
        var values: [Bool] = []
        transcript.onAtNewestChanged = { values.append($0) }
        screen.writeReply()
        try #require(await screen.until {
            screen.growingWords == "Yes." && abs(screen.list.contentInset.bottom - inset) < 0.5
                && screen.bar.thinkingMotion.state.phase == .idle
        })
        #expect(!values.contains(false), "handover reported at-newest values: \(values)")
        #expect(screen.list.isAtNewest)
    }

    /// A message that is sent while the Fonso writes stands below its words,
    /// and the words go on in the row they have.
    @Test func aReplyAboveASteeringSendKeepsGrowingInPlace() async throws {
        let screen = try Screen(reply: "The first received reply. ")
        defer { screen.close() }
        try #require(await screen.ready())
        screen.computer.put(.chat(isWorking: true))
        screen.writeReply()
        try #require(await screen.until { screen.growingWords == "The first received reply." })
        try await screen.send()
        await screen.gate.release(.delivered)
        try await screen.takeMessage(as: 27)
        let sent = AlfonChatEntry.sentID(try #require(await screen.gate.messageID))
        let whole = screen.reply + "More words arrive slowly above the steering message, without becoming another row. "
        var steps: [String] = []
        var isInPlace = true
        screen.controller.onTranscriptRedrawForTesting = {
            let rows = screen.controller.drawnRows
            let places = rows.indices.filter { rows[$0].id == Screen.replyID }
            guard places.count == 1, let place = places.first, case .display(_, let display) = rows[place],
                  let below = rows.firstIndex(where: { $0.id == sent }), place < below else { return isInPlace = false }
            if steps.last != display.text { steps.append(display.text) }
        }
        screen.computer.put(.passage(whole, message: 26, writing: true))
        try #require(await screen.until { steps.last == whole })
        #expect(isInPlace)
        #expect(steps.count >= 3)
        #expect(screen.growingWords == whole.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test(arguments: [false, true])
    func aShortReplyCannotMoveAReaderNearNewestDownWhenTheLatchIsOff(paced: Bool) async throws {
        let screen = try Screen(reply: "Yes. ", paced: paced)
        defer { screen.close() }
        try #require(await screen.ready())
        let inset = screen.list.contentInset.bottom
        try await screen.acceptSend()
        try await screen.takeMessage()
        try #require(await screen.until {
            abs(screen.list.contentInset.bottom - inset - 62) < 0.5
                && !(screen.list.layer.animationKeys()?.contains { $0.hasPrefix("transcript-drawing-slide-") } ?? false)
        })
        screen.list.sticksToBottom = false
        screen.list.contentOffset.y -= 10
        let before = screen.list.contentOffset.y
        let anchor = try #require(screen.list.indexPathsForVisibleItems.sorted().first)
        let beforeFrame = try #require(screen.list.layoutAttributesForItem(at: anchor)?.frame)
        let beforeY = screen.list.convert(beforeFrame, to: screen.window).minY
        var lowest = before
        screen.writeReply()
        try #require(await screen.until {
            lowest = min(lowest, screen.list.contentOffset.y)
            return screen.growingWords == "Yes." && abs(screen.list.contentInset.bottom - inset) < 0.5
        })
        let afterFrame = try #require(screen.list.layoutAttributesForItem(at: anchor)?.frame)
        #expect(lowest >= before - 0.5, "the handover moved down by \(before - lowest)pt")
        #expect(screen.list.convert(afterFrame, to: screen.window).minY <= beforeY + 0.5)
        #expect(!screen.list.sticksToBottom, "padding the reply must not change the reader's newest latch")
    }

    @Test func positioningNewestNeverPublishesAFalseReaderLatchToLayout() async throws {
        let screen = try Screen()
        defer { screen.close() }
        try #require(await screen.ready())
        let layout = LatchObservingLayout()
        layout.minimumLineSpacing = 0
        layout.estimatedItemSize = .zero
        screen.list.setCollectionViewLayout(layout, animated: false)
        var duringLayout: [Bool] = []
        layout.onPrepare = { duringLayout.append(screen.list.sticksToBottom) }
        layout.invalidateLayout()
        screen.list.positionAtNewest()
        try #require(!duringLayout.isEmpty)
        #expect(duringLayout.allSatisfy { $0 }, "programmatic layout observed newest latches: \(duringLayout)")
        #expect(screen.list.sticksToBottom)
        layout.onPrepare = nil
    }

    @MainActor
    private final class LatchObservingLayout: UICollectionViewFlowLayout {
        var onPrepare: (() -> Void)?
        override func prepare() {
            super.prepare()
            onPrepare?()
        }
    }

    @MainActor
    private final class Visibility {
        var foreground = true
    }

    @MainActor
    private final class QueueClock {
        private var now: TimeInterval = 0
        private var wakeup: AsyncStream<Void>.Continuation?
        private(set) var sleeps: [Duration] = []

        init(tracker: ThinkingSendTracker) {
            tracker.queueNow = { self.now }
            tracker.waitForQueueGrace = { try await self.sleep($0) }
        }

        func advance(by seconds: TimeInterval) {
            now += seconds
            wakeup?.yield(())
        }

        private func sleep(_ duration: Duration) async throws {
            let (stream, wakeup) = AsyncStream<Void>.makeStream()
            self.wakeup = wakeup
            sleeps.append(duration)
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }
    }

    /// What a chat that shows only messages leaves out of a reply, and what it
    /// can't show yet.
    enum Unseen: String, CaseIterable, Sendable {
        case nothing, thought, call, growingThought, halfAWord

        var entries: [ChatListSample] {
            switch self {
            case .nothing: []
            case .thought: [.thinking("A thought about it.", message: 26)]
            case .call: [.call("read", message: 26, input: ["filePath": "/tmp/notes.md"])]
            case .growingThought: [.thinking("Let me think it through.", message: 26, writing: true)]
            case .halfAWord: [.passage("He", message: 26, writing: true)]
            }
        }
    }

    /// The cloud's phase after the drawing that first showed a certain row.
    @MainActor
    private final class FirstDrawing {
        var cloud: ThinkingState.Phase?
    }

    /// A chat with 24 messages. The one that is sent becomes its 25th, and the
    /// reply its 26th.
    @MainActor
    private final class Screen {
        static let replyID = "e:passage:m26#0"

        let reply: String
        let computer: ChatListComputer
        let gate: ThinkingReceiptGate
        let outbox: MessageOutbox
        let visibility = Visibility()
        let window: UIWindow
        let controller: AlfonChatViewController
        let bar: ScreenComposerContainer
        let field: ComposerTextField
        let sendButton: UIButton
        let list: TranscriptCollectionView
        let jump: UIView
        var jumpWasShown = false

        /// A reply that is still being written holds back its last word, so
        /// one that a test wants to see whole ends in a space.
        init(reply: String = String(repeating: "Here are the first words of the reply. ", count: 6),
             paced: Bool = true, values: ChatLevelsTable.Values? = nil,
             outbox: MessageOutbox = MessageOutbox(retryInterval: .seconds(3600)),
             session: String = "thinking-\(UUID())", agentLabel: String = "Thinking fixture",
             acceptsImmediately: Bool = false) throws {
            self.reply = reply
            self.outbox = outbox
            gate = ThinkingReceiptGate(acceptsImmediately: acceptsImmediately)
            let visibility = self.visibility
            computer = ChatListComputer((0..<24).map { index -> ChatListSample in
                let text = "History \(index). " + String(repeating: "Earlier words. ", count: 6)
                return index.isMultiple(of: 2) ? .person(text, message: index + 1) : .passage(text, message: index + 1)
            } + [.chat(isWorking: false)])
            controller = AlfonChatViewController(
                agentLabel: agentLabel, session: session, sender: gate, client: computer,
                harness: ConversationHarness.chat, levelWiring: .fixture(values: values ?? ChatTranscriptFixture.messagesOnly),
                store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                outbox: outbox, copies: .scratch, isForeground: { visibility.foreground }, pacesWords: paced)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            controller.viewWillAppear(false)
            controller.viewDidAppear(false)
            window.layoutIfNeeded()
            bar = try #require(Self.all(in: window).compactMap { $0 as? ScreenComposerContainer }.first)
            field = try #require(Self.all(in: window).compactMap { $0 as? ComposerTextField }.first)
            sendButton = try #require(Self.all(in: window).first { $0.accessibilityIdentifier == "message-composer-send" } as? UIButton)
            list = try #require(Self.all(in: window).compactMap { $0 as? TranscriptCollectionView }.first)
            jump = try #require(Self.all(in: window).first { $0.accessibilityIdentifier == "jump-to-newest" })
            bar.receiveThinking(.reduceMotion(false))
        }

        var descendants: [UIView] { Self.all(in: window) }
        var thinkingPiecesAreHidden: Bool {
            let pieces = descendants.filter { $0.accessibilityIdentifier?.hasPrefix("thinking-") == true }
            return pieces.count == 10 && pieces.allSatisfy { $0.alpha == 0 && ($0.layer.presentation()?.opacity ?? 0) == 0 }
        }
        /// What the line at the chat's end says: nothing while it only keeps
        /// its room, nil when there is no such line.
        var workingLine: String? {
            guard case .fold(let line)? = controller.drawnRows.last, line.style == .now else { return nil }
            return line.title
        }
        /// The words of the reply that is being written, as they stand on the
        /// screen.
        var growingWords: String? {
            ChatScreenSupport.inFlightText(in: window)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var drawsReply: Bool { controller.drawnRows.contains { $0.id == Self.replyID } }
        func renderCloud(name: String) throws {
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            if let directory = try TestRenders.folder("thinking-cloud-renders") {
                let url = directory.appendingPathComponent(name + ".png")
                try data.write(to: url)
                print("Thinking cloud render: \(url.path)")
            }
        }
        func acceptSend() async throws {
            try #require(await ready())
            try await send()
            await gate.release(.delivered)
            try #require(await until { self.bar.thinkingMotion.state.phase == .accepted })
            try #require(await until { self.list.contentInset.bottom > 100 })
        }
        /// The sent message gets its place in the chat, and the Fonso begins
        /// to work on it.
        func takeMessage(as number: Int = 25, isWorking: Bool = true) async throws {
            let id = try #require(await gate.messageID)
            computer.put(.person("A new turn", message: number, id: id), .chat(isWorking: isWorking))
            try #require(await until {
                self.controller.listedSends.contains(id) && self.controller.isWorking == isWorking
                    && !self.controller.isPreparingRows
            })
        }
        /// The Fonso writes all of the reply's words and goes on writing.
        func writeReply() { computer.put(.passage(reply, message: 26, writing: true)) }
        /// The reply is finished, and the run with it.
        func finishReply() { computer.put(.passage(reply, message: 26), .chat(isWorking: false)) }
        func firstDrawing(with isShown: @escaping (AlfonChatEntry) -> Bool) -> FirstDrawing {
            let first = FirstDrawing()
            controller.onTranscriptRedrawForTesting = { [weak self] in
                guard let self, first.cloud == nil, self.controller.drawnRows.contains(where: isShown) else { return }
                first.cloud = self.bar.thinkingMotion.state.phase
            }
            return first
        }
        func view(_ id: String) -> UIView? { descendants.first { $0.accessibilityIdentifier == id } }
        func ready() async -> Bool {
            // The chat's rows are made off the main thread; until they are
            // there, the list has no section to count.
            await until {
                self.controller.isReadyForSubmitTesting && !self.controller.isPreparingRows && self.list.numberOfSections > 0
                    && self.list.numberOfItems(inSection: 0) > 0
            }
        }
        func send() async throws {
            try #require(await ready())
            field.text = "A new turn"
            controller.textViewDidChange(field)
            window.layoutIfNeeded()
            try #require(sendButton.isEnabled)
            sendButton.sendActions(for: .touchUpInside)
            try #require(await until { self.controller.isReadyForSubmitTesting && self.field.isEditable })
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while await gate.messageID == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(await gate.messageID != nil)
        }
        func until(_ predicate: @MainActor () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            repeat {
                window.layoutIfNeeded()
                list.layoutIfNeeded()
                jumpWasShown = jumpWasShown || jump.alpha > 0.001 || (jump.layer.presentation()?.opacity ?? 0) > 0.001
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            return predicate()
        }
        func close() {
            controller.onTranscriptRedrawForTesting = nil
            Task { await gate.release(.notSent) }
            controller.viewWillDisappear(false)
            window.isHidden = true
            outbox.stop()
        }
        private static func all(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap { all(in: $0) } }
    }
}
