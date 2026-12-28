import AvatarKit
import UIKit

struct CallScreenState: Equatable {
    var phase: CallSession.Phase = .connecting
    var caption = ""
    var personSpeaking = false
    var speaking = false
    var status: CallWatchEvent = .started
    var elapsed: TimeInterval = 0
    var muted = false
    var speaker = false
    /// Why the agent can't take the call, when the computer said why.
    var unavailableReason: String?
    var serviceCause: VoiceServiceCause?
    /// The computer's own reason why the call couldn't start or has ended, below the line that says so.
    var trouble: Trouble?
    /// A Gemini call claims no hand-off: see `statusLine(agent:)`.
    var gemini = false
    /// A live call whose vendor connection takes the camera.
    var videoCapable = false
    var cameraOn = false
    var cameraPosition = CallCameraPosition.back
    /// Camera access was refused; the screen says where to allow it.
    var cameraDenied = false

    /// The reason, once the call is over. Without a microphone the screen says what to do itself.
    var shownTrouble: Trouble? { finished && phase != .microphoneDenied ? trouble : nil }
    /// Nobody can read a reason in the moment that an ended call stays on the screen. So it stays until the person closes it.
    var closesByItself: Bool { phase == .ended && shownTrouble == nil }

    var finished: Bool { [.ended, .failed, .unavailable, .microphoneDenied].contains(phase) }

    func replacingElapsed(with value: TimeInterval) -> Self {
        var copy = self
        copy.elapsed = value
        return copy
    }

    func statusLine(agent: String) -> String {
        // The app says what became of the call, and the reason below it says why.
        if shownTrouble != nil { return phase == .ended ? String(localized: .Calls.callEnded) : String(localized: .Calls.callCantStart) }
        switch phase {
        case .connecting: return String(localized: .Calls.callNoticeConnecting)
        case .failed:
            switch serviceCause {
            case let .spendingLimit(hasApprovalCard):
                return hasApprovalCard
                    ? String(localized: .Calls.callStartSpendCard)
                    : String(localized: .Calls.callStartSpend)
            case .catalogWithdrawn:
                return String(localized: .Calls.callStartModels)
            case .catalogUnchecked:
                return String(localized: .Calls.callCantStartUnchecked)
            case .localOnly:
                return String(localized: .Calls.callStartStaysHome)
            case nil:
                return String(localized: .Calls.callCantStart)
            }
        case .microphoneDenied: return String(localized: .Calls.callMicDenied)
        case .unavailable:
            // `say_unavailable`: the agent has no message tool to answer a
            // call with. `fork_unsupported`: the module that runs the agent's
            // chat can't open a call on it yet, for example on a chat holding
            // media. Neither clears by trying again.
            if unavailableReason == "say_unavailable" || unavailableReason == "fork_unsupported" {
                return String(localized: .Calls.callCannotYet(agent: agent))
            }
            // `fork_refused`: that module turned the call away for a passing
            // reason, so another try may work.
            if unavailableReason == "fork_refused" {
                return String(localized: .Calls.callNotThisMoment(agent: agent))
            }
            return String(localized: .Calls.callNotNow(agent: agent))
        case .ended:
            switch serviceCause {
            case .catalogWithdrawn: return String(localized: .Calls.callEndModels)
            case .spendingLimit: return String(localized: .Calls.callEndSpend)
            case .localOnly: return String(localized: .Calls.callEndStaysHome)
            // The computer's replies say nothing about a transcript reaching
            // the agent, so the screen promises none.
            case .catalogUnchecked, nil: return String(localized: .Calls.callEnded)
            }
        default:
            switch status {
            case .lookingUp: return String(localized: .Calls.callLookingUp)
            // A Gemini call never claims a hand-off reached the agent.
            case .handedOff where !gemini: return String(localized: .Calls.callPassedTo(agent: agent))
            default: return ""
            }
        }
    }
}

@MainActor
protocol CallRobotStage: SingleCreatureStage {
    func setCallSpeaking(_ level: Float)
    func settleAfterCall()
}

