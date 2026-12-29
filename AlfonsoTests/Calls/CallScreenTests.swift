import AvatarKit
import AvatarStage
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
@Suite(.serialized)
struct CallScreenTests {
    @Test func watchStatusAndEndingCopyAreAppOwned() {
        #expect(CallScreenState(phase: .connecting).statusLine(agent: "ALE") == "Connecting…")
        #expect(CallScreenState(phase: .live, status: .lookingUp).statusLine(agent: "ALE") == "Looking it up")
        #expect(CallScreenState(phase: .live, status: .handedOff).statusLine(agent: "CEDAR") == "Passed to CEDAR")
        #expect(CallScreenState(phase: .live, status: .other).statusLine(agent: "ALE").isEmpty)
        #expect(CallScreenState(phase: .ended).statusLine(agent: "ALE") == "Call ended")
        #expect(CallScreenState(phase: .failed).statusLine(agent: "ALE") == "Couldn't start the call")
    }

    @Test func speakerOnUsesTheSameCircleAsMuteWithoutUIKitSelection() async throws {
        let creature = try await creature()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = try MentionRenderTestsHelpers.window(style: style)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            let screen = CallScreen(agentName: "ALE", creature: creature)
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let buttons = MentionRenderTestsHelpers.descendants(screen.view).compactMap { $0 as? UIButton }
            let speaker = try #require(buttons.first { $0.accessibilityLabel == "Speaker" })
            let mute = try #require(buttons.first { $0.accessibilityLabel == "Mute" })
            screen.state = CallScreenState(phase: .live, elapsed: 1, speaker: true)
            screen.view.layoutIfNeeded()
            #expect(!speaker.state.contains(.selected))
            #expect(speaker.accessibilityTraits.contains(.selected))
            #expect(speaker.tintColor == AgentPagePalette.UIColors.ink)
            let speakerOnColor = try #require(speaker.backgroundColor)
            screen.state = CallScreenState(phase: .live, elapsed: 1, muted: true)
            screen.view.layoutIfNeeded()
            #expect(mute.accessibilityTraits.contains(.selected))
            #expect(speakerOnColor == mute.backgroundColor)
            #expect(abs(speakerOnColor.cgColor.alpha - 0.2) < 0.001)
            #expect(!speaker.accessibilityTraits.contains(.selected))
        }
    }

    @Test func sayUnavailableUsesAppCopyFromTheGrantRefusal() async throws {
        let root = TestFolders.repository
        let sample = root.appendingPathComponent("AlfonsoTests/Fixtures/voice-handoff-v1/grant-say-unavailable.json")
        let exchange = try VoiceSamples.object(Data(contentsOf: sample))
        let reply = try #require(exchange["reply"] as? [String: Any])
        let error = try #require(reply["error"] as? [String: Any])
        let code = try #require(error["code"] as? String)
        let detail = try FedJSONObject.snapshot(try #require(error["detail"] as? [String: Any]))
        let message = try #require(error["message"] as? String)
        let refusal = try #require(RealtimeRefusal.from(FedFailure.moduleError(
            code: code, message: message, detail: .object(detail))))
        #expect(refusal.code == "voice_front_unavailable")
        #expect(refusal.reason == "say_unavailable")

        let state = CallScreenState(phase: .unavailable, unavailableReason: refusal.reason)
        let expected = "ALE can't take calls yet."
        try #require(state.statusLine(agent: "ALE") == expected)
        let folder = try TestRenders.folder("call-say-gate")
        let creature = try await creature()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let theme = style == .light ? "light" : "dark"
            let window = try MentionRenderTestsHelpers.window(style: style)
            let screen = CallScreen(agentName: "ALE", creature: creature)
            screen.state = state
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            window.layoutIfNeeded()
            let labels = MentionRenderTestsHelpers.descendants(screen.view).compactMap { $0 as? UILabel }
                .filter { !$0.isHidden }.compactMap(\.text)
            #expect(labels.contains(expected))
            #expect(!labels.contains { $0.contains(message) })
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            if let folder { try data.write(to: folder.appendingPathComponent("call-unavailable-\(theme).png")) }
        }
    }

    @Test func knownAvatarReplacesTheFallbackWithTheSharpCreature() async throws {
        let fallback = try await creature()
        let screen = CallScreen(agentName: "ALE", creature: fallback)
        let face = try #require(screen.view.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(face.image === fallback)
        screen.loadCreature(try fixtureAvatar())
        let sharpCreatureArrived = await WatchTestSupport.eventually {
            face.image?.cgImage?.width == 1080 && face.image?.scale == 3
        }
        try #require(sharpCreatureArrived, "the call must keep the 360 pt @3x image even when it is too large to cache")
        let tint = AvatarRenderer.shared.tint(for: try fixtureAvatar())
        #expect(tint != .neutral)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            #expect(screen.view.backgroundColor?.resolvedColor(with: traits) == tint.washColor.resolvedColor(with: traits))
        }
        try saveToggleRenders(creature: try #require(face.image))
    }

    @Test(arguments: [false, true])
    func stageFailureKeepsTheCreaturePictureAndCallLive(failedAfterDrawing: Bool) throws {
        let rig = RobotRig()
        let screen = rig.screen
        let face = try picture(in: screen)
        screen.loadCreature(robotAvatar())
        screen.viewDidAppear(false)
        screen.state = .init(phase: .live, speaking: true)
        let stage = try #require(rig.stage)
        #expect(!face.isHidden)
        if failedAfterDrawing {
            stage.send(.ready(1))
            #expect(face.isHidden)
            #expect(stage.stageView.alpha == 1)
        }
        stage.send(.failed)
        #expect(face.image != nil && !face.isHidden)
        #expect(stage.stageView.superview == nil && stage.stopped)
        #expect(screen.state.phase == .live)
    }

    @Test(arguments: ["unsupported", "missing genome", "no avatar"])
    func callsWithoutASupportedGenomeUseTheirCreaturePicture(reason: String) throws {
        let rig = RobotRig()
        let screen = rig.screen
        let face = try picture(in: screen)
        if reason == "unsupported" { screen.loadCreature(try fixtureAvatar()) }
        if reason == "missing genome" { screen.loadCreature(robotAvatar(genome: "")) }
        screen.viewDidAppear(false)
        #expect(rig.stage == nil)
        #expect(face.image != nil && !face.isHidden)
    }

    @Test(arguments: [1, 2, 3])
    func theCallReplacesItsPictureOnReady(version: Int) throws {
        let rig = RobotRig()
        let screen = rig.screen
        let face = try picture(in: screen)
        screen.loadCreature(robotAvatar(version: version))
        screen.viewDidAppear(false)
        let stage = try #require(rig.stage)

        #expect(!face.isHidden)
        stage.send(.ready(1))
        #expect(face.isHidden && stage.stageView.alpha == 1)
    }

    @Test(arguments: [3, 4, 5])
    func wildCreaturesKeepTheirPictureOnCalls(version: Int) throws {
        let fixture = version == 3 ? "avatarkit-wild-v3/wild-port-0869.hex"
            : "avatarkit-colour-versions-v1/wild/wild-port-0007-flip.hex"
        let url = TestFolders.fixtures.appendingPathComponent("\(fixture)")
        let genome = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let rig = RobotRig()
        let screen = rig.screen
        let face = try picture(in: screen)
        screen.loadCreature(.init(agentId: "ale", fingerprint: "wild-call-\(version)", genome: genome,
                                  type: wildAvatarType, version: version))
        screen.viewDidAppear(false)
        #expect(rig.stage == nil)
        #expect(face.image != nil && !face.isHidden)
    }

    @Test(arguments: [false, true])
    func forwardsVoiceSilenceAndAwakeSettleUnlessMotionIsReduced(still: Bool) throws {
        let rig = RobotRig()
        rig.reduceMotion = still
        let screen = rig.screen
        let face = try picture(in: screen)
        screen.loadCreature(robotAvatar())
        screen.viewDidAppear(false)
        let stage = try #require(rig.stage)
        #expect(stage.still == still)
        stage.send(.ready(1))
        #expect(face.isHidden == !still)
        if still { stage.send(.settled(1)); #expect(face.isHidden) }

        screen.state = .init(phase: .live, speaking: true)
        screen.applyRemoteSpeakingLevel(0.03125)
        screen.applyRemoteSpeakingLevel(0.0625)
        screen.state.speaking = false
        screen.applyRemoteSpeakingLevel(0.125)
        screen.state.speaking = true
        screen.applyRemoteSpeakingLevel(0.25)
        screen.state.phase = .ended
        screen.applyRemoteSpeakingLevel(0.5)
        #expect(stage.levels == (still ? [] : [0.03125, 0.0625, 0, 0.25, 0]))
        #expect(stage.settleCount == 1)
        #expect(stage.levelsWhenSettling == stage.levels)
    }

    @Test func turningOnReduceMotionDuringSpeechReplacesTheTalkingActorWithAStillOne() throws {
        let rig = RobotRig()
        let screen = rig.screen
        let face = try picture(in: screen)
        screen.loadCreature(robotAvatar())
        screen.viewDidAppear(false)
        let stage = try #require(rig.stage)
        stage.send(.ready(1))
        screen.state = .init(phase: .live, speaking: true)
        screen.applyRemoteSpeakingLevel(0.25)

        rig.reduceMotion = true
        NotificationCenter.default.post(name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        screen.applyRemoteSpeakingLevel(0.5)
        #expect(stage.casts == [1, 2])
        #expect(stage.levels == [0.25])
        #expect(!face.isHidden)
        stage.send(.settled(1))
        #expect(!face.isHidden)
        stage.send(.settled(2))
        #expect(face.isHidden)
    }

    @Test func theCallStageDrawsPausesWhileCoveredAndInBackgroundAndSettlesAtTheEnd() async throws {
        var stage: AvatarStageView?
        var settled = false
        let screen = CallScreen(agentName: "ALE", creature: UIImage(systemName: "person.crop.circle"),
                                makeRobot: { report in
            let view = AvatarStageView(isCall: true) { event in
                if case .settled = event { settled = true }
                report(event)
            }
            stage = view
            return view
        }, reduceMotion: { false })
        screen.loadCreature(robotAvatar())
        screen.state = .init(phase: .live, speaking: true)
        let window = try MentionRenderTestsHelpers.window(style: .light)
        let scene = try #require(window.windowScene)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            stage?.stop()
        }
        let face = try picture(in: screen)
        // GitHub's machines have no graphics processor and can take longer than 15 seconds for a picture of the robot.
        try #require(await ChatScreenSupport.eventually(seconds: 60) { face.isHidden })
        let robot = try #require(stage)
        #expect(robot.policy == .running(fps: 60, limits: []))

        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        await withCheckedContinuation { continuation in
            screen.present(cover, animated: false) { continuation.resume() }
        }
        #expect(robot.policy == .paused(heat: false))
        #expect(screen.state.phase == .live)
        await withCheckedContinuation { continuation in
            cover.dismiss(animated: false) { continuation.resume() }
        }
        try #require(await ChatScreenSupport.eventually(seconds: 60) { face.isHidden })

        NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        #expect(robot.policy == .paused(heat: false))
        #expect(!face.isHidden && screen.state.phase == .live)
        NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
        try #require(await ChatScreenSupport.eventually(seconds: 60) { face.isHidden })
        for _ in 0..<4 {
            screen.applyRemoteSpeakingLevel(0.25)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!settled)
        screen.state.phase = .ended
        #expect(await ChatScreenSupport.eventually(seconds: 60) { settled })
    }

    private func robotAvatar(genome: String? = nil, version: Int? = nil) -> ResolvedAgentAvatar {
        let spec = AvatarStageCast.robot(for: "ale")
        let bytes = genome ?? spec.genome.map { String(format: "%02x", $0) }.joined()
        return .init(agentId: spec.key, fingerprint: "call-screen-robot", genome: bytes,
                     type: spec.type, version: version ?? Int(spec.version))
    }

    private func picture(in screen: CallScreen) throws -> UIImageView {
        try #require(screen.view.subviews.compactMap { $0 as? UIImageView }.first)
    }

    @MainActor private final class RobotRig {
        var reduceMotion = false
        var stage: RobotDouble?
        lazy var screen = CallScreen(agentName: "ALE", creature: UIImage(systemName: "person.crop.circle"),
                                     makeRobot: { [unowned self] send in
            let stage = RobotDouble(send: send)
            self.stage = stage
            return stage
        }, reduceMotion: { [unowned self] in self.reduceMotion })
    }

    private final class RobotDouble: CallRobotStage {
        let send: @MainActor @Sendable (AvatarStageRenderThread.PageEvent) -> Void
        let stageView = UIView()
        var onUpdate: (() -> Void)?
        var visible = false
        var still = false
        var stopped = false
        var casts: [UInt64] = []
        var levels: [Float] = []
        var settleCount = 0
        var levelsWhenSettling: [Float] = []
        var policy: AvatarStagePlayback.Policy { visible ? .running(fps: 60, limits: []) : .paused(heat: false) }

        init(send: @escaping @MainActor @Sendable (AvatarStageRenderThread.PageEvent) -> Void) { self.send = send }
        func setPageVisible(_ visible: Bool) { self.visible = visible; onUpdate?() }
        func setCreature(_ avatar: ResolvedAgentAvatar, mood: Mood, reduceMotion: Bool, revision: UInt64) {
            casts.append(revision)
            still = reduceMotion
        }
        func setCreatureMood(_ mood: Mood, reduceMotion: Bool) { still = reduceMotion }
        func setCallSpeaking(_ level: Float) { levels.append(level) }
        func settleAfterCall() { settleCount += 1; levelsWhenSettling = levels }
        func stop() { stopped = true }
    }

    /// Writes Speaker-on and Mute-on screens for review, only when a render
    /// folder is named, so ordinary test runs write no files.
    private func saveToggleRenders(creature: UIImage) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let theme = style == .light ? "light" : "dark"
            let window = try MentionRenderTestsHelpers.window(style: style)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            let screen = CallScreen(agentName: "ALE", creature: creature)
            window.rootViewController = screen
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
            for (name, state) in [("speaker-on", CallScreenState(phase: .live, elapsed: 1, speaker: true)),
                                  ("mute-on", CallScreenState(phase: .live, elapsed: 1, muted: true))] {
                screen.state = state
                screen.view.layoutIfNeeded()
                let image = renderer.image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                try #require(image.pngData()).write(to: folder.appendingPathComponent("call-screen-\(theme)-\(name).png"))
            }
        }
    }

    @Test func microphonePermissionDenialShowsCloseWithoutTryAgain() async throws {
        let folder = try TestRenders.folder("calls")
        let creature = try await creature()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let screen = CallScreen(agentName: "ALE", creature: creature)
            screen.state = CallScreenState(phase: .microphoneDenied)
            let window = try MentionRenderTestsHelpers.window(style: style)
            window.rootViewController = screen
            window.makeKeyAndVisible()
            screen.view.layoutIfNeeded()
            let views = MentionRenderTestsHelpers.descendants(screen.view)
            let buttons = views.compactMap { $0 as? UIButton }.filter { !$0.isHidden }
            #expect(buttons.count == 1 && buttons.first?.accessibilityLabel == "Close")
            #expect(!buttons.contains { $0.title(for: .normal) == "Try again" })
            #expect(views.compactMap { $0 as? UILabel }.contains {
                $0.text == "Alfonso needs the microphone for calls. Turn it on in Settings."
            })
            let theme = style == .light ? "light" : "dark"
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            if let folder { try data.write(to: folder.appendingPathComponent("\(theme)-microphone-denied.png")) }
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private func fixtureAvatar() throws -> ResolvedAgentAvatar {
        let fixture = TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v1/wild-port-0007.hex")
        let genome = try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return ResolvedAgentAvatar(agentId: "ale", fingerprint: "call-screen-ale", genome: genome, type: wildAvatarType, version: 1)
    }

    private func creature() async throws -> UIImage {
        let request = AvatarRenderer.Request(avatar: try fixtureAvatar(), size: CGSize(width: 280, height: 280),
                                             scale: 2, withoutGroundShadow: false)
        let renderer = AvatarRenderer()
        await renderer.prepare([request])
        return try #require(renderer.image(request))
    }

    @Test func rendersTalkingLookupHandoffEndedAndCouldNotStartInBothAppearances() async throws {
        let folder = try TestRenders.folder("calls")
        let creature = try await creature()
        let states: [(String, CallScreenState)] = [
            ("talking", CallScreenState(phase: .live, caption: "The build finished at 14:02. Want me to ask ALE about the failed test?", speaking: true, elapsed: 138)),
            ("looking-it-up", CallScreenState(phase: .live, caption: "I'll check the build.", status: .lookingUp, elapsed: 138)),
            ("passed-to", CallScreenState(phase: .live, caption: "I've asked ALE to check the test.", status: .handedOff, elapsed: 155)),
            ("ended", CallScreenState(phase: .ended)),
            ("could-not-start", CallScreenState(phase: .failed)),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let theme = style == .light ? "light" : "dark"
            let window = try MentionRenderTestsHelpers.window(style: style)
            for (name, state) in states {
                let screen = CallScreen(agentName: "ALE", creature: creature)
                screen.state = state
                window.rootViewController = screen
                window.makeKeyAndVisible()
                screen.view.layoutIfNeeded()
                window.layoutIfNeeded()
                let traits = screen.traitCollection
                #expect(screen.view.backgroundColor?.resolvedColor(with: traits)
                        == CreatureTint.neutral.washColor.resolvedColor(with: traits))
                let buttons = MentionRenderTestsHelpers.descendants(screen.view).compactMap { $0 as? UIButton }.filter { !$0.isHidden }
                if state.phase == .live {
                    #expect(Set(buttons.compactMap(\.accessibilityLabel)) == ["Mute", "Speaker", "End call"])
                } else if state.phase == .failed {
                    #expect(buttons.contains { $0.title(for: .normal) == "Try again" })
                }
                let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                let image = renderer.image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                let data = try #require(image.pngData())
                if let folder { try data.write(to: folder.appendingPathComponent("\(theme)-\(name).png")) }
            }
            window.isHidden = true
            window.rootViewController = nil
        }
    }
}
