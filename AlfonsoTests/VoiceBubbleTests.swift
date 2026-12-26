import AvatarKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// The sent message's microphone mark, and the message bar's voice strip,
/// with light and dark renders written to /private/tmp/voice-renders.
@MainActor
@Suite(.serialized)
struct VoiceBubbleTests {
    private static var window: UIWindow?
    static let renders = URL(fileURLWithPath: "/private/tmp/voice-renders", isDirectory: true)

    private func spokenRecord() -> SentMessage {
        var sent = SentMessage(id: "voice-sent-1", text: "Please open the example project.")
        sent.fromRecording = true
        sent.deliveredAt = Date()
        return sent
    }

    // MARK: Record and timeline

    @Test func theSpokenFlagIsKeptWithTheRecordAndOldRecordsReadAsTyped() throws {
        let data = try JSONEncoder().encode(spokenRecord())
        #expect(try JSONDecoder().decode(SentMessage.self, from: data).fromRecording)
        let older = Data(#"{"id":"a","text":"typed","sentAt":0}"#.utf8)
        #expect(try JSONDecoder().decode(SentMessage.self, from: older).fromRecording == false)
    }

    /// The message a spoken recording becomes keeps the mark, matched by the id it
    /// was sent under; another message doesn't get it.
    @Test func theLandedTurnKeepsTheMarkByItsClientMessageID() async throws {
        let sent = spokenRecord()
        let entries = [
            ChatListSample.person(sent.text, message: 1, id: sent.id),
            ChatListSample.person("Typed.", message: 2, id: "typed-1"),
        ]
        let rows = try await ChatScreenSupport.drawnRows(entries, sent: [sent])
        let marks = rows.compactMap { entry -> (String, Bool)? in
            guard case let .turn(message) = entry else { return nil }
            return (message.text, message.fromRecording)
        }
        #expect(marks.map(\.0) == [sent.text, "Typed."])
        #expect(marks.map(\.1) == [true, false])
    }

    /// The page width that fits the words on one line but leaves no space
    /// on that line for the microphone.
    private func fullLastLineRowWidth(for text: String) -> CGFloat {
        let key = AgentProseCache.StringKey(
            markdown: text, pointSize: UserMessageBubbleView.fontSize, lineSpacing: 0,
            blockSpacing: UserMessageBubbleView.blockSpacing)
        let natural = AgentProseCache.size(key: key, width: AgentProseCache.unboundedWidth).width
        return ceil(natural) - ComposerMetrics.chatTextWidth(pageWidth: 0)
    }

    /// The mark rides the last line, like a messenger's time stamp, when it
    /// fits there and adds no height; when the last line is too full it takes
    /// a line of its own. Either way the row is measured before insertion
    /// (`height(entry:width:)`) at exactly the height it draws.
    @Test(arguments: ["fits", "wraps"])
    func theMarkSharesTheLastLineWhenItFitsAndTheRowDrawsAtItsMeasuredHeight(_ fit: String) throws {
        let sent = { var sent = spokenRecord(); sent.deliveredAt = nil; return sent }()
        let full = fullLastLineRowWidth(for: sent.text)
        let width = fit == "fits" ? full + 40 : full
        let contentWidth = width - TranscriptRowView.horizontalPadding * 2
        let placement = UserMessageBubbleView.spokenMarkPlacement(for: sent.text, width: contentWidth)
        #expect(placement.inline == (fit == "fits"), "width \(width)")

        let typed = UserMessageBubbleView.height(for: sent.text, width: contentWidth)
        let spoken = UserMessageBubbleView.height(for: sent.text, width: contentWidth, spoken: true)
        let ownLine = UserMessageBubbleView.spokenMarkHeight + UserMessageBubbleView.spokenMarkSpacing
        #expect(spoken == (placement.inline ? typed : typed + ownLine))

        let entry = AlfonChatEntry.sent(sent)
        let height = TranscriptRowView.height(entry: entry, width: width)
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        row.render(entry: entry) { _ in }
        let host = try host(row, width: width, height: height, style: .light)
        let fitting = row.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(height - fitting) < 0.5)
        let bubble = try #require(descendants(of: UserMessageBubbleView.self, in: row).first)
        #expect(!bubble.spokenMark.isHidden)
        #expect(abs(bubble.capsule.bounds.height - spoken) < 0.5, "the bubble isn't the measured height")
        let mark = bubble.spokenMark.convert(bubble.spokenMark.bounds, to: bubble.capsule)
        #expect(bubble.capsule.bounds.contains(mark), "the mark is drawn outside its bubble")
        if placement.inline {
            // On the last line: above the bubble's bottom padding, and after the words.
            #expect(mark.maxY <= bubble.capsule.bounds.height - UserMessageBubbleView.padding)
            #expect(abs(bubble.capsule.bounds.width - (placement.contentWidth + UserMessageBubbleView.padding * 2)) < 1)
        } else {
            // Below the words, on its own line.
            #expect(mark.minY >= typed - UserMessageBubbleView.padding)
        }
        host.isHidden = true
    }