extension AvatarStageView: CallRobotStage {}

/// Full-screen call chrome; CallKit and the session own the call, not this view.
@MainActor
final class CallScreen: UIViewController {
    typealias RobotFactory = @MainActor (@escaping @MainActor @Sendable (AvatarStageRenderThread.PageEvent) -> Void) -> any CallRobotStage

    let agentName: String
    private let creature: UIImage?
    private let makeRobot: RobotFactory?
    private let reduceMotion: () -> Bool
    private var creatureLoadTask: Task<Void, Never>?
    private var robot: (any CallRobotStage)?
    private var robotAvatar: ResolvedAgentAvatar?
    private var robotMood: Mood = .neutral
    private var robotCast: ResolvedAgentAvatar?
    private var robotStill = false
    private var robotID: UInt64 = 0
    private var robotRevision: UInt64 = 0
    private var robotFailed = false
    private var screenVisible = false
    private var tint: CreatureTint
    private let gradient = CAGradientLayer()
    private let nameLabel = UILabel()
    private let durationLabel = UILabel()
    private let face = UIImageView()
    private let speakerLabel = UILabel()
    private let captionLabel = UILabel()
    private let statusLabel = UILabel()
    /// Takes the place of ``statusLabel`` when the computer says why a call couldn't start or has ended.
    private var reasonView: CenteredReasonView?
    /// Opens a place of the app where the person can do something about the reason, once this screen has gone.
    var openPlace: ((TroublePlace) -> Void)?
    private let mute = UIButton(type: .system)
    private let speaker = UIButton(type: .system)
    private let hangup = UIButton(type: .system)
    private let retry = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let muteLabel = UILabel()
    private let routeLabel = UILabel()
    private let endLabel = UILabel()
    private let camera = UIButton(type: .system)
    private let cameraLabel = UILabel()
    private let cameraNotice = UILabel()
    private let selfView = CallSelfView()
    static let cameraDeniedLine = String(localized: .Calls.callCameraDenied)
    var onMute: (() -> Void)?
    var onSpeaker: (() -> Void)?
    var onHangup: (() -> Void)?
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?
    var onCamera: (() -> Void)?
    var onSwitchCamera: (() -> Void)?
    /// The screen appeared (true) or is about to disappear (false).
    var onVisibilityChange: ((Bool) -> Void)?
    var state = CallScreenState() {
        didSet {
            guard isViewLoaded, state != oldValue else { return }
            if state.finished && !oldValue.finished { finishRobot() }
            else if oldValue.speaking && !state.speaking && !reduceMotion() { robot?.setCallSpeaking(0) }
            if oldValue.replacingElapsed(with: state.elapsed) == state { applyDuration() }
            else { apply() }
        }
    }

