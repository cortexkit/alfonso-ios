import AvatarKit
import AvatarStage
import OSLog
import UIKit

struct AgentPageRobotInput: Equatable {
    let avatar: ResolvedAgentAvatar
    let mood: Mood
    let activity: String?
    let requests: Set<String>

    var supported: Bool { AvatarStageView.supportsCreature(avatar) }

    func reaction(after previous: Self?) -> Reaction? {
        guard let previous, avatar.agentId == previous.avatar.agentId else { return .hello }
        if !requests.isSubset(of: previous.requests) { return .ask }
        if mood == .blocked, previous.mood != .blocked { return .blocked }
        if activity == "idle", previous.activity == "busy" { return .done }
        return nil
    }
}

@MainActor
protocol AgentPageRobotStage: SingleCreatureStage {
    var onPageTap: (() -> Void)? { get set }
    func playOnPage(_ reaction: Reaction)
}

extension AvatarStageView: AgentPageRobotStage {}

/// Owns the stage for the compact pager. The stage lives under one anchor or
/// under the pager's travelling image, never in both pages at once.
@MainActor
final class AgentPageRobotHost {
    typealias Event = AvatarStageRenderThread.PageEvent
    typealias Factory = @MainActor (@escaping @MainActor @Sendable (Event) -> Void) -> any AgentPageRobotStage

    private static let signposter = OSSignposter(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest)
    private static weak var current: AgentPageRobotHost?
    private let greetings: AgentPageGreetings
    private var greetingPending = false
    private let makeStage: Factory
    private var stage: (any AgentPageRobotStage)?
    private var stageID: UInt64 = 0
    private var revision: UInt64 = 0
    private var cast: ResolvedAgentAvatar?
    private var currentInput: AgentPageRobotInput?
    private var skipped: [String: String] = [:]
    private var failed = false
    private var reduceMotion = false
    private weak var anchor: CreatureAnchor?
    private(set) var hasFrame = false
    var onFrameChange: (() -> Void)?

    init(greetings: AgentPageGreetings = .shared,
         makeStage: @escaping Factory = { AvatarStageView(fitsPicture: true, pageReport: $0) }) {
        self.greetings = greetings
        self.makeStage = makeStage
    }

    func show(_ input: AgentPageRobotInput?, in anchor: CreatureAnchor?, enabled: Bool, foreground: Bool,
              reduceMotion: Bool = false, travellingIn overlay: UIView? = nil) {
        guard enabled, foreground, !failed, let input, let fit = CreaturePictureFit.forAvatar(input.avatar),
              skipped[input.avatar.agentId] != input.avatar.fingerprint else {
            if !enabled || !foreground { release() } else { detach() }
            return
        }
        guard let anchor else {
            // A scrolled-away header isn't a new visit when it comes back.
            let sameVisit = !greetingPending && currentInput?.avatar.agentId == input.avatar.agentId
            detach()
            if sameVisit { currentInput = input }
            return
        }
        let changed = cast != input.avatar
        let destination = overlay ?? anchor
        if currentInput == input, self.reduceMotion == reduceMotion, stage?.stageView.superview === destination { return }
        let span = Self.signposter.beginInterval("Update agent robot")
        defer { Self.signposter.endInterval("Update agent robot", span) }
        let reaction = reduceMotion ? nil : input.reaction(after: currentInput)
        if reduceMotion && !self.reduceMotion { setHasFrame(false) }
        self.reduceMotion = reduceMotion
        let stage = stage ?? start()
        if changed {
            cast = input.avatar
            revision &+= 1
            setHasFrame(false)
        }
        currentInput = input
        if let overlay {
            if changed || stage.stageView.superview == nil { place(in: anchor, stage: stage, fit: fit) }
            travel(in: overlay)
        } else {
            place(in: anchor, stage: stage, fit: fit)
        }
        if changed {
            stage.setCreature(input.avatar, mood: input.mood, reduceMotion: reduceMotion, revision: revision)
        } else {
            stage.setCreatureMood(input.mood, reduceMotion: reduceMotion)
        }
        stage.setPageVisible(true)
        // A quick swipe can replace the creature before its first frame. Wait
        // for that frame, and let any newer status reaction take precedence.
        if reduceMotion || reaction != nil { greetingPending = reaction == .hello }
        if let reaction, reaction != .hello { stage.playOnPage(reaction) }
    }

