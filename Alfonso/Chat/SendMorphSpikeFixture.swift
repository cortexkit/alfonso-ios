#if DEBUG
import SignedKit
import UIKit

/// An offline chat for recording the send effect on a simulator.
///
/// Reached through the transcript image viewer's DEBUG launch route with
/// `ALFONSO_SEND_MORPH_SPIKE` set. It switches the send effect on, types a
/// draft (`ALFONSO_SEND_MORPH_TEXT`, with `\n` for a new line), stages
/// `ALFONSO_SEND_MORPH_PHOTOS` sample photos, and waits for a real press on
/// send. After the send it writes `send-morph-submit.txt` (the send's
/// main-thread time) and `send-morph-notes.txt` (the effect's plan and every
/// pose it drew) to Documents.
///
/// - `ALFONSO_SEND_MORPH_OFF=1`: the effect switched off, for comparison.
/// - `ALFONSO_SEND_MORPH_LONG=1`: start with all 1,000 transcript rows drawn.
/// - `ALFONSO_SEND_MORPH_COLOUR`: `ours`, `clearGlass` or `deeperTint`.
/// - `ALFONSO_SEND_MORPH_THINKING=1`: show the thinking bubble.
/// - `ALFONSO_SEND_MORPH_DARK=1`: dark mode.
/// - `ALFONSO_SEND_MORPH_ECHO=<seconds>`: the computer's transcript reads
///   the sent message back as the user's own turn this long after the send,
///   so the sent row is replaced by the transcript's row, as on a phone
///   talking to a real computer.
/// - `ALFONSO_SEND_MORPH_STEPPED=1`: frame by frame (`SendMorph.SteppedClock`).
/// - `ALFONSO_SEND_MORPH_SLOW=<factor>`: slow motion (`SendMorph.SlowMotionClock`).
///
/// The fixture writes `send-morph-ready.txt` to Documents with the controls'
/// frames in points.
@MainActor
enum SendMorphSpikeFixture {
    /// The sent message, for the transcript to read back as the user's turn.
    private actor Echo {
        nonisolated static let shared = Echo()
        private var sent: (text: String, clientMessageID: String, due: Date)?

        func note(text: String, clientMessageID: String, after seconds: TimeInterval) {
            sent = (text, clientMessageID, Date().addingTimeInterval(seconds))
        }

        /// The sent message and the client ID it carried, once it is due.
        func due() -> (text: String, clientMessageID: String)? {
            guard let sent, Date() >= sent.due else { return nil }
            return (sent.text, sent.clientMessageID)
        }
    }

    private actor Client: ManagementClient {
        func isOperationAvailable(_ method: String) async -> Bool { true }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            var messages = Self.history
            if let echo = await Echo.shared.due() {
                messages.append(["ordinal": messages.count + 1, "role": "user", "text": echo.text,
                                 "messageId": "send-morph-echo", "clientMessageId": echo.clientMessageID])
            }
            return try JSONSerialization.data(withJSONObject: ["messages": messages, "emptyReason": "empty"])
        }