    // MARK: The message bar

    @Test func theStripStandsInForTheTextAndGoesAgain() {
        let field = ComposerTextField()
        let bar = ScreenComposerContainer(field: field)
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: 80)
        bar.setVoiceStrip(.transcribing)
        #expect(bar.voiceStrip.superview != nil && field.alpha == 0)
        #expect(bar.voiceStrip.shownText == "Turning it into text…")
        #expect(bar.voiceStrip.buttonTitles == ["Cancel"] && bar.voiceStrip.filledButtonTitle == nil)
        bar.setVoiceStrip(.failed(sentence: VoiceFailureWording.generic))
        #expect(bar.voiceStrip.buttonTitles == ["Discard", "Try again"])
        #expect(bar.voiceStrip.filledButtonTitle == "Try again")
        bar.setVoiceStrip(.recording(elapsed: 65, cancelArmed: false))
        #expect(bar.voiceStrip.shownTimer == "1:05" && bar.voiceStrip.shownText == nil)
        bar.setVoiceStrip(.recording(elapsed: 65, cancelArmed: true))
        #expect(bar.voiceStrip.shownText == "Release to cancel" && bar.voiceStrip.showsTrash)
        bar.setVoiceStrip(.hidden)
        #expect(bar.voiceStrip.superview == nil && field.alpha == 1)
    }

    /// The level is drawn as rounded bars 3 points wide and 2 apart, the
    /// newest at the right edge, and a new reading slides the rest left.
    @Test func theLevelIsRoundedBarsWithTheNewestAtTheRight() {
        let bars = VoiceLevelBarsView(frame: CGRect(x: 0, y: 0, width: 49, height: 22))
        bars.setLevels([0, 0.5, 1])
        #expect(bars.barCount == 10)
        let frames = bars.barFrames
        #expect(frames.count == 3)
        #expect(frames.allSatisfy { $0.width == 3 })
        #expect(frames.last?.maxX == 49)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $1.minX - $0.maxX == 2 })
        #expect(frames.map(\.height) == [3, 11, 22], "silence is a dot, full is the view's height")
        bars.push(0.25)
        #expect(bars.barFrames.last?.height == 5.5)
        #expect(bars.barFrames.dropLast().last?.height == 22, "the earlier reading moved left")
        bars.setLevels(Array(repeating: 0.5, count: 40))
        #expect(bars.barFrames.count == 10, "only the bars that fit are drawn")
    }

    // MARK: Renders

    private func host(_ view: UIView, width: CGFloat, height: CGFloat, style: UIUserInterfaceStyle) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.frame = CGRect(x: 0, y: 0, width: width, height: height + 40)
        let controller = UIViewController()
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = controller
        controller.view.addSubview(view)
        window.isHidden = false
        Self.window = window
        controller.view.layoutIfNeeded()
        view.layoutIfNeeded()
        view.layoutIfNeeded()
        return window
    }

    private func write(_ window: UIWindow, name: String) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        let view = try #require(window.rootViewController?.view)
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try FileManager.default.createDirectory(at: Self.renders, withIntermediateDirectories: true)
        let url = Self.renders.appendingPathComponent("\(name).png")
        try #require(image.pngData()).write(to: url)
        print("voice render: \(url.path)")
    }

    /// The pinned wild creature `wild-port-0007`, drawn as the home screen
    /// draws the message bar's creature: dock size, without its ground shadow.
    private static func creature() async throws -> UIImage {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/avatarkit-wild-v1")
        let genome = try String(contentsOf: folder.appendingPathComponent("wild-port-0007.hex"), encoding: .utf8)
        let avatar = ResolvedAgentAvatar(
            agentId: "ada", fingerprint: "voice-render-ada",
            genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
        let side = AlfonsoDockView.restingDiameter
        let request = AvatarRenderer.Request(
            avatar: avatar, size: CGSize(width: side, height: side), scale: 3, withoutGroundShadow: true)
        let renderer = AvatarRenderer()
        await renderer.prepare([request])
        return try #require(renderer.image(request))
    }

    @Test(arguments: ["recording", "release-to-cancel", "transcribing", "text-in-field", "failed"])
    func theMessageBarRenders(_ state: String) async throws {
        let creature = try await Self.creature()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let field = ComposerTextField()
            field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
            field.backgroundColor = .clear
            field.placeholder = "Message Ada"
            let bar = ScreenComposerContainer(field: field)
            bar.setLeadingAvatar(creature)
            bar.setChrome(
                attachOffered: false, attachEnabled: true, attachmentSources: .none,
                hasSendControl: state == "text-in-field", isSending: false, attachments: [])
            bar.setLayout(editing: false, stacked: false, hasSendControl: state == "text-in-field", hasAttachments: false)
            bar.setVoiceRecordingOffered(true)
            let width: CGFloat = 402
            let height = bar.requiredHeight
            bar.frame = CGRect(x: 0, y: 20, width: width, height: height)
            switch state {
            case "recording":
                bar.setVoiceStrip(.recording(elapsed: 6, cancelArmed: false))
                // The recorded speech trace, replayed reading by reading as the
                // recorder delivers it, through the recorder's own mapping.
                for decibels in try VoiceLevelTrace.averagePower() {
                    bar.voiceStrip.levelBars.push(VoiceRecorder.level(fromDecibels: decibels))
                }
            case "release-to-cancel":
                bar.setVoiceStrip(.recording(elapsed: 12, cancelArmed: true))
            case "transcribing":
                bar.setVoiceStrip(.transcribing)
            case "failed":
                bar.setVoiceStrip(.failed(sentence: VoiceFailureWording.generic))
            default:
                // A typed draft with the transcribed words placed after it.
                field.text = VoiceDraftSpans.insertion(of: "open the project.", into: "Hi,", at: 3).draft
                field.refreshPlaceholder()
            }
            let window = try host(bar, width: width, height: height + 20, style: style)
            #expect(bar.voiceStrip.sentenceIsWhole, "\(state): the sentence is cut short")
            try write(window, name: "\(state)-\(style == .dark ? "dark" : "light")")
            window.isHidden = true
        }
    }

    @Test func theSentBubbleRenders() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let width: CGFloat = 402
            let entry = AlfonChatEntry.sent(spokenRecord())
            let height = TranscriptRowView.height(entry: entry, width: width)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 20, width: width, height: height))
            row.render(entry: entry) { _ in }
            let window = try host(row, width: width, height: height, style: style)
            try write(window, name: "sent-bubble-\(style == .dark ? "dark" : "light")")
            window.isHidden = true
        }
    }

    private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { view -> [T] in
            let own: [T] = (view as? T).map { [$0] } ?? []
            return own + descendants(of: type, in: view)
        }
    }
}