    init(agentName: String, creature: UIImage?, tint: CreatureTint = .neutral,
         makeRobot: RobotFactory? = { AvatarStageView(isCall: true, pageReport: $0) },
         reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled }) {
        self.agentName = agentName
        self.creature = creature
        self.tint = tint
        self.makeRobot = makeRobot
        self.reduceMotion = reduceMotion
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Draw at call-screen size instead of enlarging the chat's small raster.
    func loadCreature(_ avatar: ResolvedAgentAvatar, mood: Mood = .neutral) {
        if !isViewLoaded, avatar.type == classicAvatarType {
            tint = AvatarRenderer.shared.tint(for: avatar, creature: creature)
        }
        robotAvatar = avatar
        robotMood = mood
        updateRobot()
        creatureLoadTask?.cancel()
        creatureLoadTask = Task { [weak self] in
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 360, height: 360),
                                                 scale: 3, mood: mood, withoutGroundShadow: false)
            let image = await AvatarRenderer.shared.render(request)
            guard !Task.isCancelled, let self else { return }
            self.loadViewIfNeeded()
            if let image { self.face.image = image }
            self.tint = image.map { AvatarRenderer.shared.tint(for: avatar, creature: $0) } ?? .neutral
            self.view.backgroundColor = self.tint.washColor
            self.apply()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = tint.washColor
        view.layer.insertSublayer(gradient, at: 0)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (screen: CallScreen, _) in
            screen.view.setNeedsLayout()
        }
        for label in [nameLabel, durationLabel, speakerLabel, captionLabel, statusLabel, muteLabel, routeLabel, endLabel] {
            label.textAlignment = .center
            label.textColor = AgentPagePalette.UIColors.ink
            label.numberOfLines = 0
            view.addSubview(label)
        }
        nameLabel.font = .preferredFont(forTextStyle: .title2).withWeight(.semibold)
        durationLabel.font = .preferredFont(forTextStyle: .subheadline)
        captionLabel.font = .preferredFont(forTextStyle: .title2)
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        for label in [durationLabel, speakerLabel, muteLabel, routeLabel, endLabel] {
            label.textColor = AgentPagePalette.UIColors.inkSoft
        }
        for label in [speakerLabel, muteLabel, routeLabel, endLabel] { label.font = .preferredFont(forTextStyle: .caption1) }
        nameLabel.text = agentName
        face.image = creature
        face.contentMode = .scaleAspectFit
        face.isAccessibilityElement = false
        view.addSubview(face)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        button(mute, symbol: "mic.slash", label: String(localized: .Calls.callMute)) { [weak self] in self?.onMute?() }
        button(speaker, symbol: "speaker.wave.2.fill", label: String(localized: .Calls.callSpeaker)) { [weak self] in self?.onSpeaker?() }
        button(hangup, symbol: "phone.down.fill", label: String(localized: .Calls.callEnd)) { [weak self] in self?.onHangup?() }
        button(close, symbol: "xmark", label: String(localized: .Calls.callScreenClose)) { [weak self] in self?.onClose?() }
        retry.setTitle(String(localized: .Calls.callTryAgain), for: .normal)
        retry.setImage(UIImage(systemName: "phone.fill"), for: .normal)
        retry.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        retry.tintColor = AgentPagePalette.UIColors.ink
        retry.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
        view.addSubview(retry)
        apply()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        screenVisible = true
        updateRobot()
        onVisibilityChange?(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        screenVisible = false
        robot?.setPageVisible(false)
        onVisibilityChange?(false)
    }

    /// The self-view's picture while the camera is on, or nil.
    func setCameraPreview(_ preview: CallCameraPreview?) {
        guard isViewLoaded, selfView.superview != nil else { return }
        selfView.show(preview)
    }

    func applyRemoteSpeakingLevel(_ level: Float) {
        guard screenVisible, state.phase == .live, state.speaking, !reduceMotion(),
              let robot, case .running = robot.policy else { return }
        robot.setCallSpeaking(level)
    }

    @objc private func reduceMotionChanged() {
        updateRobot()
    }

    private func updateRobot() {
        guard screenVisible || robot != nil else { return }
        guard let makeRobot, !robotFailed, let avatar = robotAvatar, !avatar.genome.isEmpty,
              avatar.type == "creature.small-robots", AvatarStageView.supportsCreature(avatar) else {
            retireRobot()
            return
        }
        let stage = robot ?? startRobot(makeRobot)
        let still = reduceMotion()
        let enteringStill = still && !robotStill
        robotStill = still
        if robotCast != avatar || enteringStill {
            robotCast = avatar
            robotRevision &+= 1
            showRobotFrame(false)
            stage.setCreature(avatar, mood: robotMood, reduceMotion: still, revision: robotRevision)
            if state.finished { finishRobot() }
        } else {
            stage.setCreatureMood(robotMood, reduceMotion: still)
        }
        stage.setPageVisible(screenVisible)
    }

    private func startRobot(_ makeRobot: RobotFactory) -> any CallRobotStage {
        robotID &+= 1
        let id = robotID
        let stage = makeRobot { [weak self] event in
            guard let self, robotID == id else { return }
            robotReported(event)
        }
        let stageView = stage.stageView
        stageView.alpha = 0
        stageView.isUserInteractionEnabled = false
        stageView.frame = face.frame
        stage.onUpdate = { [weak self] in
            guard let self, let robot, case .paused = robot.policy else { return }
            showRobotFrame(false)
        }
        robot = stage
        view.insertSubview(stageView, aboveSubview: face)
        return stage
    }

    private func finishRobot() {
        if !reduceMotion() { robot?.setCallSpeaking(0) }
        robot?.settleAfterCall()
    }

    private func robotReported(_ event: AvatarStageRenderThread.PageEvent) {
        guard let robot else { return }
        switch event {
        case .ready(let revision) where revision == robotRevision && !reduceMotion(),
             .settled(let revision) where revision == robotRevision:
            if case .running = robot.policy { showRobotFrame(true) }
        case .failed:
            robotFailed = true
            retireRobot()
        case .skipped(let revision) where revision == robotRevision:
            robotFailed = true
            retireRobot()
        default: break
        }
    }

    private func retireRobot() {
        guard let robot else { return }
        showRobotFrame(false)
        robot.stop()
        robot.stageView.removeFromSuperview()
        self.robot = nil
        robotCast = nil
        robotID &+= 1
    }

    private func showRobotFrame(_ shown: Bool) {
        robot?.stageView.alpha = shown ? 1 : 0
        guard face.isHidden != shown else { return }
        face.isHidden = shown
        applyCreatureMotion()
    }

    private func button(_ button: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 23)), for: .normal)
        button.accessibilityLabel = label
        button.tintColor = AgentPagePalette.UIColors.ink
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        view.addSubview(button)
    }

    private func applyDuration() {
        durationLabel.text = state.phase == .live
            ? String(localized: .Calls.callRunningLine(time: String(format: "%02d:%02d", Int(state.elapsed) / 60, Int(state.elapsed) % 60)))
            : String(localized: .Calls.callVoiceCallLabel)
    }

    private func apply() {
        let failed = state.phase == .failed || state.phase == .unavailable
        let microphoneDenied = state.phase == .microphoneDenied
        let finished = failed || microphoneDenied || state.phase == .ended
        applyDuration()
        speakerLabel.text = state.personSpeaking ? "" : agentName
        captionLabel.text = finished ? "" : state.caption
        statusLabel.text = state.statusLine(agent: agentName)
        statusLabel.textColor = finished ? AgentPagePalette.UIColors.ink : tint.accentColor
        let statusFont: UIFont = .preferredFont(forTextStyle: failed && state.serviceCause == nil ? .title2 : .subheadline)
        statusLabel.font = failed ? statusFont.withWeight(.semibold) : statusFont
        applyReason()
        muteLabel.text = state.muted ? String(localized: .Calls.callUnmute) : String(localized: .Calls.callMute)
        routeLabel.text = String(localized: .Calls.callSpeaker)
        endLabel.text = String(localized: .Calls.callEnd)
        mute.accessibilityLabel = state.muted ? String(localized: .Calls.callUnmute) : String(localized: .Calls.callMute)
        mute.setImage(UIImage(systemName: state.muted ? "mic.slash.fill" : "mic.slash",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 23)), for: .normal)
        // The circle shows the speaker state without UIKit's selected appearance.
        speaker.accessibilityTraits = state.speaker ? [.button, .selected] : [.button]
        mute.accessibilityTraits = state.muted ? [.button, .selected] : [.button]
        for control in [mute, speaker, hangup, muteLabel, routeLabel, endLabel] { control.isHidden = finished }
        retry.isHidden = !failed
        close.isHidden = !finished || state.closesByItself
        speakerLabel.isHidden = finished || state.caption.isEmpty
        applyCamera(finished: finished)
        applyCreatureMotion()
        view.setNeedsLayout()
    }

    private func applyReason() {
        statusLabel.isHidden = state.shownTrouble != nil
        guard let trouble = state.shownTrouble else {
            reasonView?.isHidden = true
            return
        }
        let shown: CenteredReasonView
        if let reasonView {
            shown = reasonView
        } else {
            shown = CenteredReasonView()
            shown.inset = .init(top: 0, leading: 28, bottom: 0, trailing: 28)
            shown.openPlace = openPlace
            view.addSubview(shown)
            reasonView = shown
        }
        shown.isHidden = false
        shown.show(.init(trouble: trouble, title: state.statusLine(agent: agentName), titleStyle: .title2,
                         titleColor: AgentPagePalette.UIColors.ink, color: AgentPagePalette.UIColors.ink))
    }

    /// Gives the reason the height its words need, above the buttons. The creature gets smaller for it, down to a small picture, and
    /// then the words scroll.
    private func layoutReason(controlsY: CGFloat) {
        guard let reasonView, !reasonView.isHidden else { return }
        let gap: CGFloat = 12, smallest: CGFloat = 60
        let highest = durationLabel.frame.maxY + 8, bottom = controlsY - gap
        let needed = reasonView.height(width: view.bounds.width)
        let top = max(min(statusLabel.frame.minY, bottom - needed), highest + smallest + gap)
        reasonView.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, bottom - top))
        guard face.frame.maxY > top - gap else { return }
        let faceTop = min(face.frame.minY, max(highest, top - gap - face.frame.height))
        let side = min(face.frame.width, max(smallest, top - gap - faceTop))
        face.frame = CGRect(x: (view.bounds.width - side) / 2, y: top - gap - side, width: side, height: side)
        robot?.stageView.frame = face.frame
    }

    private func applyCreatureMotion() {
        if state.speaking && !state.finished && !face.isHidden {
            if face.layer.animation(forKey: "speaking") == nil {
                let motion = CABasicAnimation(keyPath: "transform.scale")
                motion.preferredFrameRateRange = AppFrameRate.standard
                motion.fromValue = 0.98
                motion.toValue = 1.035
                motion.duration = 0.35
                motion.autoreverses = true
                motion.repeatCount = .infinity
                face.layer.add(motion, forKey: "speaking")
            }
        } else { face.layer.removeAnimation(forKey: "speaking") }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        let height = view.bounds.height
        let safe = view.safeAreaInsets
        gradient.frame = view.bounds
        gradient.colors = [tint.washColor.resolvedColor(with: traitCollection).cgColor,
                           AgentPagePalette.UIColors.paper.resolvedColor(with: traitCollection).cgColor]
        gradient.locations = [0, 0.8]
        nameLabel.frame = CGRect(x: 24, y: safe.top + 28, width: width - 48, height: 30)
        durationLabel.frame = CGRect(x: 24, y: nameLabel.frame.maxY + 4, width: width - 48, height: 24)
        let side = min(width * 0.86, 360)
        face.frame = CGRect(x: (width - side) / 2, y: height * 0.22, width: side, height: side)
        robot?.stageView.frame = face.frame
        let captionY = max(face.frame.maxY + 18, height * 0.59)
        speakerLabel.frame = CGRect(x: 24, y: captionY, width: width - 48, height: 18)
        let captionSize = captionLabel.sizeThatFits(CGSize(width: width - 56, height: 140))
        captionLabel.frame = CGRect(x: 28, y: speakerLabel.frame.maxY + 12, width: width - 56, height: min(120, captionSize.height))
        let failed = state.phase == .failed || state.phase == .unavailable
        let microphoneDenied = state.phase == .microphoneDenied
        let statusY = (failed || microphoneDenied || state.phase == .ended) ? height * 0.69 : captionLabel.frame.maxY + 14
        statusLabel.frame = CGRect(x: 28, y: statusY, width: width - 56, height: microphoneDenied ? 96 : (failed ? 68 : 44))
        let diameter: CGFloat = 64
        let controlsY = height - safe.bottom - 104
        for (index, button) in [mute, speaker, hangup].enumerated() {
            let center = width / 2 + CGFloat(index - 1) * 98
            button.frame = CGRect(x: center - diameter / 2, y: controlsY, width: diameter, height: diameter)
            button.layer.cornerRadius = diameter / 2
            button.backgroundColor = button === hangup ? AgentPagePalette.UIColors.brick : AgentPagePalette.UIColors.card
            if (button === speaker && state.speaker) || (button === mute && state.muted) {
                button.backgroundColor = tint.accentColor.withAlphaComponent(0.2)
            }
            if button === hangup { button.tintColor = .white }
        }
        for (label, button) in [(muteLabel, mute), (routeLabel, speaker), (endLabel, hangup)] {
            label.frame = CGRect(x: button.frame.minX - 10, y: controlsY + diameter + 7, width: diameter + 20, height: 20)
        }
        layoutReason(controlsY: controlsY)
        retry.frame = CGRect(x: 44, y: controlsY, width: width - 88, height: 64)
        retry.layer.cornerRadius = 32
        retry.backgroundColor = tint.accentColor.withAlphaComponent(0.8)
        close.frame = CGRect(x: width - 56, y: safe.top, width: 44, height: 44)
        if state.videoCapable && !state.finished {
            layoutVideoCall(width: width, height: height, safe: safe)
        } else {
            view.accessibilityElements = nil
        }
    }
}

