import AvatarKit
import AvatarStage
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct AgentPageRobotTests {
    private func robot(_ id: String = "one", type: String = "creature.small-robots", version: Int = 1,
                       genome: String = "01", mood: Mood = .neutral, activity: String? = "idle",
                       requests: Set<String> = []) -> AgentPageRobotInput {
        AgentPageRobotInput(avatar: .init(agentId: id, fingerprint: genome, genome: genome, type: type, version: version),
                            mood: mood, activity: activity, requests: requests)
    }

    private func pictureSquare(of view: UIView) -> CGRect {
        CreaturePictureFit.smallRobot.square(inStage: view.bounds.size)
    }

    @Test func theRobotStandsOnItsDrawingWithRoomToMoveAroundIt() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        board.frame = CGRect(x: 0, y: 0, width: 96, height: 96)
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        let view = rig.stage.stageView
        // The stage fits the robot to this square, so it must land on the drawing.
        let onDrawing = view.convert(pictureSquare(of: view), to: board)
        #expect(abs(onDrawing.minX) < 0.001 && abs(onDrawing.minY) < 0.001)
        #expect(abs(onDrawing.width - 96) < 0.001 && abs(onDrawing.height - 96) < 0.001)
        // The view reaches past the drawing on every side, most above it.
        #expect(view.frame.minY < -30 && view.frame.maxY > 96 && view.frame.minX < 0 && view.frame.maxX > 96)
        // A new size for the drawing keeps the robot on it.
        board.frame.size = CGSize(width: 120, height: 120)
        board.layoutIfNeeded()
        let resized = view.convert(pictureSquare(of: view), to: board)
        #expect(abs(resized.minX) < 0.001 && abs(resized.minY) < 0.001 && abs(resized.width - 120) < 0.001)
    }

    @Test func oneStageTravelsAndResizesOnlyAtTheDestination() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        board.frame.size = CGSize(width: 96, height: 96)
        let details = CreatureAnchor(role: .details)
        details.frame.size = CGSize(width: 72, height: 72)
        let overlay = UIView(frame: CGRect(x: 0, y: 0, width: 84, height: 84))
        let input = robot()
        rig.host.show(input, in: board, enabled: true, foreground: true)
        #expect(rig.stage.stageView.superview === board)
        #expect(rig.stage.stageView.alpha == 0)
        rig.stage.send(.ready(1))
        #expect(rig.stage.stageView.alpha == 1)
        rig.stage.onPageTap?()
        rig.host.travel(in: overlay)
        rig.host.show(input, in: details, enabled: true, foreground: true, travellingIn: overlay)
        #expect(rig.stage.stageView.superview === overlay)
        // The view keeps its board size while it travels, scaled so the
        // drawing's square covers the travelling picture exactly.
        #expect(abs(pictureSquare(of: rig.stage.stageView).width - 96) < 0.001)
        let travelling = rig.stage.stageView.convert(pictureSquare(of: rig.stage.stageView), to: overlay)
        #expect(abs(travelling.minX) < 0.001 && abs(travelling.minY) < 0.001)
        #expect(abs(travelling.width - 84) < 0.001 && abs(travelling.height - 84) < 0.001)
        rig.host.show(input, in: details, enabled: true, foreground: true)
        #expect(rig.stage.stageView.superview === details)
        #expect(abs(pictureSquare(of: rig.stage.stageView).width - 72) < 0.001)
        #expect(rig.stage.stageView.transform == .identity)
        rig.host.show(input, in: nil, enabled: true, foreground: true)
        #expect(!rig.stage.visible)
        rig.host.show(input, in: details, enabled: true, foreground: true)
        #expect(rig.creations == 1)
        #expect(rig.stage.reactions == [.hello, .poke])
        rig.stage.onPageTap?()
        #expect(rig.stage.reactions == [.hello, .poke])
    }

    @Test func returningFromChatOrAnotherAlfonsoDoesNotRepeatTheGreeting() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        func visit(_ input: AgentPageRobotInput) {
            rig.host.show(input, in: board, enabled: true, foreground: true)
            rig.stage.send(.ready(UInt64(rig.stage.casts.count)))
        }
        visit(robot())
        rig.host.detach()
        visit(robot())
        visit(robot("two"))
        visit(robot(genome: "02"))
        #expect(rig.stage.reactions == [.hello, .hello])
        #expect(rig.host.hasFrame)
        rig.host.poke()
        visit(robot(genome: "02", mood: .waiting, requests: ["ask:1"]))
        #expect(rig.stage.reactions == [.hello, .hello, .poke, .ask])
    }

    @Test func greetingsSurviveRelaunchAndRenewAtLocalMidnight() throws {
        let key = "agent-page-greetings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let madrid = try #require(TimeZone(identifier: "Europe/Madrid"))
        let before = try Date("2026-12-14T22:59:59Z", strategy: .iso8601)
        let first = AgentPageGreetings(defaults: defaults)
        #expect(first.takeGreeting(for: "one", now: before, timeZone: madrid))
        #expect(first.takeGreeting(for: "two", now: before, timeZone: madrid))
        let reopened = AgentPageGreetings(defaults: defaults)
        #expect(!reopened.takeGreeting(for: "one", now: before, timeZone: madrid))
        #expect(!reopened.takeGreeting(for: "two", now: before, timeZone: madrid))
        let midnight = before.addingTimeInterval(1)
        #expect(reopened.takeGreeting(for: "one", now: midnight, timeZone: madrid))
        #expect(!reopened.takeGreeting(for: "one", now: midnight, timeZone: madrid))
        #expect(reopened.takeGreeting(for: "two", now: midnight, timeZone: madrid))
        let utcMidnight = midnight.addingTimeInterval(3600)
        #expect(!reopened.takeGreeting(for: "one", now: utcMidnight, timeZone: madrid))
        #expect(!reopened.takeGreeting(for: "two", now: utcMidnight, timeZone: .gmt))
    }

    @Test func aStatusChangeBeforeTheFirstFrameTakesPriorityWithoutSpendingTheGreeting() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        rig.host.show(robot(mood: .blocked), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(1))
        #expect(rig.stage.reactions == [.blocked])
        rig.host.detach()
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(1))
        #expect(rig.stage.reactions == [.blocked, .hello])
    }

    @Test func onlyAVisibleCreatureCanUseItsGreeting() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        rig.host.show(robot("two"), in: board, enabled: true, foreground: true, reduceMotion: true)
        rig.stage.send(.ready(1))
        rig.stage.send(.settled(2))
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(1))
        #expect(rig.stage.reactions.isEmpty)
        rig.stage.send(.ready(3))
        rig.stage.send(.ready(3))
        #expect(rig.stage.reactions == [.hello])
        rig.host.show(robot("two"), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(4))
        #expect(rig.stage.reactions == [.hello, .hello])
    }

    @Test func swapWaitsForCurrentFrameAndUnsupportedVersionDetaches() {
        let rig = Rig()
        let board = CreatureAnchor(role: .board)
        rig.host.show(robot(), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(1))
        rig.host.show(robot("two"), in: board, enabled: true, foreground: true)
        rig.stage.send(.ready(1))
        #expect(!rig.host.hasFrame)
        #expect(rig.stage.casts.map(\.agentId) == ["one", "two"])
        rig.stage.send(.ready(2))
        #expect(rig.host.hasFrame)
        rig.host.show(robot("two", genome: "02"), in: board, enabled: true, foreground: true)
        #expect(!rig.host.hasFrame)
        #expect(rig.stage.casts.last?.genome == "02")
        rig.host.show(robot("three", version: 99), in: board, enabled: true, foreground: true)
        #expect(rig.stage.stageView.superview == nil)
        #expect(!rig.stage.visible)
        #expect(!rig.host.hasFrame)
        #expect(rig.stage.casts.map(\.agentId) == ["one", "two", "two"])
        #expect(rig.creations == 1)
        #expect(rig.stage.reactions == [.hello, .hello])
    }

    @Test func smallRobotsVersionTwoReachesTheStage() throws {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        let input = robot(version: 2)
        rig.host.show(input, in: anchor, enabled: true, foreground: true)
        #expect(rig.creations == 1)
        let stage = try #require(rig.stage)
        #expect(stage.stageView.superview === anchor)
        #expect(stage.casts == [input.avatar])
        stage.send(.ready(1))
        #expect(rig.host.hasFrame)
    }

    @Test func stageOnlySupportsApprovedTypeAndVersionPairs() {
        let accepted: [(String, [Int])] = [
            ("creature.small-robots", [1, 2, 3, 4]), ("creature.wild", [3, 4, 5, 6]), ("creature.wild-plus", [1, 2, 3, 4]),
            ("creature.pixel-critters", [1, 2, 3, 4]), ("creature.sprouts", [1, 2, 3, 4]), ("creature.knitted-toys", [1, 2, 3, 4]),
            ("creature.drawn-heads", []), ("creature.classic", []), ("creature.folded-paper", []), ("creature.abstract", []), ("creature.unknown", []),
        ]
        for (type, versions) in accepted {
            for version in [nil, -1, 0, 1, 2, 3, 4, 5, 6, 7, Int.max] as [Int?] {
                let avatar = ResolvedAgentAvatar(agentId: "one", fingerprint: "01", genome: "01", type: type, version: version)
                let supported = AvatarStageView.supportsCreature(avatar)
                #expect(supported == (version.map { versions.contains($0) } ?? false), "\(type) \(String(describing: version))")
            }
        }
    }

    @Test func eachKindGrowsTheStageByItsOwnMargins() throws {
        let expectations: [(String, [Int], CGFloat, CGFloat, CGFloat)] = [
            ("creature.small-robots", [1, 2, 3, 4], 40, 27, 10), ("creature.wild", [3, 4, 5, 6], 55, 25, 4),
            ("creature.wild-plus", [1, 2, 3, 4], 54, 20, 1), ("creature.pixel-critters", [1, 2, 3, 4], 71, 49, 12),
            ("creature.sprouts", [1, 2, 3, 4], 52, 21, 2), ("creature.knitted-toys", [1, 2, 3, 4], 54, 35, 2),
        ]
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        anchor.frame.size = CGSize(width: 100, height: 100)
        for (type, versions, top, side, bottom) in expectations {
            for version in versions {
                let input = robot(type: type, version: version)
                rig.host.show(input, in: anchor, enabled: true, foreground: true)
                let view = try #require(rig.stage?.stageView)
                #expect(rig.stage?.casts.last == input.avatar)
                #expect(view.superview === anchor)
                #expect(abs(view.frame.minX + side) < 0.001 && abs(view.frame.minY + top) < 0.001, "\(type) \(version)")
                #expect(abs(view.frame.maxX - 100 - side) < 0.001 && abs(view.frame.maxY - 100 - bottom) < 0.001, "\(type) \(version)")
                let fit = try #require(CreaturePictureFit.forAvatar(input.avatar))
                for edge: CGFloat in [96, 72] {
                    anchor.frame.size = CGSize(width: edge, height: edge)
                    anchor.layoutIfNeeded()
                    let picture = view.convert(fit.square(inStage: view.bounds.size), to: anchor)
                    #expect(abs(picture.minX) < 0.001 && abs(picture.minY) < 0.001)
                    #expect(abs(picture.width - edge) < 0.001 && abs(picture.height - edge) < 0.001)
                }
                anchor.frame.size = CGSize(width: 100, height: 100)
                anchor.layoutIfNeeded()
            }
        }
        #expect(rig.creations == 1)
    }

    @Test func pixelCritterMarginDoesNotTakeTapsOutsideTheDrawing() throws {
        let rig = Rig()
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        let underneath = UIButton(frame: root.bounds)
        let anchor = CreatureAnchor(role: .board)
        anchor.frame = CGRect(x: 100, y: 100, width: 120, height: 100)
        root.addSubview(underneath)
        root.addSubview(anchor)
        rig.host.show(robot(type: "creature.pixel-critters"), in: anchor, enabled: true, foreground: true, reduceMotion: true)
        let stage = try #require(rig.stage)
        stage.send(.settled(1))
        for point in [CGPoint(x: 90, y: 150), CGPoint(x: 105, y: 150), CGPoint(x: 160, y: 70), CGPoint(x: 160, y: 205)] {
            #expect(stage.stageView.frame.contains(root.convert(point, to: anchor)))
            #expect(root.hitTest(point, with: nil) === underneath)
        }
        #expect(root.hitTest(CGPoint(x: 160, y: 220), with: nil) === underneath)
        #expect(root.hitTest(CGPoint(x: 160, y: 150), with: nil) === stage.stageView)
    }

    @Test func pageStageSubmitsTheStoredRobotVersion() {
        let input = robot("robot-v2", version: 2, genome: String(repeating: "ab", count: 16_384))
        let spec = AvatarStageRenderThread.pageSpec(for: input.avatar)
        #expect(spec == CreatureSpec(key: "robot-v2", genome: Array(repeating: 0xab, count: 16_384),
                                     type: "creature.small-robots", version: 2))
    }

    @Test func offNeverCreatesAndBackgroundReleases() throws {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        let input = robot()
        rig.host.show(input, in: anchor, enabled: false, foreground: true)
        rig.host.show(robot(type: "creature.classic"), in: anchor, enabled: true, foreground: true)
        #expect(rig.creations == 0)
        rig.host.show(input, in: anchor, enabled: true, foreground: true)
        let first = try #require(rig.stage)
        rig.host.show(input, in: anchor, enabled: true, foreground: false)
        #expect(first.stopped)
        #expect(first.stageView.superview == nil)
        rig.host.show(input, in: anchor, enabled: true, foreground: true)
        #expect(rig.creations == 2)
    }

    @Test func wildVersionThreeReachesTheStage() throws {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        let fixture = TestFolders.fixtures
            .appendingPathComponent("avatarkit-wild-v3/wild-port-0869.hex")
        let genome = try String(contentsOf: fixture, encoding: .utf8)

        rig.host.show(robot(type: "creature.wild", version: 3, genome: genome),
                      in: anchor, enabled: true, foreground: true)
        #expect(rig.stage?.casts.map(\.version) == [3])
    }

    @Test func wildVersionFourReachesTheStage() throws {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        let fixture = TestFolders.fixtures
            .appendingPathComponent("avatarkit-colour-versions-v1/wild/wild-port-0007-flip.hex")
        let genome = try String(contentsOf: fixture, encoding: .utf8)

        rig.host.show(robot(type: "creature.wild", version: 4, genome: genome),
                      in: anchor, enabled: true, foreground: true)
        #expect(rig.stage?.casts.map(\.version) == [4])
    }

    @Test(arguments: ["creature.wild-plus", "creature.pixel-critters", "creature.sprouts", "creature.knitted-toys"])
    func everyOtherStageKindReachesTheAgentPage(_ type: String) {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        for version in [1, 2] {
            rig.host.show(robot(type: type, version: version), in: anchor, enabled: true, foreground: true)
        }
        #expect(rig.stage?.casts.map(\.type) == [type, type])
        #expect(rig.stage?.casts.map(\.version) == [1, 2])
    }

    @Test func reduceMotionShowsOnlyTheSettledRobotAndDoesNotReact() {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        rig.host.show(robot(mood: .working), in: anchor, enabled: true, foreground: true, reduceMotion: true)
        #expect(rig.creations == 1)
        #expect(rig.stage.reducesMotion == [true])
        rig.stage.send(.ready(1))
        #expect(!rig.host.hasFrame)
        rig.stage.send(.settled(1))
        #expect(rig.host.hasFrame)
        rig.stage.onPageTap?()
        rig.host.show(robot(mood: .blocked), in: anchor, enabled: true, foreground: true, reduceMotion: true)
        #expect(rig.stage.reactions.isEmpty)
    }

    @Test func theStageSettlesAfterAReactionAndStopsRequestingFramesAtSettled() {
        var motion = AvatarStagePageMotion(mood: .neutral, reduceMotion: false)
        motion.queue(.hello)
        let beforeReady = motion.beginSettle(ready: false)
        let beforeReaction = motion.beginSettle(ready: true)
        let reaction = motion.takeReaction(ready: true, at: 1)
        let request = motion.beginSettle(ready: true)
        let duplicate = motion.beginSettle(ready: true)
        #expect(beforeReady == nil)
        #expect(beforeReaction == nil)
        #expect(reaction == .hello)
        #expect(request == .init(rest: .awake, instantly: false))
        #expect(duplicate == nil)
        #expect(motion.wantsFrame(ready: true, resized: false))
        let settled = motion.didSettle()
        #expect(settled)
        #expect(!motion.wantsFrame(ready: true, resized: false))
        #expect(motion.wantsFrame(ready: true, resized: true))
        motion.queue(.poke)
        #expect(motion.wantsFrame(ready: true, resized: false))
    }

    @Test func reduceMotionSettlesInstantlyEvenForWorkingAndMoodChangesWakeIt() {
        var motion = AvatarStagePageMotion(mood: .working, reduceMotion: false)
        #expect(motion.statusLoop == .working)
        let workingRequest = motion.beginSettle(ready: true)
        #expect(workingRequest == nil)
        let reduced = motion.setMood(.working, reduceMotion: true)
        #expect(reduced)
        #expect(motion.statusLoop == nil)
        motion.queue(.hello)
        let reaction = motion.takeReaction(ready: true, at: 1)
        let request = motion.beginSettle(ready: false)
        let settled = motion.didSettle()
        #expect(reaction == nil)
        #expect(request == .init(rest: .awake, instantly: true))
        #expect(settled)
        #expect(!motion.wantsFrame(ready: true, resized: false))
        let blocked = motion.setMood(.blocked, reduceMotion: true)
        #expect(blocked)
        #expect(motion.wantsFrame(ready: true, resized: false))
        let nextRequest = motion.beginSettle(ready: true)
        #expect(nextRequest == .init(rest: .awake, instantly: true))
    }

    @Test func settingDefaultsToOffAndPersists() throws {
        let key = "agent-page-robot-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let settings = AgentPageRobotSettings(defaults: defaults)
        #expect(!settings.isOn)
        defaults.set(true, forKey: "avatar.robotsOnAgentPages")
        #expect(settings.isOn)
        settings.isOn = false
        settings.isOn = true
        #expect(AgentPageRobotSettings(defaults: defaults).isOn)
        settings.isOn = false
        #expect(!AgentPageRobotSettings(defaults: defaults).isOn)
    }

    @Test func failureAndSkipKeepThePictureWithoutRetrying() {
        let rig = Rig()
        let anchor = CreatureAnchor(role: .board)
        let input = robot()
        rig.host.show(input, in: anchor, enabled: true, foreground: true)
        rig.stage.send(.skipped(1))
        rig.host.show(input, in: anchor, enabled: true, foreground: true)
        #expect(!rig.host.hasFrame)
        #expect(rig.stage.casts.count == 1)
        #expect(rig.stage.stageView.superview == nil)
        rig.host.show(robot("two"), in: anchor, enabled: true, foreground: true)
        rig.stage.send(.failed)
        rig.host.show(robot("two"), in: anchor, enabled: true, foreground: true)
        #expect(rig.stage.stopped)
        #expect(!rig.host.hasFrame)
        #expect(rig.creations == 1)
    }

    @Test func moodAndActivityUseTransitionsAndStableRequestIDs() {
        let busy = robot(mood: .working, activity: "busy", requests: ["ask:old"])
        #expect(busy.reaction(after: nil) == .hello)
        #expect(busy.reaction(after: busy) == nil)
        #expect(robot().reaction(after: busy) == .done)
        let blocked = robot(mood: .blocked)
        #expect(blocked.reaction(after: busy) == .blocked)
        #expect(blocked.reaction(after: blocked) == nil)
        #expect(robot(mood: .blocked, requests: ["consent:new"]).reaction(after: busy) == .ask)
        #expect(robot(mood: .waiting, requests: ["ask:new"]).reaction(after: busy) == .ask)
        #expect(robot(mood: .working, activity: "busy").reaction(after: busy) == nil)
    }

    @Test func pagePlaybackPausesInsteadOfCappingInPowerSavingOrHeat() {
        var playback = AvatarStagePlayback(inWindow: true, pageVisible: true, sceneForeground: true,
                                           pausesForPowerAndHeat: true)
        #expect(playback.policy == .running(fps: 60, limits: []))
        playback.lowPower = true
        #expect(playback.policy == .paused(heat: false))
        playback.lowPower = false
        playback.thermalState = .serious
        #expect(playback.policy == .paused(heat: true))
        playback.pausesForPowerAndHeat = false
        #expect(playback.policy == .running(fps: 30, limits: [.heat]))
    }

    #if DEBUG
    @Test func aFullScreenCallPausesTheRealPageRobotAndBothStagesCanDraw() async throws {
        let spec = AvatarStageCast.robot(for: "ale")
        let genome = spec.genome.map { String(format: "%02x", $0) }.joined()
        let input = robot(spec.key, genome: genome)
        let pages = CallCoverPages(input: input)
        let home = HomeViewController(pageProvider: pages, greetings: AgentPageGreetings())
        home.robotFixtureOptIn = true
        home.robotFixtureReduceMotion = false
        let window = try MentionRenderTestsHelpers.window(style: .light)
        window.rootViewController = home
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        home.setFleet([DockItem(agentID: spec.key, displayName: "ALE", avatar: nil, waitingCount: 0, isBlocking: false)],
                      focusedID: spec.key, mainAgentID: spec.key)
        home.view.layoutIfNeeded()
        try #require(await ChatScreenSupport.eventually(seconds: 15) { home.robotFixtureHasFrame })
        let pageStage = try #require(pages.anchor.subviews.compactMap { $0 as? AvatarStageView }.first)
        var framesAtSettle: Int?
        try #require(await ChatScreenSupport.eventually(seconds: 15) {
            home.robotFixtureFrames { _, settled in framesAtSettle = settled }
            return framesAtSettle != nil
        })

        let call = CallScreen(agentName: "ALE", creature: nil, reduceMotion: { false })
        call.loadCreature(input.avatar)
        call.state.phase = .live
        await withCheckedContinuation { continuation in
            home.present(call, animated: false) { continuation.resume() }
        }
        #expect(pageStage.policy == .paused(heat: false))
        #expect(!home.robotFixtureHasFrame)
        try #require(await ChatScreenSupport.eventually(seconds: 15) {
            call.view.subviews.compactMap { $0 as? AvatarStageView }.first?.alpha == 1
        })
        await withCheckedContinuation { continuation in
            call.dismiss(animated: false) { continuation.resume() }
        }
        #expect(await ChatScreenSupport.eventually(seconds: 15) { home.robotFixtureHasFrame })
    }

    @MainActor private final class CallCoverPages: HomePageProviding {
        let input: AgentPageRobotInput
        let anchor = CreatureAnchor(role: .board)
        let board = UIViewController()

        init(input: AgentPageRobotInput) {
            self.input = input
            anchor.frame = CGRect(x: 24, y: 120, width: 96, height: 96)
            board.view.addSubview(anchor)
        }

        func boardController(for agentID: String) -> UIViewController { board }
        func chatController(for agentID: String) -> UIViewController { UIViewController() }
        func agentPageRobotInput(for agentID: String) -> AgentPageRobotInput? { input }
    }
    #endif

    @MainActor private final class Rig {
        var creations = 0
        var stage: StageDouble!
        lazy var host = AgentPageRobotHost(greetings: AgentPageGreetings()) { [unowned self] send in
            self.creations += 1
            let stage = StageDouble(send: send)
            self.stage = stage
            return stage
        }
    }

    private final class StageDouble: AgentPageRobotStage {
        let send: @MainActor @Sendable (AgentPageRobotHost.Event) -> Void
        let stageView = UIView()
        var onUpdate: (() -> Void)?
        var onPageTap: (() -> Void)?
        var casts: [ResolvedAgentAvatar] = []
        var reactions: [Reaction] = []
        var reducesMotion: [Bool] = []
        var visible = false
        var stopped = false
        var policy: AvatarStagePlayback.Policy { visible ? .running(fps: 60, limits: []) : .paused(heat: false) }

        init(send: @escaping @MainActor @Sendable (AgentPageRobotHost.Event) -> Void) { self.send = send }
        func setPageVisible(_ visible: Bool) { self.visible = visible }
        func setCreature(_ avatar: ResolvedAgentAvatar, mood: Mood, reduceMotion: Bool, revision: UInt64) {
            casts.append(avatar)
            reducesMotion.append(reduceMotion)
        }
        func setCreatureMood(_ mood: Mood, reduceMotion: Bool) { reducesMotion.append(reduceMotion) }
        func playOnPage(_ reaction: Reaction) { reactions.append(reaction) }
        func stop() { stopped = true }
    }
}