        private static var history: [[String: Any]] {
            // Enough messages to fill the screen, so the sent row lands just
            // above the composer as it does in a running conversation.
            let lines = [
                "Can you check the release notes before lunch?",
                "Yes. I read them through and fixed two typos in the second section.",
                "Thanks, that helps.",
                "Anything else you want me to look at today?",
            ]
            let count = ProcessInfo.processInfo.environment["ALFONSO_SEND_MORPH_LONG"] == "1" ? 1_000 : 16
            return (1...count).map { ordinal in
                ["ordinal": ordinal, "role": ordinal.isMultiple(of: 2) ? "assistant" : "user",
                 "text": lines[(ordinal - 1) % lines.count]] as [String: Any]
            }
        }
    }

    static let words = "Testing the send effect"

    /// Keeps what is sent here apart from the messages of the app, and has no computer to send it to.
    private static func makeOutbox() -> OutboxDriver {
        let store = WrittenStore(directory: FileManager.default.temporaryDirectory.appending(path: "send-morph-\(UUID().uuidString)"))
        let outbox = OutboxDriver(store: store, drafts: .shared, computers: SendingComputers())
        // The effect's time counts, too, which a slowed recording stretches by its factor.
        let environment = ProcessInfo.processInfo.environment
        let slowing = max(1, Double(environment["ALFONSO_SEND_MORPH_SLOW"] ?? "") ?? 1)
        if let echo = TimeInterval(environment["ALFONSO_SEND_MORPH_ECHO"] ?? "") {
            _ = outbox.observe { [weak outbox] news in
                for message in outbox?.messages() ?? [] where news.messages.contains(message.id) {
                    let text = message.text, id = message.id
                    Task { await Echo.shared.note(text: text, clientMessageID: id, after: echo * slowing) }
                }
            }
        }
        Task { await outbox.start() }
        return outbox
    }

    private static let outbox = makeOutbox()

    /// Notes, on the effect's clock, when a finger goes down and comes up,
    /// for the recording script to hold the press an exact number of frames.
    /// It never recognizes, so every touch reaches the screen as usual.
    private final class TouchClock: UIGestureRecognizer {
        private let url: URL
        private var lines: [String] = []

        init(url: URL) {
            self.url = url
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        private func note(_ kind: String) {
            lines.append(String(format: "%@ %.4f", kind, SendMorph.FrameTicker.now))
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note("began") }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            note("ended")
            state = .failed
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            note("cancelled")
            state = .failed
        }
    }

    /// Writes the slowed effect's clock for the recording script.
    @MainActor private static var slowClockWriter: SendMorph.FrameTicker?

    static func makeController() -> UINavigationController {
        let environment = ProcessInfo.processInfo.environment
        let controller = AlfonChatViewController(
            agentLabel: "Alfonso", session: "send-morph-spike-\(UUID().uuidString)",
            client: Client(), harness: ConversationHarness.chat, levelWiring: .fixture(level: nil), outbox: outbox,
            // The thinking bubble shows only on a screen in the foreground; the
            // fixture reports foreground only when ALFONSO_SEND_MORPH_THINKING is 1.
            isForeground: { environment["ALFONSO_SEND_MORPH_THINKING"] == "1" })
        controller.title = "Alfonso"
        let navigation = UINavigationController(rootViewController: controller)
        let dark = environment["ALFONSO_SEND_MORPH_DARK"] == "1"
        navigation.overrideUserInterfaceStyle = dark ? .dark : .light
        navigation.navigationBar.tintColor = AgentPagePalette.UIColors.ink
        let settings = SendEffectSettings.shared
        // On, unless a recording measures today's send for comparison.
        settings.isOn = environment["ALFONSO_SEND_MORPH_OFF"] != "1"
        settings.colour = environment["ALFONSO_SEND_MORPH_COLOUR"].flatMap(SendEffectSettings.Colour.init(rawValue:))
            ?? .ours
        let long = environment["ALFONSO_SEND_MORPH_LONG"] == "1"
        if long { controller.renderWindow = TranscriptRenderWindow.everything }
        Task { @MainActor [weak controller] in
            guard let controller else { return }
            for _ in 0..<200 {
                if controller.isReadyForSubmitTesting, controller.view.window != nil { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            let readyURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("send-morph-ready.txt")
            guard controller.isReadyForSubmitTesting, let window = controller.view.window else {
                try? "failed: chat did not become ready".write(to: readyURL, atomically: true, encoding: .utf8)
                return
            }
            if long, controller.collectionController.drawnEntriesForTesting.count != 1_000 {
                try? "failed: did not draw 1,000 rows".write(to: readyURL, atomically: true, encoding: .utf8)
                return
            }
            let field = controller.composerField
            field.keyboardAppearance = dark ? .dark : .light
            field.becomeFirstResponder()
            let photos = Int(environment["ALFONSO_SEND_MORPH_PHOTOS"] ?? "0") ?? 0
            for index in 0..<photos {
                _ = controller.stagePickedPhotoData(samplePhoto(index), filename: "photo-\(index + 1).png")
            }
            let text = (environment["ALFONSO_SEND_MORPH_TEXT"] ?? words).replacingOccurrences(of: "\\n", with: "\n")
            // A recording of the draft starting types it at a given frame.
            let typeAtStep = Int(environment["ALFONSO_SEND_MORPH_TYPE_STEP"] ?? "")
            if typeAtStep == nil { field.insertText(text) }
            let bar = controller.composerContainer
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(photos > 0 ? 2_500 : 900))
            window.layoutIfNeeded()
            let sendControl = Self.view(in: bar) { $0.accessibilityIdentifier == "message-composer-send" }
            let send = sendControl.map { $0.convert($0.bounds, to: window) } ?? .zero
            let capsule = bar.capsuleFrame(in: window)
            let leading = bar.leadingControlFrame(in: window)
            try? """
                ready colour=\(settings.colour.rawValue) dark=\(dark)
                send \(send.midX) \(send.midY)
                capsule \(capsule.minX) \(capsule.minY) \(capsule.width) \(capsule.height)
                leading \(leading.minX) \(leading.minY) \(leading.width) \(leading.height)
                """.write(to: readyURL, atomically: true, encoding: .utf8)
            if let factor = Float(environment["ALFONSO_SEND_MORPH_SLOW"] ?? ""), factor > 1 {
                SendMorph.recordingClock = SendMorph.SlowMotionClock(slowing: window, factor: factor)
                field.tintColor = .clear
                // The recording script reads the effect's clock from here, to
                // hold the finger down for an exact number of display frames.
                let clockURL = readyURL.deletingLastPathComponent().appendingPathComponent("send-morph-clock.txt")
                SendMorphSpikeFixture.slowClockWriter = SendMorph.FrameTicker { time in
                    try? String(format: "%.4f", time).write(to: clockURL, atomically: true, encoding: .utf8)
                }
                let touchURL = readyURL.deletingLastPathComponent().appendingPathComponent("send-morph-touch.txt")
                window.addGestureRecognizer(TouchClock(url: touchURL))
            }
            if environment["ALFONSO_SEND_MORPH_STEPPED"] == "1" {
                // The caret's blink runs on its own clock, not the window's
                // layer time, so a stepped recording would show it flickering;
                // it is hidden there instead.
                field.tintColor = .clear
                Stepper.start(window: window, documents: readyURL.deletingLastPathComponent()) { step in
                    if step == typeAtStep { field.insertText(text) }
                }
            }
            do {
                // Reports the send's main-thread time once the press sends.
                let before = SendMorph.lastSubmitDuration
                for _ in 0..<6_000 where SendMorph.lastSubmitDuration == before {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                let submitURL = readyURL.deletingLastPathComponent().appendingPathComponent("send-morph-submit.txt")
                try? await Task.sleep(for: .milliseconds(300))
                try? String(format: "submit %.3f ms (effect in submit %.3f ms, of which pictures %.3f ms; "
                            + "landing after the tap %.3f ms)\n",
                            SendMorph.lastSubmitDuration * 1_000,
                            SendMorph.lastEffectDurations.mount * 1_000,
                            SendMorph.lastEffectDurations.ink * 1_000,
                            SendMorph.lastEffectDurations.land * 1_000)
                    .write(to: submitURL, atomically: true, encoding: .utf8)
                // Until the effect has finished, however long a stepped
                // recording takes, and a moment after.
                for _ in 0..<6_000 where controller.sendMorphFlight != nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? await Task.sleep(for: .seconds(1))
                let notes = readyURL.deletingLastPathComponent().appendingPathComponent("send-morph-notes.txt")
                try? SendMorph.debugNotes.joined(separator: "\n").write(to: notes, atomically: true, encoding: .utf8)
            }
        }
        return navigation
    }

    /// The first view under `root`, depth first, that `matches`.
    private static func view(in root: UIView, where matches: (UIView) -> Bool) -> UIView? {
        if matches(root) { return root }
        for child in root.subviews {
            if let found = view(in: child, where: matches) { return found }
        }
        return nil
    }

    /// Steps the window's time one display frame per request from the
    /// recording script: the script writes a frame number to
    /// `send-morph-step-request.txt`; the app advances to it and writes the
    /// number to `send-morph-step-done.txt` once that frame is drawn, and the
    /// script then takes a screenshot.
    @MainActor
    private final class Stepper {
        private static var running: Stepper?
        private let clock: SendMorph.SteppedClock
        private let request: URL
        private let done: URL
        private var drawn = 0
        private var timer: Timer?

        private init(window: UIWindow, documents: URL) {
            clock = SendMorph.SteppedClock(freezing: window)
            request = documents.appendingPathComponent("send-morph-step-request.txt")
            done = documents.appendingPathComponent("send-morph-step-done.txt")
        }

        /// Called before each frame is drawn, with that frame's number.
        private var beforeStep: (Int) -> Void = { _ in }

        static func start(window: UIWindow, documents: URL, beforeStep: @escaping (Int) -> Void = { _ in }) {
            let stepper = Stepper(window: window, documents: documents)
            stepper.beforeStep = beforeStep
            SendMorph.recordingClock = stepper.clock
            try? "0".write(to: stepper.done, atomically: true, encoding: .utf8)
            stepper.timer = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { [weak stepper] _ in
                MainActor.assumeIsolated { stepper?.poll() }
            }
            running = stepper
        }

        private func poll() {
            guard let text = try? String(contentsOf: request, encoding: .utf8),
                  let wanted = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), wanted > drawn else { return }
            while drawn < wanted {
                beforeStep(drawn + 1)
                clock.advance()
                drawn += 1
            }
            try? String(drawn).write(to: done, atomically: true, encoding: .utf8)
        }
    }

    /// A photo with clear shapes and colours, so its motion reads in a frame.
    private static func samplePhoto(_ index: Int) -> Data {
        let size = CGSize(width: 1_200, height: 900)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            let colours = index.isMultiple(of: 2)
                ? [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor]
                : [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colours as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            UIColor.white.withAlphaComponent(0.85).setFill()
            cg.fillEllipse(in: CGRect(x: 760, y: 140, width: 260, height: 260))
            UIColor.black.withAlphaComponent(0.35).setFill()
            cg.fill(CGRect(x: 0, y: 640, width: size.width, height: 260))
        }
    }
}
#endif
