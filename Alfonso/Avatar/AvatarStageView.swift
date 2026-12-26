import AvatarKit
import AvatarStage
import UIKit

@MainActor
protocol SingleCreatureStage: AnyObject {
    var stageView: UIView { get }
    var policy: AvatarStagePlayback.Policy { get }
    var onUpdate: (() -> Void)? { get set }
    func setPageVisible(_ visible: Bool)
    func setCreature(_ avatar: ResolvedAgentAvatar, mood: Mood, reduceMotion: Bool, revision: UInt64)
    func setCreatureMood(_ mood: Mood, reduceMotion: Bool)
    func stop()
}

final class AvatarStageView: UIView, SingleCreatureStage {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    nonisolated static func supportsCreature(_ avatar: ResolvedAgentAvatar) -> Bool {
        CreaturePictureFit.forAvatar(avatar) != nil
    }

    var stageView: UIView { self }

    private let renderer: AvatarStageRenderThread
    /// Only agent pages fit the creature into its drawing's square.
    private let fitsPicture: Bool
    private var pictureFit: CreaturePictureFit?
    private var pictureSquare: CGRect?
    private var started = false
    private var lastSize: AvatarStageRenderThread.PixelSize?
    private var drawableSize: AvatarStageRenderThread.PixelSize?
    private var lastPolicy: AvatarStagePlayback.Policy?
    private var playback = AvatarStagePlayback()
    private var cast: AvatarStageCast?
    private(set) var runID: UInt64 = 0
    private(set) var reading: AvatarStageRenderThread.Reading?
    var policy: AvatarStagePlayback.Policy { playback.policy }
    var onUpdate: (() -> Void)?
    var onPageTap: (() -> Void)?

    init(statsSession: AvatarStageStatsSession? = nil, isCall: Bool = false, fitsPicture: Bool = false,
         pageReport: (@MainActor @Sendable (AvatarStageRenderThread.PageEvent) -> Void)? = nil) {
        renderer = AvatarStageRenderThread(statsSession: statsSession, isCall: isCall, pageReport: pageReport)
        self.fitsPicture = fitsPicture
        playback.pausesForPowerAndHeat = pageReport != nil
        super.init(frame: .zero)
        // A transparent frame replaces the creature image, not its page background.
        if pageReport != nil { isOpaque = false }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            center.addObserver(self, selector: #selector(powerOrHeatChanged), name: name, object: nil)
        }
        for name in [UIScene.willEnterForegroundNotification, UIScene.didActivateNotification,
                     UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(sceneChanged(_:)), name: name, object: nil)
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        samplePowerAndHeat()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        renderer.stop()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        playback.inWindow = window != nil
        let state = window?.windowScene?.activationState
        playback.sceneForeground = state == .foregroundActive || state == .foregroundInactive
        updatePlayback()
        updateSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateSize()
        if playback.pausesForPowerAndHeat, !started { updatePlayback() }
    }

    func setPageVisible(_ visible: Bool) {
        playback.pageVisible = visible
        if visible, fitsPicture { updateSize() }
        updatePlayback()
    }

    func show(_ cast: AvatarStageCast) {
        guard self.cast != cast else { return }
        if self.cast != nil { runID &+= 1 }
        self.cast = cast
        if reading?.available == true { reading = nil }
        playback.mode = cast.mode
        if started { renderer.setMeasurementCast(cast, runID: runID) }
        updatePlayback()
    }

    func play(_ reaction: Reaction) {
        guard playback.mode == .stage, case .running = policy, let key = cast?.seeds.first?.id else { return }
        renderer.play(reaction, key: key)
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard case .running = policy else { return }
        if let onPageTap {
            onPageTap()
            return
        }
        let point = recognizer.location(in: self)
        renderer.tap(x: point.x, y: point.y)
    }

    @objc nonisolated private func powerOrHeatChanged() {
        Task { @MainActor [weak self] in self?.samplePowerAndHeat() }
    }

    private func samplePowerAndHeat() {
        let process = ProcessInfo.processInfo
        playback.lowPower = process.isLowPowerModeEnabled
        playback.thermalState = process.thermalState
        updatePlayback()
    }

    @objc private func sceneChanged(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === window?.windowScene else { return }
        playback.sceneForeground = notification.name == UIScene.willEnterForegroundNotification
            || notification.name == UIScene.didActivateNotification
        updatePlayback()
    }

    private var pixelSize: AvatarStageRenderThread.PixelSize {
        let scale = max(1, traitCollection.displayScale)
        return .init(width: UInt32(max(0, (bounds.width * scale).rounded())),
                     height: UInt32(max(0, (bounds.height * scale).rounded())), scale: scale)
    }

    private func updateSize() {
        let size = pixelSize
        // The stage only takes drawables from the layer; their size and the
        // layer's scale are the app's to set, here on the main thread.
        if size != drawableSize, size.width > 0, size.height > 0, let layer = layer as? CAMetalLayer {
            drawableSize = size
            layer.contentsScale = size.scale
            layer.drawableSize = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        }
        if let pictureFit, bounds.width > 0 {
            let square = pictureFit.square(inStage: bounds.size)
            if square != pictureSquare {
                pictureSquare = square
                if started { renderer.setPicture(square) }
            }
        }
        guard started, lastSize != size else { return }
        lastSize = size
        renderer.resize(size)
    }

    private func updatePlayback() {
        let policy = policy
        if playback.pausesForPowerAndHeat, !started {
            let size = pixelSize
            guard size.width > 0, size.height > 0 else { return }
        }
        guard policy != lastPolicy else { return }
        lastPolicy = policy
        if !started, case .running = policy {
            started = true
            let size = pixelSize
            lastSize = size
            renderer.start(layer: layer as! CAMetalLayer, size: size) { [weak self] reading in
                guard let self else { return }
                guard reading.runID == nil || reading.runID == self.runID else { return }
                self.reading = reading
                self.onUpdate?()
            }
            if let cast { renderer.setMeasurementCast(cast, runID: runID) }
            if let pictureSquare { renderer.setPicture(pictureSquare) }
        }
        if started { renderer.setPlayback(policy) }
        onUpdate?()
    }

    func setCreature(_ avatar: ResolvedAgentAvatar, mood: Mood, reduceMotion: Bool, revision: UInt64) {
        if fitsPicture {
            pictureFit = CreaturePictureFit.forAvatar(avatar)
            updateSize()
        }
        renderer.setPageCreature(avatar, mood: mood, reduceMotion: reduceMotion, revision: revision)
    }

    func setCreatureMood(_ mood: Mood, reduceMotion: Bool) { renderer.setPageMood(mood, reduceMotion: reduceMotion) }
    func playOnPage(_ reaction: Reaction) { renderer.playOnPage(reaction) }
    func setCallSpeaking(_ level: Float) { renderer.setCallSpeaking(level) }
    func settleAfterCall() { renderer.settleAfterCall() }
    func stop() { renderer.stop() }

    #if DEBUG
    func readPageFrames(_ report: @escaping @MainActor @Sendable (Int, Int?) -> Void) { renderer.readPageFrames(report) }
    #endif
}