/// The speech level trace held in `Fixtures/voice-level-trace`: average power
/// in decibels below the loudest sound the recording can hold, ten readings
/// a second, as `AVAudioRecorder.averagePower` reports it. The fixture's `source` member says how it was made.
enum VoiceLevelTrace {
    static func averagePower() throws -> [Float] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/voice-level-trace/speech-average-power.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["readings_per_second"] as? Int == 10)
        let values = try #require(object["average_power_db"] as? [NSNumber])
        return values.map(\.floatValue)
    }
}

/// The recorder's loudness reading becomes a bar height that follows the voice.
struct VoiceLevelMappingTests {
    @Test func knownLoudnessesMapToTheirHeights() {
        #expect(VoiceRecorder.level(fromDecibels: -160) == 0)
        #expect(VoiceRecorder.level(fromDecibels: -.infinity) == 0)
        #expect(VoiceRecorder.level(fromDecibels: -50) == 0)
        #expect(VoiceRecorder.level(fromDecibels: -10) == 1)
        #expect(VoiceRecorder.level(fromDecibels: 0) == 1)
        #expect(abs(VoiceRecorder.level(fromDecibels: -30) - 0.3536) < 0.001)
        #expect(abs(VoiceRecorder.level(fromDecibels: -20) - 0.6495) < 0.001)
    }

    /// Replayed speech rises and falls: pauses at the floor, loud syllables
    /// near the top, and a wide spread between softer and louder speech.
    /// The old straight line from -50 to 0 dB drew this trace's syllables
    /// (-20 to -12 dB) between 0.6 and 0.76 and never above 0.8.
    @Test func recordedSpeechRisesAndFalls() throws {
        let levels = try VoiceLevelTrace.averagePower().map(VoiceRecorder.level(fromDecibels:))
        #expect(levels.count == 65)
        let spoken = levels.filter { $0 > 0.05 }
        let pauses = levels.filter { $0 <= 0.05 }
        #expect(pauses.count >= 15, "the trace's pauses don't read as silence")
        #expect(pauses.allSatisfy { $0 == 0 })
        #expect((spoken.max() ?? 0) >= 0.85, "loud syllables don't reach near the top")
        #expect((spoken.max() ?? 0) - (spoken.min() ?? 0) >= 0.5, "speech is flattened into a band")
    }
}