// MARK: - Camera on a live call

extension CallScreen {
    private var cameraSymbol: UIImage.SymbolConfiguration { UIImage.SymbolConfiguration(pointSize: 23) }

    /// Adds the camera control, its captions and the self-view the first time
    /// a call offers the camera. A call that never does
    /// keeps the same view hierarchy as before calls had a camera, so nothing
    /// hidden, such as the self-view's Switch camera button, sits in it.
    private func installCameraControls() {
        guard selfView.superview == nil else { return }
        button(camera, symbol: "video", label: String(localized: .Calls.callCamera)) { [weak self] in self?.onCamera?() }
        cameraLabel.text = String(localized: .Calls.callCamera)
        cameraNotice.text = Self.cameraDeniedLine
        for label in [cameraLabel, cameraNotice] {
            label.textAlignment = .center
            label.numberOfLines = 0
            view.addSubview(label)
        }
        cameraLabel.textColor = AgentPagePalette.UIColors.inkSoft
        cameraLabel.font = .preferredFont(forTextStyle: .caption1)
        cameraNotice.textColor = AgentPagePalette.UIColors.ink
        cameraNotice.font = .preferredFont(forTextStyle: .subheadline)
        selfView.onSwitch = { [weak self] in self?.onSwitchCamera?() }
        view.addSubview(selfView)
    }

