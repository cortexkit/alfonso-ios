import AvatarStage
import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct AvatarStageHostTests {
    private final class PendingCommand: Sendable {}

    private var visible: AvatarStagePlayback {
        AvatarStagePlayback(inWindow: true, pageVisible: true, sceneForeground: true)
    }

    @Test func enteringAndLeavingTheWindowPageAndScenePausesAndRestoresPlayback() {
        var state = AvatarStagePlayback()
        #expect(state.policy == .paused(heat: false))
        state.inWindow = true
        #expect(state.policy == .paused(heat: false))
        state.pageVisible = true
        #expect(state.policy == .paused(heat: false))
        state.sceneForeground = true
        let running = AvatarStagePlayback.Policy.running(fps: 60, limits: [])
        #expect(state.policy == running)

        for input in [\AvatarStagePlayback.inWindow, \.pageVisible, \.sceneForeground] {
            state[keyPath: input] = false
            #expect(state.policy == .paused(heat: false))
            state[keyPath: input] = true
            #expect(state.policy == running)
        }
    }

    @Test func switchingViewsAndLowPowerAppliesEachModeRate() {
        var state = visible
        #expect(state.policy == .running(fps: 60, limits: []))
        state.mode = .plaza
        #expect(state.policy == .running(fps: 30, limits: []))
        state.lowPower = true
        #expect(state.policy == .running(fps: 30, limits: [.lowPower]))
        state.mode = .stage
        #expect(state.policy == .running(fps: 30, limits: [.lowPower]))
        state.lowPower = false
        #expect(state.policy == .running(fps: 60, limits: []))
    }

    @MainActor @Test func diagnosticsStillRendersItsStageAndPlaza() async throws {
        let window = try MentionRenderTestsHelpers.window(style: .light)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let stage = AvatarStageView()
        stage.frame = host.view.bounds
        host.view.addSubview(stage)
        defer {
            stage.stop()
            window.isHidden = true
            window.rootViewController = nil
        }
        let agents = ["diagnostics-1", "diagnostics-2"]
        let robotSeeds = agents.map { AvatarStageCast.Seed(id: $0, kind: .robotV1) }
        stage.show(AvatarStageCast(mode: .stage, seeds: robotSeeds))
        stage.setPageVisible(true)
        try #require(await ChatScreenSupport.eventually(seconds: 15) { stage.reading?.stats != nil })
        #expect(stage.reading?.available == true)
        #expect(stage.policy == .running(fps: 60, limits: []))
        var readings = 0
        stage.onUpdate = { readings += 1 }
        stage.show(AvatarStageCast(mode: .plaza, seeds: robotSeeds))
        try #require(await ChatScreenSupport.eventually(seconds: 15) { readings >= 2 })
        #expect(stage.reading?.available == true && stage.reading?.stats != nil)
        #expect(stage.policy == .running(fps: 30, limits: []))

        let additionalChoices: [(AvatarStageCast.Choice, UInt32)] = [(.wild, 60), (.mixed, 30)]
        for (choice, fps) in additionalChoices {
            readings = 0
            stage.show(choice.cast(held: { [] }))
            try #require(await ChatScreenSupport.eventually(seconds: 15) { readings >= 2 && stage.reading?.stats != nil })
            #expect(stage.reading?.available == true)
            #expect(stage.reading?.skipped == 0)
            #expect(stage.policy == .running(fps: fps, limits: []))
        }
    }

    @Test func theLibraryDrawsDiagnosticsSpeciesInStageAndPlazaAndReportsUnknownRows() async throws {
        let stage = try Stage(offscreenWidthPx: 192, heightPx: 192, scale: 1,
                              background: .transparent, alpha: .premultiplied)
        let genome = AvatarStageCast.robot(for: "stage-species").genome
        let versions: [(String, ClosedRange<UInt32>)] = [
            ("creature.small-robots", 1...4), ("creature.wild", 3...6), ("creature.wild-plus", 1...4),
            ("creature.pixel-critters", 1...4), ("creature.sprouts", 1...4), ("creature.knitted-toys", 1...4),
        ]
        let valid = versions.flatMap { type, range in
            range.map { version in
                CreatureSpec(key: "\(type)-v\(version)", genome: genome, type: type, version: version)
            }
        }
        let invalid = versions.map { type, range in
            CreatureSpec(key: "\(type)-next", genome: genome, type: type, version: range.upperBound + 1)
        } + [CreatureSpec(key: "unknown-type", genome: genome, type: "creature.unknown", version: 1)]
        try stage.setCreatures(valid + invalid)

        var targetTime = 100.0
        func waitForDraw(_ expected: Set<String>) async throws {
            let deadline = CACurrentMediaTime() + 15
            var drawn: Set<String> = []
            repeat {
                targetTime += 1.0 / 30
                _ = try stage.renderImage(targetTime: targetTime)
                drawn = Set(try stage.anchors().map(\.key))
                if drawn == expected { return }
                try await Task.sleep(for: .milliseconds(16))
            } while CACurrentMediaTime() < deadline
            try #require(drawn == expected)
        }

        try stage.setView(.plaza)
        try await waitForDraw(Set(valid.map(\.key)))
        let skips = try stage.events().compactMap { event -> (String, SkipReason)? in
            if case let .skipped(key, reason, _) = event { return (key, reason) }
            return nil
        }
        try #require(skips.map(\.0) == invalid.map(\.key))
        #expect(skips.map(\.1) == versions.map { _ in SkipReason.unknownVersion } + [.unknownType])

        for creature in valid {
            try stage.setView(.stage(key: creature.key))
            try await waitForDraw([creature.key])
            try stage.setState(key: creature.key, mood: .blocked, statusLoop: nil)
            try stage.play(key: creature.key, reaction: .blocked)
            try await waitForDraw([creature.key])
        }
    }

    @Test func seriousHeatCapsCriticalHeatStopsAndClearingRestoresPlayback() {
        var state = visible
        state.thermalState = .fair
        #expect(state.policy == .running(fps: 60, limits: []))
        state.thermalState = .serious
        #expect(state.policy == .running(fps: 30, limits: [.heat]))
        state.lowPower = true
        #expect(state.policy == .running(fps: 30, limits: [.lowPower, .heat]))
        state.thermalState = .critical
        #expect(state.policy == .paused(heat: true))
        state.mode = .plaza
        #expect(state.policy == .paused(heat: true))
        state.thermalState = .serious
        #expect(state.policy == .running(fps: 30, limits: [.lowPower, .heat]))
        state.lowPower = false
        #expect(state.policy == .running(fps: 30, limits: [.heat]))
        state.thermalState = .nominal
        #expect(state.policy == .running(fps: 30, limits: []))
        state.mode = .stage
        #expect(state.policy == .running(fps: 60, limits: []))
    }

    @Test func goingToTheBackgroundDoesNotLoseTheCaps() {
        var state = visible
        state.lowPower = true
        state.thermalState = .serious
        state.sceneForeground = false
        #expect(state.policy == .paused(heat: false))
        state.sceneForeground = true
        #expect(state.policy == .running(fps: 30, limits: [.lowPower, .heat]))
    }

    @Test func testRobotsKeepTheirGenomesAndDifferBetweenAgents() {
        let first = AvatarStageCast.robot(for: "agent-one")
        let second = AvatarStageCast.robot(for: "agent-two")
        #expect(first.key == "agent-one")
        #expect(first.type == "creature.small-robots")
        #expect(first.version == 1)
        #expect(first.genome.count == 16_384)
        #expect(first == AvatarStageCast.robot(for: "agent-one"))
        #expect(first.genome != second.genome)
        #expect(Array(first.genome.prefix(32)) != Array(first.genome.dropFirst(32).prefix(32)))
    }

    @Test func diagnosticsChoicesBuildASingleWildAndAnInterleavedPlaza() throws {
        let realAgentIDs = ["agent-b", "agent-a"]
        let stage = AvatarStageCast.Choice.stage.cast(held: { realAgentIDs })
        let plaza = AvatarStageCast.Choice.plaza.cast(held: { realAgentIDs })
        #expect(stage.mode == .stage && plaza.mode == .plaza)
        #expect(!stage.seeds.isEmpty && stage.seeds == plaza.seeds)
        #expect(stage.seeds.map(\.id) == AvatarStageCast.agentIDs(held: { realAgentIDs }).sorted())
        #expect(stage.kinds == [.robotV1])

        let wild = AvatarStageCast.Choice.wild.cast(held: { [] })
        #expect(wild.mode == .stage && wild.seeds.count == 1)
        let creature = try #require(wild.seeds.first?.creature())
        #expect(creature.key == "wild-stage")
        #expect(creature.type == "creature.wild" && creature.version == 4 && creature.genome.count == 16_384)

        let mixed = AvatarStageCast.Choice.mixed.cast(held: { [] })
        #expect(mixed.mode == .plaza)
        let creatures = mixed.seeds.map { $0.creature() }
        #expect(creatures.count == 42 && Set(creatures.map(\.key)).count == 42)
        #expect(creatures.allSatisfy { $0.genome.count == 16_384 })
        #expect(creatures.filter { $0.type == "creature.small-robots" }.map(\.version) == (0..<17).map { $0.isMultiple(of: 2) ? 1 : 2 })
        #expect(creatures.filter { $0.type == "creature.wild" }.map(\.version) == (0..<21).map { $0.isMultiple(of: 2) ? 3 : 4 })
        let wildPlus = creatures.filter { $0.type == "creature.wild-plus" }
        let pixel = creatures.filter { $0.type == "creature.pixel-critters" }
        #expect(wildPlus.map(\.version) == [1] && wildPlus.first?.genome.starts(with: [190, 135, 68, 151]) == true)
        #expect(pixel.map(\.version) == [1] && pixel.first?.genome.starts(with: [28, 11, 221, 255]) == true)
        #expect(creatures.filter { $0.type == "creature.sprouts" }.map(\.version) == [1])
        #expect(creatures.filter { $0.type == "creature.knitted-toys" }.map(\.version) == [1])
        #expect(zip(creatures, creatures.dropFirst()).allSatisfy { $0.0.type != $0.1.type })
        #expect(mixed == AvatarStageCast.Choice.mixed.cast(held: { realAgentIDs }))
    }

    @Test func theBuiltAppAllows120Hz() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? Bool == true)
    }

    @Test func statsNoticesUseTheAvailableStageTimings() {
        let notices = LockedValue<[String]>([])
        let session = AvatarStageStatsSession(openedAt: 100, writeNotice: { line in
            notices.withLock { $0.append(line) }
        })
        let frame = statsFrame(gpu: .init(p50Us: 901, p99Us: 902, maxUs: 903, count: 90))
        session.record(frame, at: 100.5, mode: .plaza, policy: .running(fps: 30, limits: [.lowPower, .heat]),
                       robotCount: 4, skipped: 1) { statsMemory }
        let emptyAcquire = AvatarStageStatsSession.Frame.Timing(p50Us: 0, p99Us: 0, maxUs: 0, count: 0)
        session.record(statsFrame(acquire: emptyAcquire), at: 101.5, mode: .stage, policy: .running(fps: 60, limits: []),
                       robotCount: 4, skipped: 1) { nil }
        let plaza = [
            "mode=plaza fpsCap=30 limits=lowPower,heat robotsShown=3 robotsSkipped=1 cpuP50Us=111 cpuP99Us=222 cpuMaxUs=333",
            "acquireP50Us=444 acquireP99Us=555 acquireMaxUs=666 acquireCount=12",
            "gpuP50Us=901 gpuP99Us=902 gpuMaxUs=903 framesDropped=2 gpuMemoryBytes=1048576",
            "layersBytes=100 layersPeakBytes=200 residentLayersBytes=80 residentLayersPeakBytes=150",
            "targetsBytes=50 targetsPeakBytes=70 meshesBytes=30 meshesPeakBytes=40",
            "cpuPixelsBytes=10 cpuPixelsPeakBytes=99 cpuRobotPixelsBytes=0 cpuRobotPixelsPeakBytes=0",
            "cpuStagePixelsBytes=3 cpuStagePixelsPeakBytes=44 cpuWorkerPixelsBytes=7 cpuWorkerPixelsPeakBytes=55",
        ].joined(separator: " ")
        let stage = [
            "mode=stage fpsCap=60 limits=none robotsShown=1 robotsSkipped=1 cpuP50Us=111 cpuP99Us=222 cpuMaxUs=333",
            "acquireP50Us=0 acquireP99Us=0 acquireMaxUs=0 acquireCount=0",
            "gpu=unavailable framesDropped=2 gpuMemoryBytes=1048576 memory=unavailable",
        ].joined(separator: " ")
        #expect(notices.withLock { $0 } == [plaza, stage])
    }

    @Test func sharedStatsKeepTheHeaderAndNewestLinesInTimeOrder() throws {
        let notices = LockedValue<[String]>([])
        let session = AvatarStageStatsSession(openedAt: 100, capacity: 2, writeNotice: { line in
            notices.withLock { $0.append(line) }
        })
        for timestamp in [100.125, 101.375, 102.625] {
            session.record(statsFrame(), at: timestamp, mode: .plaza, policy: .running(fps: 30, limits: []),
                           robotCount: 2, skipped: 1) { statsMemory }
        }
        let lines = notices.withLock { $0 }
        try #require(lines.count == 3)
        let robot = AvatarStageCast(mode: .plaza, seeds: [.init(id: "agent_0a1", kind: .robotV1)])
        #expect(session.shareText(deviceModel: "iPhone17,1", iOSVersion: "26.5", appVersion: "1.1", appBuild: "47",
                                  cast: robot) == """
            device=iPhone17,1 iOS=26.5 appVersion=1.1 appBuild=47 stageRobot=agent_0a1 creatures=creature.small-robots:v1
            +1.375s \(lines[1])
            +2.625s \(lines[2])
            """)
    }

    @Test func sharingAMixedRunNamesEveryKindAndOmitsThePreviousRunsLines() {
        let session = AvatarStageStatsSession(openedAt: 100, writeNotice: { _ in })
        let wild = AvatarStageCast.Choice.wild.cast(held: { [] })
        let mixed = AvatarStageCast.Choice.mixed.cast(held: { [] })
        func share(_ cast: AvatarStageCast, runID: UInt64) -> String {
            session.shareText(deviceModel: "iPhone17,1", iOSVersion: "26.5", appVersion: "1.1", appBuild: "47",
                              cast: cast, runID: runID)
        }
        session.record(statsFrame(), at: 100.125, mode: .stage, policy: .running(fps: 60, limits: []),
                       robotCount: 1, skipped: 0, runID: 1) { nil }
        #expect(share(wild, runID: 1).contains(" stageRobot=wild-stage creatures=creature.wild:v4\n+0.125s mode=stage"))

        let header = "device=iPhone17,1 iOS=26.5 appVersion=1.1 appBuild=47 stageRobot=mixed-01"
            + " creatures=creature.small-robots:v1,creature.small-robots:v2,creature.wild:v3,creature.wild:v4"
            + ",creature.wild-plus:v1,creature.pixel-critters:v1"
            + ",creature.sprouts:v1,creature.knitted-toys:v1"
        #expect(share(mixed, runID: 2) == header)
        session.record(statsFrame(), at: 100.375, mode: .plaza, policy: .running(fps: 30, limits: []),
                       robotCount: 42, skipped: 0, runID: 2) { nil }
        let report = share(mixed, runID: 2)
        #expect(report.hasPrefix(header + "\n+0.375s mode=plaza fpsCap=30 limits=none robotsShown=42 robotsSkipped=0"))
        #expect(report.split(separator: "\n").count == 2)
    }

    @Test func statsNoticesSkipPausedAndUnavailableSamplesAndWaitASecondBetweenLines() {
        let notices = LockedValue<[String]>([])
        let session = AvatarStageStatsSession(openedAt: 100, writeNotice: { line in
            notices.withLock { $0.append(line) }
        })
        let running = AvatarStagePlayback.Policy.running(fps: 60, limits: [])
        let frame = statsFrame()
        var memoryReads = 0
        func readMemory() -> [AvatarStageStatsSession.MemoryPart]? {
            memoryReads += 1
            return statsMemory
        }
        session.record(frame, at: 100, mode: .stage, policy: .paused(heat: false), robotCount: 0, skipped: 0, memory: readMemory)
        session.record(nil, at: 100.125, mode: .stage, policy: running, robotCount: 0, skipped: 0, memory: readMemory)
        #expect(notices.withLock { $0.isEmpty })
        #expect(memoryReads == 0)

        session.record(frame, at: 100.25, mode: .stage, policy: running, robotCount: 0, skipped: 0, memory: readMemory)
        session.record(frame, at: 100.75, mode: .stage, policy: running, robotCount: 0, skipped: 0, memory: readMemory)
        session.record(frame, at: 101.25, mode: .stage, policy: .paused(heat: true), robotCount: 0, skipped: 0, memory: readMemory)
        #expect(notices.withLock { $0.count } == 1)
        #expect(memoryReads == 1)

        session.record(frame, at: 101.25, mode: .stage, policy: running, robotCount: 0, skipped: 0, memory: readMemory)
        #expect(notices.withLock { $0.count } == 2)
        #expect(memoryReads == 2)
    }

    @MainActor @Test func tappingShareStatsAtItsCenterRequestsTheShareSheet() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let session = AvatarStageStatsSession(openedAt: 100, writeNotice: { _ in })
        session.record(statsFrame(), at: 100.125, mode: .stage, policy: .running(fps: 60, limits: []),
                       robotCount: 1, skipped: 0) { statsMemory }
        var sharedTexts: [String] = []
        let controller = AvatarStageMeasurementController(heldAgentIDs: { [] }, close: {}, statsSession: session,
                                                          presentStatsShare: { sharedTexts.append($0) })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.frame = host.view.bounds
        host.view.addSubview(controller.view)
        controller.view.layoutIfNeeded()

        let button = try #require(paperButtons(in: controller.view).first { $0.accessibilityIdentifier == "avatar-stage-share-stats" })
        let stack = try #require(button.superview as? UIStackView)
        let index = try #require(stack.arrangedSubviews.firstIndex(of: button))
        try #require(index > 0)
        #expect(stack.arrangedSubviews[index - 1].accessibilityIdentifier == "avatar-stage-stats")
        #expect(button.accessibilityLabel == "Share stats")
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        let hit = try #require(window.hitTest(center, with: nil) as? PaperButton)
        try #require(hit === button)
        hit.sendActions(for: .touchUpInside)
        try #require(sharedTexts.count == 1)
        #expect(sharedTexts[0].hasPrefix("device="))
        #expect(sharedTexts[0].contains("\n+0.125s mode=stage fpsCap=60"))
        #expect(sharedTexts[0].contains("acquireP50Us=444 acquireP99Us=555 acquireMaxUs=666 acquireCount=12"))
        #expect(sharedTexts[0].contains("cpuWorkerPixelsBytes=7 cpuWorkerPixelsPeakBytes=55"))

        let choices = try #require(stack.arrangedSubviews.first as? UISegmentedControl)
        #expect((0..<choices.numberOfSegments).compactMap { choices.titleForSegment(at: $0) } == ["Stage", "Wild", "Plaza", "Mixed"])
        choices.selectedSegmentIndex = 1
        choices.sendActions(for: .valueChanged)
        hit.sendActions(for: .touchUpInside)
        try #require(sharedTexts.count == 2)
        #expect(sharedTexts[1].hasSuffix(" stageRobot=wild-stage creatures=creature.wild:v4"))

        choices.selectedSegmentIndex = 3
        choices.sendActions(for: .valueChanged)
        hit.sendActions(for: .touchUpInside)
        try #require(sharedTexts.count == 3)
        #expect(sharedTexts[2].hasSuffix(",creature.wild-plus:v1,creature.pixel-critters:v1,creature.sprouts:v1,creature.knitted-toys:v1"))
    }

    private func statsFrame(acquire: AvatarStageStatsSession.Frame.Timing = .init(p50Us: 444, p99Us: 555, maxUs: 666, count: 12),
                            gpu: AvatarStageStatsSession.Frame.Timing? = nil) -> AvatarStageStatsSession.Frame {
        .init(cpu: .init(p50Us: 111, p99Us: 222, maxUs: 333, count: 13), acquire: acquire, gpu: gpu,
              framesDropped: 2, gpuMemoryBytes: 1_048_576)
    }

    private var statsMemory: [AvatarStageStatsSession.MemoryPart] {
        [
            .init(name: "layers", bytes: 100, peakBytes: 200),
            .init(name: "residentLayers", bytes: 80, peakBytes: 150),
            .init(name: "targets", bytes: 50, peakBytes: 70),
            .init(name: "meshes", bytes: 30, peakBytes: 40),
            .init(name: "cpuPixels", bytes: 10, peakBytes: 99),
            .init(name: "cpuRobotPixels", bytes: 0, peakBytes: 0),
            .init(name: "cpuStagePixels", bytes: 3, peakBytes: 44),
            .init(name: "cpuWorkerPixels", bytes: 7, peakBytes: 55),
        ]
    }

    @MainActor private func paperButtons(in view: UIView) -> [PaperButton] {
        if let button = view as? PaperButton { return [button] }
        return view.subviews.flatMap { paperButtons(in: $0) }
    }

    @MainActor @Test func reactionTitlesKeepTheirNaturalWidthAtEveryTextSize() throws {
        let categories: [UIContentSizeCategory] = [
            .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
            .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
        ]
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var illFitting: [String] = []
        for category in categories {
            let controller = AvatarStageMeasurementController(heldAgentIDs: { [] }, close: {})
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.traitOverrides.preferredContentSizeCategory = category
            let host = UIViewController()
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            controller.view.frame = host.view.bounds
            host.view.addSubview(controller.view)
            controller.view.layoutIfNeeded()
            controller.view.layoutIfNeeded()

            let reactions = paperButtons(in: controller.view).filter { $0.accessibilityIdentifier != "avatar-stage-share-stats" }
            #expect(reactions.map(\.title) == ["Hello", "Ask", "Done", "Blocked", "Poke"])
            let viewport = try #require(controller.view.subviews.compactMap { $0 as? UIScrollView }.first)
            viewport.contentOffset.y = max(0, viewport.contentSize.height - viewport.bounds.height)
            for button in reactions {
                button.layoutIfNeeded()
                #expect(button.traitCollection.preferredContentSizeCategory == category)
                let label = try #require(button.subviews.compactMap { $0 as? UILabel }.first)
                let font = try #require(label.font)
                let wordWidth = (button.title as NSString).size(withAttributes: [.font: font]).width
                let naturalWidth = wordWidth + 2 * button.style.horizontal
                if button.bounds.width < naturalWidth || button.bounds.width > naturalWidth + 1.001
                    || label.bounds.width + 0.001 < wordWidth || label.bounds.height >= font.lineHeight * 1.5 {
                    illFitting.append("\(category.rawValue): \(button.title)")
                }
            }
            let titles = Set(reactions.map(\.title))
            let clipped = UIKitComparison.truncations(in: window).filter { titles.contains($0.text) }
            #expect(clipped.isEmpty, "Native truncation scan at \(category.rawValue): \(clipped)")
        }
        #expect(illFitting.isEmpty, "Reaction buttons must show each whole word at its natural width: \(illFitting)")
    }

    @Test func failedPrepareReleasesQueuedWorkAndDropsNewCommands() async {
        let loop = AvatarStageRunLoop()
        weak var queued: PendingCommand?
        do {
            let command = PendingCommand()
            queued = command
            loop.enqueue { withExtendedLifetime(command) {} }
        }
        #expect(queued != nil, "Work waits for a run loop before preparation finishes.")

        await withCheckedContinuation { continuation in
            Thread {
                loop.run { false }
                continuation.resume()
            }.start()
        }
        #expect(queued == nil, "Failed preparation must release the work that was waiting.")

        weak var later: PendingCommand?
        do {
            let command = PendingCommand()
            later = command
            loop.enqueue { withExtendedLifetime(command) {} }
        }
        #expect(later == nil, "A failed run loop must not store new commands.")
        withExtendedLifetime(loop) {}
    }

    @MainActor @Test(.timeLimit(.minutes(1)))
    func mainCanPostCommandsAndStopWithAFrameInFlight() async {
        let loop = AvatarStageRunLoop()
        let release = DispatchSemaphore(value: 0)
        let frameReturned = LockedValue(false)
        let (started, notifyStarted) = AsyncStream<Bool>.makeStream()
        let (done, notifyDone) = AsyncStream<Void>.makeStream()
        loop.enqueue {
            notifyStarted.yield(Thread.isMainThread)
            notifyStarted.finish()
            // Let the test fail, not deadlock, if main is changed to wait for the frame.
            _ = release.wait(timeout: .now() + 3)
            frameReturned.withLock { $0 = true }
        }
        Thread {
            loop.run { true }
            notifyDone.finish()
        }.start()

        for await onMain in started { #expect(!onMain) }
        let receivedCommand = LockedValue(false)
        loop.enqueue { receivedCommand.withLock { $0 = true } }
        #expect(!frameReturned.withLock { $0 })
        loop.stop()
        #expect(!frameReturned.withLock { $0 })
        release.signal()
        for await _ in done {}
        #expect(receivedCommand.withLock { $0 })
    }
}
