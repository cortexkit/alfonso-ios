import AvatarKit
import AvatarStage
import Foundation
import OSLog
@preconcurrency import QuartzCore

/// Main posts requests; only the render thread owns the library and the display link.
final class AvatarStageRenderThread: NSObject, @unchecked Sendable {
    struct PixelSize: Equatable, Sendable {
        let width: UInt32
        let height: UInt32
        let scale: Double
    }

    struct Reading: Sendable {
        let stats: StageFrameStats?
        let skipped: Int
        let available: Bool
        let runID: UInt64?
    }

    enum PageEvent: Sendable {
        case ready(UInt64)
        case settled(UInt64)
        case skipped(UInt64)
        case failed
    }

    private struct PageCreature {
        let revision: UInt64
        let key: String
        var motion: AvatarStagePageMotion
        var ready = false
        var needsFrame = true
    }

    private let runLoop = AvatarStageRunLoop()
    private static let pageStageSlot = NSLock()
    private static let pageStageLifetime = DispatchGroup()
    private let log = Logger(subsystem: "io.cortexkit.alfonso", category: "AvatarStage")
    private let signposter = OSSignposter(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest)
    private weak var statsSession: AvatarStageStatsSession?
    private let pageReport: (@MainActor @Sendable (PageEvent) -> Void)?
    private let isCall: Bool
    private var usesPageSlot: Bool { pageReport != nil && !isCall }
    // Render-thread state, including the last reference to Stage: destroying it can wait.
    private var stage: Stage?
    /// Set on the main thread before the render thread starts, and only read
    /// on the render thread after that.
    private var layer: CAMetalLayer?
    /// Whether the main thread has applied the stage's layer settings since
    /// the stage last asked for them. Until then a render would draw nothing.
    private var layerReady = false
    private var link: CADisplayLink?
    private var report: (@MainActor @Sendable (Reading) -> Void)?
    private var measurementCast: AvatarStageCast?
    private var runID: UInt64 = 0
    private var skipped = 0
    private var policy: AvatarStagePlayback.Policy = .paused(heat: false)
    private var fps: UInt32?
    private var nextReading = 0.0
    private var pageCreature: PageCreature?
    private var pageStagePaused = false
    private var callEnded = false
    #if DEBUG
    private var pageFrames = 0
    private var frameAtSettle: Int?
    #endif

    init(statsSession: AvatarStageStatsSession? = nil, isCall: Bool = false,
         pageReport: (@MainActor @Sendable (PageEvent) -> Void)? = nil) {
        self.statsSession = statsSession
        self.isCall = isCall
        self.pageReport = pageReport
        super.init()
    }