    fileprivate func applyCamera(finished: Bool) {
        let offered = state.videoCapable && !finished
        if offered { installCameraControls() }
        guard selfView.superview != nil else { return }
        camera.isHidden = !offered
        cameraLabel.isHidden = !offered
        camera.accessibilityValue = state.cameraOn
            ? String(localized: .Calls.callCameraOn) : String(localized: .Calls.callCameraOff)
        camera.accessibilityTraits = state.cameraOn ? [.button, .selected] : [.button]
        camera.setImage(UIImage(systemName: state.cameraOn ? "video.fill" : "video", withConfiguration: cameraSymbol),
                        for: .normal)
        selfView.isHidden = !(offered && state.cameraOn)
        selfView.position = state.cameraPosition
        cameraNotice.isHidden = !(offered && state.cameraDenied)
        if !offered { selfView.show(nil) }
    }

    /// A live call with a camera: Mute, Speaker, Camera and End in one row, or two
    /// rows in the same order when a label does not fit; the denial line
    /// above them; and, with the camera on, the self-view in the creature
    /// area's upper trailing corner, with the creature made smaller or moved
    /// to keep clear of it. In compact height the creature and self-view take
    /// the leading column at full height, with the denial line at its foot,
    /// and the text sits above the controls in the trailing column.
    fileprivate func layoutVideoCall(width: CGFloat, height: CGFloat, safe: UIEdgeInsets) {
        let compactHeight = traitCollection.verticalSizeClass == .compact
        let controls: [(UIButton, UILabel)] = [(mute, muteLabel), (speaker, routeLabel), (camera, cameraLabel),
                                               (hangup, endLabel)]
        let labelFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        for (_, label) in controls { label.font = labelFont }
        cameraNotice.font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)

