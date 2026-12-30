import AVFoundation
import AvatarKit
import CallKit
import OSLog
import SignedKit
import UIKit
import WebRTC

/// Retains an outgoing call when its chat or the app leaves the foreground.
@MainActor
final class CallCoordinator: NSObject, @preconcurrency CXProviderDelegate {
    static let shared = CallCoordinator()
    private static weak var openCall: CallCoordinator?
    nonisolated private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "calls")
    private let controller = CXCallController()
    private let provider: CXProvider
    private var session: CallSession?
    private var id: UUID?
    private var agentID = ""
    private var currentAvatar: ResolvedAgentAvatar?
    private var currentMood: Mood = .neutral
    private var agentName = ""
    /// What this phone calls the Fonso's computer, for a reason why the call couldn't start.
    private var computerName: String?
    /// Asks the person about a provider that they haven't agreed to.
    private var askFor: ((CallSelection) -> Void)?
    private var screen: CallScreen?
    private weak var presenter: UIViewController?
    private var activated = false
    private var confirmed = false
    private var speaker = false
    private var held = false
    private var observer: NSObjectProtocol?
    private var dismissTask: Task<Void, Never>?
    private var systemStart: Task<Void, Never>?
    private var pendingSystemStart = false
    private var endingLocally = false
    private let leaseBarrier = CallLeaseBarrier()
    /// The current call's camera, and the Gemini peers it may feed. A
    /// GPT-Live call's session gives its own destination.
    private var camera: GeminiCameraController?
    private var peers: GeminiPeerWatch?
    private var foreground = true
    private var screenVisible = false
    private var lifecycleObservers: [NSObjectProtocol] = []

    override init() {
        provider = CXProvider(configuration: Self.providerConfiguration())
        super.init()
        provider.setDelegate(self, queue: .main)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.showScreen() } }
        foreground = UIApplication.shared.applicationState == .active
        // The camera stops as soon as the app stops being active, and comes
        // back only with a new tap.
        let center = NotificationCenter.default
        for (name, active) in [(UIApplication.willResignActiveNotification, false),
                               (UIApplication.didEnterBackgroundNotification, false),
                               (UIApplication.didBecomeActiveNotification, true)] {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applicationActive(active) }
            })
        }
    }

    static func providerConfiguration() -> CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = true
        return configuration
    }

    static func startAction(id: UUID, agentID: String) -> CXStartCallAction {
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: agentID))
        action.isVideo = false
        return action
    }

    static func outgoingUpdate(handle: CXHandle, name: String) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = handle
        update.localizedCallerName = name
        return update
    }

    /// Whether a call is starting or running, asked without creating a CallKit provider.
    static var hasRunningCall: Bool { openCall?.isActive == true }

    var isActive: Bool { pendingSystemStart || session?.phase == .connecting || session?.phase == .live }

    /// Updates an open screen without creating a CallKit provider before a call starts.
    static func updateOpenCallAvatar(_ avatar: ResolvedAgentAvatar, mood: Mood) {
        guard let call = openCall, let screen = call.screen,
              avatar.agentId == call.agentID, avatar != call.currentAvatar || mood != call.currentMood else { return }
        call.currentAvatar = avatar
        call.currentMood = mood
        screen.loadCreature(avatar, mood: mood)
    }

    #if DEBUG
    /// Lets the simulator test the call screen without submitting a CallKit transaction.
    func holdSystemStartForTesting() -> CallScreen? {
        systemStart?.cancel()
        return screen
    }
    #endif

    func start(agentID: String, name: String, creature: UIImage?,
               avatar: ResolvedAgentAvatar? = nil, mood: Mood = .neutral,
               transport: any RealtimeTransport, computerName: String? = nil, openPlace: ((TroublePlace) -> Void)? = nil,
               askFor: @escaping (CallSelection) -> Void, from presenter: UIViewController) {
        guard !isActive else { showScreen(); return }
        guard !VoiceMicrophoneUse.shared.sendBoxIsBusy else { return }
        // Every earlier call's lease cleanup, not only the last one: a start
        // cancelled before CallKit began leaves no cleanup of its own.
        leaseBarrier.retain(session?.cleanup)
        let barrier = leaseBarrier
        pendingSystemStart = true
        endingLocally = false
        dismissTask?.cancel()
        self.presenter = presenter
        self.agentID = agentID
        currentAvatar = avatar
        currentMood = mood
        camera?.end()
        let peers = GeminiPeerWatch()
        let camera = GeminiCameraController(device: WebRTCCallCamera(), sink: { [weak self, weak peers] in
            peers?.readySink ?? self?.session?.gptLiveVideoSink
        })
        self.peers = peers
        self.camera = camera
        peers.onChange = { [weak self] in
            self?.refreshCamera()
            self?.refreshScreen()
        }
        camera.onChange = { [weak self] in self?.refreshScreen() }
        let session = Self.makeSession(transport: transport, peers: peers)
        self.session = session
        let screen = CallScreen(agentName: name, creature: creature)
        if let avatar { screen.loadCreature(avatar, mood: mood) }
        self.screen = screen
        screenVisible = false
        Self.openCall = self
        screen.onMute = { [weak self] in self?.requestMute() }
        screen.onSpeaker = { [weak self] in self?.toggleSpeaker() }
        screen.onHangup = { [weak self] in self?.hangup() }
        screen.onClose = { [weak self] in self?.closeScreen() }
        screen.onCamera = { [weak self] in self?.camera?.toggle() }
        screen.onSwitchCamera = { [weak self] in self?.camera?.switchCamera() }
        screen.onVisibilityChange = { [weak self, weak screen] visible in
            guard let self, let screen, self.screen === screen else { return }
            self.screenVisible = visible
            self.refreshCamera()
        }
        screen.onRetry = { [weak self, weak presenter] in
            guard let self, let presenter else { return }
            let avatar = self.currentAvatar
            let mood = self.currentMood
            self.closeScreen { self.start(agentID: agentID, name: name, creature: creature,
                                          avatar: avatar, mood: mood, transport: transport, computerName: computerName,
                                          openPlace: openPlace, askFor: askFor, from: presenter) }
        }
        if let openPlace {
            // The call screen covers the whole app, so it goes first.
            screen.openPlace = { [weak self] place in self?.closeScreen { openPlace(place) } }
        }
        self.computerName = computerName
        self.askFor = askFor
        session.onChange = { [weak self] in
            self?.refreshCamera()
            self?.refreshScreen()
        }
        session.onRemoteSpeakingLevel = { [weak screen] in screen?.applyRemoteSpeakingLevel($0) }
        session.onConfirmed = { [weak self] in self?.didConfirm() }
        session.onFinished = { [weak self] in self?.didFinish() }
        showScreen()
        systemStart = Task { [weak self, weak screen] in
            await barrier.wait()
            guard !Task.isCancelled, let self, self.screen === screen else { return }
            self.beginSystemCall(agentID: agentID, name: name)
        }
    }

    /// The session for one call. The selected route decides whether a Gemini or
    /// a GPT-Live call starts, each on the capability the production factories
    /// give for this computer.
    /// Every Gemini peer is made through `peers`, so the camera knows which
    /// one is ready. Tests can supply the microphone decision.
    static func makeSession(
        transport: any RealtimeTransport,
        peers: GeminiPeerWatch = GeminiPeerWatch(),
        mayHear: @escaping @MainActor (VoiceProvider) -> Bool = { ProviderConsent.current.isGiven(.call(to: $0)) },
        microphone: @escaping @MainActor () async -> Bool = { await VoicePermissions.requestMicrophone() }
    ) -> CallSession {
        CallSession(transport: transport, mayHear: mayHear, microphone: microphone,
                    gemini: GeminiCallCapabilityFactory.production(for: transport),
                    geminiEnvironment: { peers.watching(.production()) },
                    gptLive: GPTLiveCallCapabilityFactory.production(for: transport))
    }

    private func beginSystemCall(agentID: String, name: String) {
        let id = UUID()
        self.id = id
        agentName = name
        activated = false
        confirmed = false
        speaker = false
        held = false
        let audio = RTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        let action = Self.startAction(id: id, agentID: agentID)
        controller.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            // The call screen shows only its own sentence; the code says which
            // CallKit refusal stopped the call, for whoever reads the log.
            let refusal = error as NSError
            Self.log.error("CallKit refused the call: \(refusal.domain, privacy: .public) \(refusal.code, privacy: .public)")
            Task { @MainActor in
                guard let self, self.id == id else { return }
                self.pendingSystemStart = false
                // No call action was delivered, so fail through the same cleanup.
                self.session?.start(agentID: self.agentID)
                self.session?.end(agentID: self.agentID)
            }
        }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard action.callUUID == id else { action.fail(); return }
        pendingSystemStart = false
        guard !endingLocally else { action.fail(); return }
        let audio = RTCAudioSessionConfiguration.webRTC()
        audio.category = AVAudioSession.Category.playAndRecord.rawValue
        audio.mode = AVAudioSession.Mode.voiceChat.rawValue
        audio.categoryOptions = [.allowBluetoothHFP]
        RTCAudioSessionConfiguration.setWebRTC(audio)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        } catch { action.fail(); session?.start(agentID: agentID); session?.end(agentID: agentID); return }
        provider.reportCall(with: action.callUUID, updated: Self.outgoingUpdate(handle: action.handle, name: agentName))
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        AgentInteractions().callStarted(toAgent: agentID, name: agentName)
        session?.start(agentID: agentID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard action.callUUID == id else { action.fail(); return }
        endingLocally = true
        if session?.phase == .idle { closeScreen(); releaseAudio() }
        session?.end(agentID: agentID)
        action.fulfill()
        id = nil
        pendingSystemStart = false
        endingLocally = false
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard action.callUUID == id else { action.fail(); return }
        session?.setMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        guard action.callUUID == id else { action.fail(); return }
        held = action.isOnHold
        if held {
            RTCAudioSession.sharedInstance().isAudioEnabled = false
            session?.suspendAudio()
        } else { activateConfirmedAudio() }
        refreshCamera()
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        activated = true
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        activateConfirmedAudio()
        refreshCamera()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        activated = false
        refreshCamera()
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        session?.suspendAudio()
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
    }

    func providerDidReset(_ provider: CXProvider) {
        systemStart?.cancel()
        pendingSystemStart = false
        session?.end(agentID: agentID)
        releaseAudio()
    }

    private func didConfirm() {
        confirmed = true
        if let id { provider.reportOutgoingCall(with: id, connectedAt: Date()) }
        activateConfirmedAudio()
    }

    private func activateConfirmedAudio() {
        guard activated, confirmed, !held, session?.phase == .live else { return }
        RTCAudioSession.sharedInstance().isAudioEnabled = true
        session?.markAudioStarted()
        logAudioRoute("audio started")
    }

    /// Whether the voice hears its own reply (echo) and starts answering
    /// itself depends on where the sound goes: receiver, speaker or
    /// Bluetooth. Each call records its route and mode for whoever reads
    /// the log after a bad call.
    private func logAudioRoute(_ moment: String) {
        let audio = AVAudioSession.sharedInstance()
        let outputs = audio.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        let inputs = audio.currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
        Self.log.notice("Call \(moment, privacy: .public): out \(outputs, privacy: .public) in \(inputs, privacy: .public) mode \(audio.mode.rawValue, privacy: .public)")
    }

    private func releaseAudio() {
        confirmed = false
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        RTCAudioSession.sharedInstance().useManualAudio = false
    }

    private func didFinish() {
        pendingSystemStart = false
        camera?.end()
        if let id, !endingLocally {
            let failed = session?.phase == .failed || session?.phase == .unavailable
                || session?.phase == .microphoneDenied
            provider.reportCall(with: id, endedAt: Date(), reason: failed ? .failed : .remoteEnded)
        }
        if !endingLocally { id = nil }
        releaseAudio()
        if let selection = session?.selectionToAskFor {
            closeScreen { [askFor] in askFor?(selection) }
            return
        }
        if screen?.state.closesByItself == true {
            dismissTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.closeScreen()
            }
        }
    }

    private func hangup() {
        guard let id else {
            systemStart?.cancel()
            pendingSystemStart = false
            closeScreen()
            return
        }
        endingLocally = true
        // Stop media immediately rather than waiting for a system transaction.
        session?.end(agentID: agentID)
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.id == id else { return }
                self.provider.reportCall(with: id, endedAt: Date(), reason: .remoteEnded)
                self.id = nil
                self.pendingSystemStart = false
                self.endingLocally = false
            }
        }
    }

    private func requestMute() {
        guard let id, let session else { return }
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: !session.muted))) { _ in }
    }

    private func toggleSpeaker() {
        let next = !speaker
        do { try AVAudioSession.sharedInstance().overrideOutputAudioPort(next ? .speaker : .none) }
        catch { return }
        speaker = next
        logAudioRoute(next ? "speaker on" : "speaker off")
        refreshScreen()
    }

    private func refreshScreen() {
        guard let session else { return }
        var state = CallScreenState(
            phase: session.phase, caption: session.caption.text,
            personSpeaking: session.caption.speaker == .person, speaking: session.caption.speaking,
            status: session.status, elapsed: session.elapsed, muted: session.muted, speaker: speaker,
            unavailableReason: session.unavailableReason, serviceCause: session.serviceCause,
            gemini: session.isGemini)
        if state.finished {
            state.trouble = session.told?.trouble(on: computerName, changes: true, names: .init(fonsos: [agentID: agentName]))
        }
        state.videoCapable = session.offersCamera && peers?.declinedVideo != true
        state.cameraOn = camera?.state == .on
        state.cameraPosition = camera?.position ?? .back
        state.cameraDenied = camera?.denied == true
        screen?.state = state
        screen?.setCameraPreview(camera?.preview)
    }

    /// Re-checks every camera gate. Any one failing stops capture at once.
    private func refreshCamera() {
        camera?.gates = CallCameraGates(session: session, held: held, audioActive: activated, foreground: foreground,
                                        screenVisible: screenVisible && screen != nil,
                                        connectionReady: peers?.isReady == true || session?.gptLiveVideoSink != nil)
    }

    private func applicationActive(_ active: Bool) {
        foreground = active
        refreshCamera()
    }

    private func showScreen() {
        guard let screen, screen.presentingViewController == nil, let presenter else { return }
        var top = presenter
        while let next = top.presentedViewController { top = next }
        top.present(screen, animated: true)
    }

    private func closeScreen(completion: (() -> Void)? = nil) {
        screen?.dismiss(animated: true, completion: completion)
        screen = nil
        screenVisible = false
        refreshCamera()
    }
}

/// The lease cleanups of earlier calls that have not finished yet. A new
/// call's grant waits for all of them, so a start cancelled in between can
/// never let a later call's grant overtake an earlier surrender or renewal.
/// A Gemini call's report and final work is not a lease cleanup and never
/// joins this barrier.
@MainActor
final class CallLeaseBarrier {
    private var pending: [UInt64: Task<Void, Never>] = [:]
    private var nextID: UInt64 = 0

    /// Keeps `cleanup` until it finishes.
    func retain(_ cleanup: Task<Void, Never>?) {
        guard let cleanup, !pending.values.contains(cleanup) else { return }
        nextID += 1
        let id = nextID
        pending[id] = cleanup
        Task { [weak self] in
            await cleanup.value
            self?.pending[id] = nil
        }
    }

    /// Waits for every cleanup retained so far.
    func wait() async {
        for cleanup in Array(pending.values) { await cleanup.value }
    }

    var unretiredCount: Int { pending.count }
}