    private func start() -> any AgentPageRobotStage {
        stageID &+= 1
        let id = stageID
        let span = Self.signposter.beginInterval("Create agent robot view")
        defer { Self.signposter.endInterval("Create agent robot view", span) }
        Self.current = self
        let stage = makeStage { [weak self] event in
            guard let self, self.stageID == id else { return }
            self.receive(event)
        }
        stage.stageView.alpha = 0
        stage.onPageTap = { [weak self] in self?.poke() }
        stage.onUpdate = { [weak self] in
            guard let self, let stage = self.stage, case .paused = stage.policy else { return }
            self.setHasFrame(false)
        }
        self.stage = stage
        return stage
    }

    private func place(in anchor: CreatureAnchor, stage: any AgentPageRobotStage, fit: CreaturePictureFit) {
        self.anchor?.setRobotVisible(false)
        self.anchor = anchor
        let view = stage.stageView
        if view.superview !== anchor {
            view.transform = .identity
            view.autoresizingMask = []
            anchor.addSubview(view)
        }
        anchor.placeCreatureStage(view, fit: fit)
        anchor.setRobotVisible(hasFrame)
    }

    func travel(in overlay: UIView) {
        guard let stage, let currentInput, let fit = CreaturePictureFit.forAvatar(currentInput.avatar) else { return }
        let view = stage.stageView
        guard view.superview != nil, view.bounds.width > 0, view.bounds.height > 0 else { return }
        if view.superview !== overlay {
            anchor?.setRobotVisible(false)
            anchor = nil
            view.autoresizingMask = []
            overlay.addSubview(view)
        }
        // The travelling image is the drawing, so the creature's picture square
        // is scaled onto it, and the room round the square comes along.
        let square = fit.square(inStage: view.bounds.size)
        let target = CreaturePictureFit.square(in: overlay.bounds)
        let scale = target.width / square.width
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
        view.center = CGPoint(x: target.midX - (square.midX - view.bounds.midX) * scale,
                              y: target.midY - (square.midY - view.bounds.midY) * scale)
    }

    func poke() {
        guard !reduceMotion, hasFrame, anchor != nil, let stage, case .running = stage.policy else { return }
        stage.playOnPage(.poke)
    }

    func detach() {
        setHasFrame(false)
        greetingPending = false
        anchor = nil
        currentInput = nil
        stage?.setPageVisible(false)
        stage?.stageView.removeFromSuperview()
    }

    func release() {
        detach()
        guard let retiring = stage else { return }
        stage = nil
        cast = nil
        stageID &+= 1
        retiring.stop()
    }

    static func afterReleasingPageStage(_ present: @escaping @MainActor @Sendable () -> Void) {
        current?.release()
        AvatarStageRenderThread.whenPageStagesReleased(present)
    }

    private func receive(_ event: Event) {
        switch event {
        case .ready(let drawn) where drawn == revision && !reduceMotion:
            guard let currentInput, let stage, case .running = stage.policy else { return }
            setHasFrame(true)
            if greetingPending {
                greetingPending = false
                if greetings.takeGreeting(for: currentInput.avatar.agentId) { stage.playOnPage(.hello) }
            }
        case .settled(let drawn) where drawn == revision:
            guard currentInput != nil, let stage, case .running = stage.policy else { return }
            setHasFrame(true)
        case .skipped(let drawn) where drawn == revision:
            if let cast { skipped[cast.agentId] = cast.fingerprint }
            detach()
        case .failed:
            failed = true
            release()
        default: break
        }
    }

    private func setHasFrame(_ shown: Bool) {
        guard hasFrame != shown else { return }
        hasFrame = shown
        let apply = { [self] in
            stage?.stageView.alpha = shown ? 1 : 0
            anchor?.setRobotVisible(shown)
        }
        // The first 3D frame stands where the drawing does at the same size,
        // so the drawing fades into it. Going back to the drawing is at once.
        if shown, !reduceMotion, anchor != nil {
            UIView.animate(withDuration: Self.crossFade, delay: 0, options: [.allowUserInteraction], animations: apply)
        } else {
            apply()
        }
        onFrameChange?()
    }

    static let crossFade: TimeInterval = 0.2

    #if DEBUG
    func readFrames(_ report: @escaping @MainActor @Sendable (Int, Int?) -> Void) {
        (stage as? AvatarStageView)?.readPageFrames(report)
    }
    #endif
}