        let left = safe.left + 16
        let usable = width - safe.left - safe.right - 32
        // In compact height the creature column on the leading side keeps the
        // full height, and the text and the controls share the trailing one.
        let columnWidth = compactHeight ? (usable - 16) / 2 : width - 56
        let textX = compactHeight ? left + columnWidth + 16 : 28
        let controlsLeft = compactHeight ? textX : left
        let controlsWidth = compactHeight ? columnWidth : usable
        let rowSlot = min(98, controlsWidth / 4)
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let oneRow = controls.allSatisfy { $0.1.sizeThatFits(unbounded).width <= rowSlot - 4 }
        let perRow = oneRow ? 4 : 2
        let rows = 4 / perRow
        let slot = oneRow ? rowSlot : min(160, controlsWidth / 2)
        let diameter: CGFloat = compactHeight ? 56 : 64
        let labelWidth = slot - 4
        let labelHeight = max(20, controls.map {
            ceil($0.1.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height)
        }.max() ?? 20)
        let rowHeight = diameter + 7 + labelHeight
        let rowGap: CGFloat = 12
        let controlsBottom = height - safe.bottom - (compactHeight ? 8 : 13)
        let controlsTop = controlsBottom - CGFloat(rows) * rowHeight - CGFloat(rows - 1) * rowGap
        for (index, (button, label)) in controls.enumerated() {
            let column = CGFloat(index % perRow)
            let x = controlsLeft + controlsWidth / 2 + (column - CGFloat(perRow - 1) / 2) * slot
            let y = controlsTop + CGFloat(index / perRow) * (rowHeight + rowGap)
            button.frame = CGRect(x: x - diameter / 2, y: y, width: diameter, height: diameter)
            button.layer.cornerRadius = diameter / 2
            label.frame = CGRect(x: x - labelWidth / 2, y: y + diameter + 7, width: labelWidth, height: labelHeight)
        }
        camera.backgroundColor = state.cameraOn ? tint.accentColor.withAlphaComponent(0.2) : AgentPagePalette.UIColors.card
        camera.tintColor = AgentPagePalette.UIColors.ink