    func start(layer: CAMetalLayer, size: PixelSize, report: @escaping @MainActor @Sendable (Reading) -> Void) {
        self.layer = layer
        if usesPageSlot { Self.pageStageLifetime.enter() }
        let thread = Thread { [self] in
            autoreleasepool {
                if usesPageSlot { Self.pageStageSlot.lock() }
                defer {
                    link?.invalidate()
                    link = nil
                    stage = nil
                    if usesPageSlot {
                        Self.pageStageSlot.unlock()
                        Self.pageStageLifetime.leave()
                    }
                }
                self.report = report
                runLoop.run {
                    do {
                        stage = try Stage(metalLayer: layer, widthPx: size.width, heightPx: size.height,
                                          scale: size.scale, background: .transparent)
                    } catch {
                        let description = String(describing: error)
                        switch error as? StageError {
                        case .renderFailed:
                            log.error("3D renderer could not start: \(description, privacy: .public)")
                        case .panic:
                            log.error("3D stage library panicked during create: \(description, privacy: .public)")
                        default:
                            log.error("Could not create 3D stage: \(description, privacy: .public)")
                        }
                        publish(Reading(stats: nil, skipped: 0, available: false, runID: nil))
                        publishPage(.failed)
                        return false
                    }
                    let link = CADisplayLink(target: self, selector: #selector(draw(_:)))
                    link.isPaused = true
                    link.add(to: .current, forMode: .default)
                    self.link = link
                    requestLayerSettings()
                    return true
                }
            }
        }
        thread.name = "AvatarStage render"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { runLoop.stop() }

    /// The stage sets no property of its layer, because setting one off the
    /// main thread would lay out and draw the window's views on this thread.
    /// The main thread applies the values the stage needs: before the first
    /// frame, and again after a lost device made the stage a new one
    /// (`StageError.layerSettings`). Frames wait until they are on the layer.
    private func requestLayerSettings() {
        layerReady = false
        guard let stage, let layer else { return }
        let settings: StageLayerSettings
        do {
            settings = try stage.layerSettings()
        } catch {
            log.error("Could not read the 3D stage's layer settings: \(String(describing: error), privacy: .public)")
            if pageReport != nil {
                failPage(error)
            } else {
                publish(Reading(stats: nil, skipped: 0, available: false, runID: nil))
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            settings.apply(to: layer)
            self?.runLoop.enqueue { [weak self] in
                guard let self, self.layer === layer else { return }
                layerReady = true
                if pageReport != nil { updatePageLink() }
            }
        }
    }

    static func whenPageStagesReleased(_ finished: @escaping @MainActor @Sendable () -> Void) {
        pageStageLifetime.notify(queue: .main) { Task { @MainActor in finished() } }
    }

    func resize(_ size: PixelSize) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage else { return }
            do {
                try stage.resize(widthPx: size.width, heightPx: size.height, scale: size.scale)
                if pageReport != nil {
                    pageCreature?.needsFrame = true
                    updatePageLink()
                }
            } catch {
                if pageReport != nil { failPage(error) }
            }
        }
    }

    func setMeasurementCast(_ cast: AvatarStageCast, runID: UInt64) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage else { return }
            if measurementCast?.seeds != cast.seeds {
                _ = try? stage.events()
                skipped = 0
                try? stage.setCreatures(cast.seeds.map { $0.creature() })
            }
            try? stage.setView(cast.mode == .plaza ? .plaza : .stage(key: cast.seeds.first?.id ?? ""))
            measurementCast = cast
            self.runID = runID
            nextReading = CACurrentMediaTime() + 0.5
        }
    }

    func setPlayback(_ policy: AvatarStagePlayback.Policy) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage, let link else { return }
            self.policy = policy
            if pageReport != nil {
                updatePageLink()
                return
            }
            switch policy {
            case .paused:
                link.isPaused = true
                try? stage.pause()
                sample(stage, at: CACurrentMediaTime())
            case .running(let fps, _):
                if self.fps != fps {
                    try? stage.setMaxFps(fps)
                    let rate = Float(fps)
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                    self.fps = fps
                }
                if link.isPaused {
                    try? stage.resume()
                    nextReading = 0
                    link.isPaused = false
                }
            }
        }
    }

    func play(_ reaction: Reaction, key: String) {
        runLoop.enqueue { [weak self] in try? self?.stage?.play(key: key, reaction: reaction) }
    }

    func tap(x: Double, y: Double) {
        runLoop.enqueue { [weak self] in _ = try? self?.stage?.tap(x: x, y: y) }
    }

    /// Fits the creature to its picture's square, in view points; nil frames
    /// it as the stage does on its own.
    func setPicture(_ square: CGRect?) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage else { return }
            do {
                try stage.setPicture(square.map {
                    StagePictureSquare(x: Double($0.minX), y: Double($0.minY), edge: Double($0.width))
                })
                if pageReport != nil {
                    pageCreature?.needsFrame = true
                    updatePageLink()
                }
            } catch {
                if pageReport != nil { failPage(error) }
            }
        }
    }

    func setPageCreature(_ avatar: ResolvedAgentAvatar, mood: Mood, reduceMotion: Bool, revision: UInt64) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage else { return }
            do {
                _ = try stage.events()
                let spec = Self.pageSpec(for: avatar)
                if isCall, reduceMotion, pageCreature?.motion.reduceMotion == false {
                    // The stage can keep animating the mouth after being asked to hold a pose.
                    // Replace the creature to stop that movement without sending another voice level.
                    try stage.setCreatures([])
                }
                try stage.setCreatures([spec])
                try stage.setView(.stage(key: spec.key))
                let skipped = try stage.events().contains { event in
                    if case .skipped = event { return true }
                    return false
                }
                if skipped {
                    pageCreature = nil
                    publishPage(.skipped(revision))
                } else {
                    let motion = AvatarStagePageMotion(mood: mood, reduceMotion: reduceMotion, allowsWorkingLoop: !isCall)
                    try stage.setState(key: spec.key, mood: mood, statusLoop: motion.statusLoop)
                    pageCreature = PageCreature(revision: revision, key: spec.key, motion: motion)
                    #if DEBUG
                    frameAtSettle = nil
                    #endif
                }
                updatePageLink()
            } catch { failPage(error) }
        }
    }

    static func pageSpec(for avatar: ResolvedAgentAvatar) -> CreatureSpec {
        let bytes = AvatarRenderer.genomeBytes(fromHex: avatar.genome) ?? []
        let version = avatar.version.flatMap { UInt32(exactly: $0) } ?? 0
        return CreatureSpec(key: avatar.agentId, genome: bytes, type: avatar.type, version: version)
    }

    func setPageMood(_ mood: Mood, reduceMotion: Bool) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage, var creature = pageCreature,
                  creature.motion.setMood(mood, reduceMotion: reduceMotion) else { return }
            do {
                try stage.setState(key: creature.key, mood: mood, statusLoop: creature.motion.statusLoop)
                pageCreature = creature
                #if DEBUG
                frameAtSettle = nil
                #endif
                updatePageLink()
            } catch { failPage(error) }
        }
    }

    func playOnPage(_ reaction: Reaction) {
        runLoop.enqueue { [weak self] in
            guard let self, pageCreature != nil else { return }
            // Until the first frame, Stage would drop the command.
            pageCreature?.motion.queue(reaction)
            updatePageLink()
        }
    }

    func setCallSpeaking(_ level: Float) {
        runLoop.enqueue { [weak self] in
            guard let self, let stage, let creature = pageCreature, !creature.motion.reduceMotion, !callEnded else { return }
            do { try stage.setSpeaking(creature.key, level: level) }
            catch { failPage(error) }
        }
    }

    func settleAfterCall() {
        runLoop.enqueue { [weak self] in
            guard let self else { return }
            callEnded = true
            updatePageLink()
        }
    }

    private func drawPage(_ stage: Stage, at target: TimeInterval) {
        guard var creature = pageCreature else { return }
        do {
            if let reaction = creature.motion.takeReaction(ready: creature.ready, at: target) {
                try stage.play(key: creature.key, reaction: reaction)
                #if DEBUG
                signposter.emitEvent("Agent robot reaction", "\(reaction.rawValue, privacy: .public)")
                #endif
            }
            if (!isCall || callEnded || creature.motion.reduceMotion),
               let request = creature.motion.beginSettle(ready: creature.ready) {
                try stage.settle(creature.key, rest: request.rest, instantly: request.instantly)
            }
            do {
                try stage.render(targetTime: target)
                #if DEBUG
                pageFrames += 1
                #endif
                creature.needsFrame = false
            } catch StageError.notDue {
                // Vsync can arrive before the cap allows another frame.
            } catch StageError.layerSettings {
                pageCreature = creature
                requestLayerSettings()
                return
            }
            for event in try stage.events() {
                switch event {
                case .ready(let key, _) where key == creature.key:
                    creature.ready = true
                    publishPage(.ready(creature.revision))
                case .settled(let key, .awake, _) where key == creature.key:
                    if creature.motion.didSettle() {
                        signposter.emitEvent("Agent robot settled")
                        publishPage(.settled(creature.revision))
                        #if DEBUG
                        frameAtSettle = pageFrames
                        #endif
                    }
                case .skipped(let key, _, _) where key == creature.key:
                    pageCreature = nil
                    publishPage(.skipped(creature.revision))
                    updatePageLink()
                    return
                default: break
                }
            }
            pageCreature = creature
            updatePageLink(at: target)
        } catch { failPage(error) }
    }

    private func updatePageLink(at time: TimeInterval = CACurrentMediaTime()) {
        guard let stage, let link else { return }
        do {
            guard case .running = policy, let creature = pageCreature else {
                link.isPaused = true
                if !pageStagePaused, fps != nil {
                    try stage.pause()
                    pageStagePaused = true
                    pageCreature?.ready = false
                    pageCreature?.motion.wake()
                }
                return
            }
            if pageStagePaused {
                try stage.resume()
                pageStagePaused = false
                try stage.setState(key: creature.key, mood: creature.motion.mood, statusLoop: creature.motion.statusLoop)
            }
            guard creature.motion.wantsFrame(ready: creature.ready, resized: creature.needsFrame) else {
                link.isPaused = true
                return
            }
            let reacting = creature.motion.isReacting(at: time)
            let working = creature.motion.statusLoop == .working
            let desired = reacting || !working ? AvatarStagePlayback.stageFrameRate : AvatarStagePlayback.workingFrameRate
            if fps != desired {
                try stage.setMaxFps(desired)
                let rate = Float(desired)
                link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
                fps = desired
            }
            link.isPaused = false
        } catch { failPage(error) }
    }

    private func failPage(_ error: any Error) {
        log.error("Agent robot fell back to its picture: \(String(describing: error), privacy: .public)")
        pageCreature = nil
        link?.isPaused = true
        runLoop.stop()
        publishPage(.failed)
    }

    private func publishPage(_ event: PageEvent) {
        guard let pageReport else { return }
        DispatchQueue.main.async { pageReport(event) }
    }

    #if DEBUG
    func readPageFrames(_ report: @escaping @MainActor @Sendable (Int, Int?) -> Void) {
        runLoop.enqueue { [weak self] in
            guard let self else { return }
            let frames = pageFrames
            let settled = frameAtSettle
            DispatchQueue.main.async { report(frames, settled) }
        }
    }
    #endif

    @objc private func draw(_ link: CADisplayLink) {
        autoreleasepool {
            guard let stage, layerReady else { return }
            let target = link.targetTimestamp
            if pageReport != nil {
                drawPage(stage, at: target)
                return
            }
            do {
                try stage.render(targetTime: target)
            } catch StageError.layerSettings {
                requestLayerSettings()
                return
            } catch {
                // Other refusals (not due yet, paused) change nothing; the
                // next frame tries again, as before.
            }
            if target >= nextReading {
                nextReading = target + 0.5
                sample(stage, at: target)
            }
        }
    }

    private func sample(_ stage: Stage, at time: TimeInterval) {
        guard let cast = measurementCast else { return }
        for event in (try? stage.events()) ?? [] {
            if case .skipped = event { skipped += 1 }
        }
        let stats = try? stage.frameStats()
        statsSession?.record(stats.map(AvatarStageStatsSession.Frame.init), at: time, mode: cast.mode,
                             policy: policy, robotCount: cast.seeds.count, skipped: skipped, runID: runID) {
            (try? stage.memoryReport()).map(AvatarStageStatsSession.MemoryPart.parts(of:))
        }
        publish(Reading(stats: stats, skipped: skipped, available: true, runID: runID))
    }

    private func publish(_ reading: Reading) {
        guard let report else { return }
        DispatchQueue.main.async { report(reading) }
    }
}