        var textBottom = controlsTop - 12
        let statusHeight: CGFloat = 44
        var area: CGRect
        if compactHeight {
            let top = safe.top + 8
            area = CGRect(x: left, y: top, width: columnWidth, height: max(0, controlsBottom - top))
            // The Settings line shows only with the camera off, so it takes
            // the bottom of the creature column, where no self-view competes.
            if !cameraNotice.isHidden {
                let fit = ceil(cameraNotice.sizeThatFits(CGSize(width: columnWidth, height: .greatestFiniteMagnitude)).height)
                let noticeHeight = min(fit, area.height)
                cameraNotice.frame = CGRect(x: left, y: area.maxY - noticeHeight, width: columnWidth, height: noticeHeight)
                area.size.height = max(0, cameraNotice.frame.minY - 8 - top)
            }
            // The text above the controls is clipped to the room it has, so
            // it never runs into them.
            var y = top
            func place(_ label: UILabel, height: CGFloat, after gap: CGFloat = 0) {
                y += gap
                label.frame = CGRect(x: textX, y: y, width: columnWidth, height: max(0, min(height, textBottom - y)))
                y = label.frame.maxY
            }
            place(nameLabel, height: 30)
            place(durationLabel, height: 24, after: 4)
            place(speakerLabel, height: 18, after: 12)
            let captionFit = captionLabel.sizeThatFits(CGSize(width: columnWidth, height: 140)).height
            let captionRoom = max(0, textBottom - statusHeight - 26 - y)
            place(captionLabel, height: min(120, captionFit, captionRoom), after: 12)
            place(statusLabel, height: statusHeight, after: 14)
        } else {
            if !cameraNotice.isHidden {
                let noticeHeight = ceil(cameraNotice.sizeThatFits(CGSize(width: columnWidth, height: .greatestFiniteMagnitude)).height)
                cameraNotice.frame = CGRect(x: textX, y: textBottom - noticeHeight, width: columnWidth, height: noticeHeight)
                textBottom = cameraNotice.frame.minY - 8
            }
            let block = speakerLabel.frame.height + 12 + captionLabel.frame.height + 14 + statusHeight
            let textTop = min(speakerLabel.frame.minY, textBottom - block)
            speakerLabel.frame.origin.y = textTop
            captionLabel.frame.origin.y = speakerLabel.frame.maxY + 12
            statusLabel.frame = CGRect(x: 28, y: captionLabel.frame.maxY + 14, width: width - 56, height: statusHeight)
            let top = durationLabel.frame.maxY + 8
            area = CGRect(x: left, y: top, width: usable, height: max(0, textTop - 8 - top))
        }
        placeCreature(in: area, compactTile: compactHeight || height < 700, centered: compactHeight)
        orderAccessibility(compactHeight: compactHeight)
    }

    /// Puts the self-view 8 pt inside the creature area's upper trailing
    /// corner and fits the creature in the area without touching it,
    /// choosing whichever of a smaller centred, a lower or a leading creature
    /// stays largest.
    private func placeCreature(in area: CGRect, compactTile: Bool, centered: Bool) {
        let size = compactTile ? CallSelfView.compactSize : CallSelfView.regularSize
        let tile = CGRect(x: area.maxX - 8 - size.width, y: area.minY + 8, width: size.width, height: size.height)
        selfView.frame = tile
        let largest = max(0, min(face.frame.width, area.width, area.height))
        func square(side: CGFloat, midX: CGFloat, minY: CGFloat? = nil) -> CGRect {
            let y = minY ?? (centered ? area.midY - side / 2
                : min(max(face.frame.minY, area.minY), area.maxY - side))
            return CGRect(x: midX - side / 2, y: y, width: side, height: side)
        }
        var placed = square(side: largest, midX: area.midX)
        if !selfView.isHidden && placed.intersects(tile.insetBy(dx: -8, dy: -8)) {
            let reserved = size.width + 16
            let smaller = max(0, min(largest, area.width - 2 * reserved))
            let belowTop = tile.maxY + 8
            let lower = max(0, min(largest, area.maxY - belowTop, area.width))
            let leadingWidth = area.width - reserved
            let leading = max(0, min(largest, leadingWidth))
            let candidates = [
                square(side: smaller, midX: area.midX),
                square(side: lower, midX: area.midX, minY: belowTop),
                square(side: leading, midX: area.minX + leadingWidth / 2),
            ]
            placed = candidates.max { $0.width < $1.width } ?? placed
        }
        face.frame = placed
        robot?.stageView.frame = placed
    }

    /// VoiceOver reads a live call with a camera in visual order: in compact height
    /// the creature column (with Switch camera, then the Settings line) comes
    /// before the text column; otherwise top to bottom. The controls follow
    /// in their row order. The control captions repeat their buttons' labels,
    /// so only the buttons are read.
    private func orderAccessibility(compactHeight: Bool) {
        func shown(_ label: UILabel) -> Bool { !label.isHidden && !(label.text ?? "").isEmpty }
        let heading: [UIView] = [nameLabel, durationLabel].filter(shown)
        let text: [UIView] = [speakerLabel, captionLabel, statusLabel].filter(shown)
        let notice: [UIView] = [cameraNotice].filter(shown)
        let switchCamera: [UIView] = selfView.isHidden ? [] : [selfView.switchButton]
        let content: [UIView] = compactHeight ? switchCamera + notice + heading + text
            : heading + switchCamera + text + notice
        view.accessibilityElements = content + [mute, speaker, camera, hangup]
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont { .systemFont(ofSize: pointSize, weight: weight) }
}
