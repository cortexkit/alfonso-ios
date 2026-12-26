import AVFoundation
import CoreImage
import Foundation
import Synchronization
import UIKit
import WebRTC

// MARK: - Eligibility

/// Every condition a call's camera needs, checked again at the tap,
/// when permission is answered, when the track is attached, at a camera
/// switch and before each frame. A capture interruption is latched by the
/// controller itself, until its matching end.
struct CallCameraGates: Equatable, Sendable {
    /// The call is live and its vendor connection carries video.
    var live = false
    var held = false
    /// CallKit's audio session is active.
    var audioActive = false
    var foreground = false
    var screenVisible = false
    /// The vendor connection is open and is not being replaced.
    var connectionReady = false

    var allowCapture: Bool { live && !held && audioActive && foreground && screenVisible && connectionReady }
}

extension CallCameraGates {
    /// The gates for `session` as its owner sees it now. Only a live Gemini
    /// call, or a live GPT-Live call that negotiated video, can carry it.
    @MainActor
    init(session: CallSession?, held: Bool, audioActive: Bool, foreground: Bool, screenVisible: Bool,
         connectionReady: Bool) {
        self.init(live: session?.offersCamera == true, held: held, audioActive: audioActive,
                  foreground: foreground, screenVisible: screenVisible, connectionReady: connectionReady)
    }
}

enum CallCameraPosition: Sendable, Equatable {
    case front, back

    var toggled: CallCameraPosition { self == .front ? .back : .front }
}

enum CallCameraAuthorization: Sendable, Equatable {
    case authorized, notDetermined, denied
}

/// What the self-view shows: the capture session, its camera and whether
/// the preview is mirrored. Only the front camera's preview is.
struct CallCameraPreview {
    let session: AVCaptureSession
    let device: AVCaptureDevice
    let mirrored: Bool
}

// MARK: - Seams

/// The camera hardware as a call uses it. Production uses WebRTC's camera
/// capturer; tests supply a stand-in that counts permission requests,
/// starts and frames.
@MainActor
protocol CallCameraDevice: AnyObject {
    /// The camera permission now, read without prompting.
    var authorization: CallCameraAuthorization { get }
    /// Asks for camera access; `completion` runs once on the main actor.
    func requestAccess(_ completion: @escaping @MainActor @Sendable (Bool) -> Void)
    /// Whether there is a camera at `position` with a format a call can send.
    func canCapture(_ position: CallCameraPosition) -> Bool
    /// Starts or switches capture to `position`. Every captured frame goes
    /// to `frames`, on whatever thread the camera delivers it. `completion`
    /// runs once with whether that camera is capturing. It can run after a
    /// later start or stop.
    func start(_ position: CallCameraPosition, frames: @escaping @Sendable (RTCVideoFrame) -> Void,
               completion: @escaping @MainActor @Sendable (Bool) -> Void)
    func stop()
    /// What the self-view shows while capture runs; nil for stand-ins.
    var preview: CallCameraPreview? { get }
    /// Receives true when capture is interrupted and false at its end.
    func setInterruptionHandler(_ handler: (@MainActor (Bool) -> Void)?)
}

/// Where the call's camera track goes: the vendor peer's negotiated video
/// slot. Attaching never renegotiates.
@MainActor
protocol CallVideoSink: AnyObject {
    /// The vendor's answer accepted video from the phone and none back.
    var videoNegotiated: Bool { get }
    @discardableResult
    func attachVideo(_ track: RTCVideoTrack) -> Bool
    func detachVideo()
    /// The camera feeding the attached track is confirmed to be capturing.
    func videoCaptureStarted()
    /// The attached track's camera is being switched. The new one counts as
    /// capturing only at the next `videoCaptureStarted()`.
    func videoCaptureRestarting()
}

/// Only a destination that times the camera needs these.
extension CallVideoSink {
    func videoCaptureStarted() {}
    func videoCaptureRestarting() {}
}

extension GeminiConnection: CallVideoSink {}

/// The outgoing camera track and the source that feeds it.
@MainActor
protocol CallVideoOutput: AnyObject {
    var track: RTCVideoTrack { get }
    func feed(_ frame: RTCVideoFrame)
}

/// A WebRTC video source and track made from the app's one factory. Frames
/// reach the source as if from a capturer; the source itself never sees the
/// camera.
@MainActor
final class WebRTCCallVideoOutput: CallVideoOutput {
    let track: RTCVideoTrack
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer

    init() {
        let factory = WebRTCShared.factory
        source = factory.videoSource()
        track = factory.videoTrack(with: source, trackId: "call-camera")
        capturer = RTCVideoCapturer(delegate: source)
    }

    func feed(_ frame: RTCVideoFrame) {
        source.capturer(capturer, didCapture: frame)
    }
}

// MARK: - Frames

/// Lets a frame cross from the camera's thread to the main actor. Frames are
/// never changed after they are made.
struct CallVideoFrame: @unchecked Sendable {
    let frame: RTCVideoFrame
}

/// At most one outgoing frame per second on a monotonic clock, for the whole
/// call, across camera switches. A frame is admitted only while no earlier
/// one is still on its way to the sender, and the second is counted from
/// when a frame was actually fed, so delivery delays can never bunch two
/// frames together.
final class CallFramePacer: Sendable {
    nonisolated static let interval: Duration = .seconds(1)

    private struct State {
        var lastFed: ContinuousClock.Instant?
        var inFlight = false
    }

    private let now: @Sendable () -> ContinuousClock.Instant
    private let state = Mutex(State())

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    /// Whether a frame captured now may go towards the sender.
    func admit() -> Bool {
        let instant = now()
        return state.withLock { state in
            guard !state.inFlight else { return false }
            if let last = state.lastFed, instant - last < Self.interval { return false }
            state.inFlight = true
            return true
        }
    }

    /// The admitted frame was fed, or dropped.
    func finish(fed: Bool) {
        let instant = now()
        state.withLock { state in
            state.inFlight = false
            if fed { state.lastFed = instant }
        }
    }
}

/// The capture generation that frames on the camera's thread compare with.
/// Every stop, switch or new start moves it on, so a frame or callback from
/// before is recognised and dropped.
final class CallCaptureGeneration: Sendable {
    private let value = Mutex<UInt64>(0)

    func advance() -> UInt64 {
        value.withLock {
            $0 += 1
            return $0
        }
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        value.withLock { $0 == generation }
    }
}

/// Turns each camera frame upright and fits the whole picture into one
/// fixed 640x360 landscape frame, padding the unused area black: no crop,
/// no distortion, no mirroring and no rotation left for the receiver.
final class CallFrameShaper: @unchecked Sendable {
    // Unchecked: Core Image contexts are safe to share between threads.
    nonisolated static let width = 640
    nonisolated static let height = 360

    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                              .cacheIntermediates: false])

    /// The shaped frame as a new BGRA pixel buffer, or nil if the input is
    /// empty or a buffer cannot be made.
    func shape(_ input: CVPixelBuffer, rotation: RTCVideoRotation) -> CVPixelBuffer? {
        let width = CGFloat(Self.width)
        let height = CGFloat(Self.height)
        var image = CIImage(cvPixelBuffer: input)
        guard image.extent.width > 0, image.extent.height > 0 else { return nil }
        image = image.transformed(by: Self.upright(rotation))
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let scale = min(width / image.extent.width, height / image.extent.height)
        let fitted = CGSize(width: image.extent.width * scale, height: image.extent.height * scale)
        let offset = CGPoint(x: ((width - fitted.width) / 2).rounded(), y: ((height - fitted.height) / 2).rounded())
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: offset.x, y: offset.y)))
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let composed = image.cropped(to: canvas).composited(over: CIImage(color: CIColor.black).cropped(to: canvas))
        guard let output = Self.makeBuffer() else { return nil }
        context.render(composed, to: output, bounds: canvas, colorSpace: nil)
        return output
    }

    /// The turn that makes a frame upright. WebRTC's rotation is the number
    /// of degrees to turn clockwise; Core Image's y axis points up, so a
    /// clockwise turn is a negative angle. Exact values keep the edges on
    /// whole pixels.
    static func upright(_ rotation: RTCVideoRotation) -> CGAffineTransform {
        switch rotation {
        case ._90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case ._180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case ._270: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        default: .identity
        }
    }

    private static func makeBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]() as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }
}

// MARK: - Controller

/// The camera of one call. Nothing touches the camera before an
/// explicit tap while every gate holds: no device discovery, no permission
/// request, no track and no frame. Any gate failing stops capture, detaches
/// the track and moves the capture generation on, so every outstanding
/// callback and frame from before is dropped; nothing restarts by itself,
/// and only a new eligible tap turns the camera back on.
@MainActor
final class GeminiCameraController {
    enum State: Equatable {
        case off
        /// Waiting for the person to answer the permission prompt.
        case requesting
        /// The track is attached and the camera has not confirmed it is
        /// capturing. The screen still shows the camera off.
        case starting
        case on
    }

    private(set) var state = State.off
    /// A call opens the rear camera, because people turn it on to show the
    /// Fonso something.
    private(set) var position = CallCameraPosition.back
    /// The camera permission was refused; the screen says where to allow it.
    private(set) var denied = false
    /// Capture is interrupted, from its start until its matching end.
    private(set) var interrupted = false
    /// Frames handed to the sender, for tests and diagnostics.
    private(set) var framesFed = 0
    var onChange: (() -> Void)?

    var gates = CallCameraGates() {
        didSet { if !isEligible { stop() } }
    }

    var isEligible: Bool { !ended && !interrupted && gates.allowCapture }

    /// The self-view's picture, only while the camera is on.
    var preview: CallCameraPreview? { state == .on ? device.preview : nil }

    private let device: any CallCameraDevice
    private let sink: @MainActor () -> (any CallVideoSink)?
    private let makeOutput: @MainActor () -> any CallVideoOutput
    private let pacer: CallFramePacer
    private let shaper = CallFrameShaper()
    private let liveGeneration = CallCaptureGeneration()
    private var generation: UInt64 = 0
    private var output: (any CallVideoOutput)?
    private weak var attached: (any CallVideoSink)?
    /// The newest start was confirmed. No frame is sent before that, nor
    /// while a switch waits for its own confirmation.
    private var capturing = false
    /// The last camera that did start, used again after another one fails.
    private var workingPosition: CallCameraPosition?
    private var ended = false

    /// `sink` gives the current vendor peer's video slot, or nil while no
    /// ready peer exists.
    init(device: any CallCameraDevice, sink: @escaping @MainActor () -> (any CallVideoSink)?,
         makeOutput: @escaping @MainActor () -> any CallVideoOutput = { WebRTCCallVideoOutput() },
         now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.device = device
        self.sink = sink
        self.makeOutput = makeOutput
        pacer = CallFramePacer(now: now)
        device.setInterruptionHandler { [weak self] began in self?.captureInterruption(began: began) }
    }

    /// The Camera control: turns the camera off, or on when every gate holds.
    /// A tap while anything is missing does nothing.
    func toggle() {
        guard state == .off else {
            stop()
            return
        }
        guard isEligible else { return }
        denied = false
        let generation = advance()
        switch device.authorization {
        case .authorized:
            begin(generation)
        case .denied:
            deny()
        case .notDetermined:
            state = .requesting
            onChange?()
            device.requestAccess { [weak self] granted in self?.accessAnswered(granted, generation: generation) }
        }
    }

    /// The Switch camera control on the self-view.
    func switchCamera() {
        guard state == .on, isEligible, output != nil else { return }
        guard device.canCapture(position.toggled) else {
            stop()
            return
        }
        position = position.toggled
        capturing = false
        attached?.videoCaptureRestarting()
        startDevice(advance())
        onChange?()
    }

    /// The call ended: capture stops for good.
    func end() {
        ended = true
        stop()
        device.setInterruptionHandler(nil)
    }

    /// Stops capture, detaches the track and drops every outstanding
    /// callback and frame.
    func stop() {
        let wasActive = state != .off || output != nil
        _ = advance()
        guard wasActive else { return }
        device.stop()
        attached?.detachVideo()
        attached = nil
        output = nil
        capturing = false
        state = .off
        onChange?()
    }

    private func advance() -> UInt64 {
        generation = liveGeneration.advance()
        return generation
    }

    private func accessAnswered(_ granted: Bool, generation: UInt64) {
        // A late answer, after any stop or gate change, supplies nothing.
        guard generation == self.generation, state == .requesting else { return }
        guard isEligible else {
            stop()
            return
        }
        if granted { begin(generation) } else { deny() }
    }

    private func deny() {
        state = .off
        denied = true
        onChange?()
    }

    private func begin(_ generation: UInt64) {
        guard generation == self.generation, isEligible, let sink = sink(), device.canCapture(position) else {
            stop()
            return
        }
        let output = makeOutput()
        guard sink.attachVideo(output.track) else {
            stop()
            return
        }
        self.output = output
        attached = sink
        state = .starting
        startDevice(generation)
    }

    private func startDevice(_ generation: UInt64) {
        device.start(position, frames: frames(for: generation)) { [weak self] started in
            self?.startFinished(started, generation: generation)
        }
    }

    /// The camera started, or could not. An answer to an earlier start, after
    /// any stop, switch or new start, changes nothing.
    private func startFinished(_ started: Bool, generation: UInt64) {
        guard generation == self.generation, output != nil else { return }
        guard started, isEligible else {
            if let workingPosition { position = workingPosition }
            stop()
            return
        }
        capturing = true
        workingPosition = position
        state = .on
        attached?.videoCaptureStarted()
        onChange?()
    }

    /// The camera thread's path for `generation`: drop anything stale or
    /// faster than the pacer allows, shape the rest off the main actor, and
    /// check everything again on the main actor before the sender sees it.
    private func frames(for generation: UInt64) -> @Sendable (RTCVideoFrame) -> Void {
        let live = liveGeneration
        let pacer = pacer
        let shaper = shaper
        return { [weak self] frame in
            guard live.isCurrent(generation), let buffer = (frame.buffer as? RTCCVPixelBuffer)?.pixelBuffer,
                  pacer.admit() else { return }
            guard let shaped = shaper.shape(buffer, rotation: frame.rotation) else {
                pacer.finish(fed: false)
                return
            }
            let outgoing = CallVideoFrame(frame: RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: shaped),
                                                               rotation: ._0, timeStampNs: frame.timeStampNs))
            Task { @MainActor [weak self] in
                guard let self else {
                    pacer.finish(fed: false)
                    return
                }
                self.feed(outgoing, generation: generation)
            }
        }
    }

    private func feed(_ frame: CallVideoFrame, generation: UInt64) {
        let current = sink()
        let fed = generation == self.generation && state == .on && capturing && isEligible
            && attached != nil && current != nil && attached === current
        if fed, let output {
            output.feed(frame.frame)
            framesFed += 1
        }
        pacer.finish(fed: fed && output != nil)
    }

    private func captureInterruption(began: Bool) {
        interrupted = began
        if began { stop() }
        onChange?()
    }
}

// MARK: - Vendor peers

/// Follows which vendor peer is current for one Gemini call, so the camera
/// feeds only a peer that is open and is not being replaced. The call's
/// owner wraps the peer factory with `watching(_:)`; each peer made then
/// reports its opening, its loss, its close and the end of its media.
@MainActor
final class GeminiPeerWatch {
    /// Raised whenever the current peer's readiness may have changed.
    var onChange: (() -> Void)?
    private(set) var current: GeminiWatchedPeer?
    private let videoSink: @MainActor (any GeminiCallPeer) -> (any CallVideoSink)?

    /// `videoSink` gives a peer's video slot; tests replace it to count
    /// attachments on stand-in peers.
    init(videoSink: @escaping @MainActor (any GeminiCallPeer) -> (any CallVideoSink)? = { $0 as? any CallVideoSink }) {
        self.videoSink = videoSink
    }

    /// `environment` with every peer it makes watched by this object.
    func watching(_ environment: GeminiCallEnvironment) -> GeminiCallEnvironment {
        var watched = environment
        let make = environment.makePeer
        watched.makePeer = { [weak self] interactionID, budget in
            let inner = make(interactionID, budget)
            guard let self else { return inner }
            let peer = GeminiWatchedPeer(inner: inner, video: videoSink(inner), watch: self)
            // A new peer means the one before is being replaced.
            current = peer
            onChange?()
            return peer
        }
        return watched
    }

    var isReady: Bool { current?.isReadyForVideo == true }

    /// Google answered without taking video, so this call has no camera to offer.
    var declinedVideo: Bool { current.map { $0.isOpen && !$0.videoNegotiated } ?? false }

    /// The current peer's video slot, only while that peer is ready.
    var readySink: (any CallVideoSink)? { isReady ? current : nil }

    fileprivate func changed(_ peer: GeminiWatchedPeer) {
        guard peer === current else { return }
        onChange?()
    }
}

/// One vendor peer as the call uses it, unchanged, with its readiness
/// visible to the camera. Every call passes straight through.
@MainActor
final class GeminiWatchedPeer: GeminiCallPeer, CallVideoSink {
    let inner: any GeminiCallPeer
    private let video: (any CallVideoSink)?
    private weak var watch: GeminiPeerWatch?
    private var opened = false
    private var lost = false
    private var closed = false
    private var mediaStopped = false

    init(inner: any GeminiCallPeer, video: (any CallVideoSink)?, watch: GeminiPeerWatch) {
        self.inner = inner
        self.video = video
        self.watch = watch
    }

    var videoNegotiated: Bool { video?.videoNegotiated == true }

    /// Open, not lost, not closed, still carrying media, and with a vendor that takes video.
    var isReadyForVideo: Bool { opened && !lost && !closed && !mediaStopped && inner.isOpen && videoNegotiated }

    var outboundChannelID: GeminiOutboundChannelID { inner.outboundChannelID }
    var interactionID: String { inner.interactionID }
    var isOpen: Bool { inner.isOpen }
    var messages: AsyncStream<GeminiChannelDelivery> { inner.messages }

    func send(_ event: Data) -> GeminiOutboundSend { inner.send(event) }
    func setWritableHandler(_ handler: (@MainActor () -> Void)?) { inner.setWritableHandler(handler) }

    func open(url: URL) async throws {
        try await inner.open(url: url)
        opened = true
        watch?.changed(self)
    }

    func setVendorLossHandler(_ handler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?) {
        guard let handler else {
            inner.setVendorLossHandler(nil)
            return
        }
        inner.setVendorLossHandler { [weak self] channel, loss in
            // The camera stops before the call starts its recovery.
            if let self {
                self.lost = true
                self.watch?.changed(self)
            }
            handler(channel, loss)
        }
    }

    func setAudioEnabled(_ enabled: Bool) { inner.setAudioEnabled(enabled) }
    func setMicrophoneMuted(_ muted: Bool) { inner.setMicrophoneMuted(muted) }

    func stopMedia() {
        mediaStopped = true
        detachVideo()
        inner.stopMedia()
        watch?.changed(self)
    }

    func level() async -> CGFloat { await inner.level() }
    func remoteLevel() async -> CGFloat { await inner.remoteLevel() }

    func close() {
        closed = true
        detachVideo()
        inner.close()
        watch?.changed(self)
    }

    @discardableResult
    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        guard isReadyForVideo, let video else { return false }
        return video.attachVideo(track)
    }

    func detachVideo() {
        video?.detachVideo()
    }
}

// MARK: - Production camera

/// The phone's cameras through WebRTC's camera capturer. Nothing here runs
/// before the controller asks, which it does only after an eligible tap.
@MainActor
final class WebRTCCallCamera: CallCameraDevice {
    private let relay = CallCameraFrameRelay()
    private var capturer: RTCCameraVideoCapturer?
    private var observers: [NSObjectProtocol] = []
    private var interruption: (@MainActor (Bool) -> Void)?
    private(set) var preview: CallCameraPreview?

    var authorization: CallCameraAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func requestAccess(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in completion(granted) }
        }
    }

    func canCapture(_ position: CallCameraPosition) -> Bool { Self.camera(at: position) != nil }

    func start(_ position: CallCameraPosition, frames: @escaping @Sendable (RTCVideoFrame) -> Void,
               completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let (device, format) = Self.camera(at: position) else {
            completion(false)
            return
        }
        let capturer = capturer ?? makeCapturer()
        relay.setHandler(frames)
        let fps = Self.frameRate(for: format)
        // Unchecked: only read, on the queue WebRTC runs this session on.
        nonisolated(unsafe) let session = capturer.captureSession
        let deviceID = device.uniqueID
        // WebRTC answers on its own capture queue. It reports only a camera it
        // could not lock, so the session is asked whether it really runs.
        capturer.startCapture(with: device, format: format, fps: fps) { @Sendable error in
            let started = error == nil && Self.isCapturing(session, from: deviceID)
            Task { @MainActor in completion(started) }
        }
        preview = CallCameraPreview(session: capturer.captureSession, device: device, mirrored: position == .front)
    }

    func stop() {
        relay.setHandler(nil)
        capturer?.stopCapture()
        preview = nil
    }

    func setInterruptionHandler(_ handler: (@MainActor (Bool) -> Void)?) {
        interruption = handler
        guard handler == nil else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func makeCapturer() -> RTCCameraVideoCapturer {
        let capturer = RTCCameraVideoCapturer(delegate: relay)
        self.capturer = capturer
        let center = NotificationCenter.default
        for (name, began) in [(AVCaptureSession.wasInterruptedNotification, true),
                              (AVCaptureSession.interruptionEndedNotification, false)] {
            observers.append(center.addObserver(forName: name, object: capturer.captureSession, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.interruption?(began) }
            })
        }
        return capturer
    }

    private static func camera(at position: CallCameraPosition) -> (AVCaptureDevice, AVCaptureDevice.Format)? {
        let wanted: AVCaptureDevice.Position = position == .front ? .front : .back
        guard let device = RTCCameraVideoCapturer.captureDevices().first(where: { $0.position == wanted }),
              let format = format(for: device) else { return nil }
        return (device, format)
    }

    nonisolated private static func isCapturing(_ session: AVCaptureSession, from deviceID: String) -> Bool {
        session.isRunning && session.inputs.contains { ($0 as? AVCaptureDeviceInput)?.device.uniqueID == deviceID }
    }

    /// The smallest format that still covers the outgoing 640x360 frame, so
    /// the camera does no more work than the frame needs.
    private static func format(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        func area(_ format: AVCaptureDevice.Format) -> Int32 {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return size.width * size.height
        }
        let covering = formats.filter {
            let size = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return size.width >= Int32(CallFrameShaper.width) && size.height >= Int32(CallFrameShaper.height)
        }
        return covering.min { area($0) < area($1) } ?? formats.max { area($0) < area($1) }
    }

    /// A smooth self-view; the pacer still sends at most one frame a second.
    private static func frameRate(for format: AVCaptureDevice.Format) -> Int {
        let highest = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 15
        return max(1, min(15, Int(highest)))
    }

}

/// Receives the capturer's frames on its thread and hands them to the
/// current capture's path. WebRTC holds its delegate weakly, so the camera
/// keeps this object alive.
final class CallCameraFrameRelay: NSObject, RTCVideoCapturerDelegate, Sendable {
    private let handler = Mutex<(@Sendable (RTCVideoFrame) -> Void)?>(nil)

    func setHandler(_ handler: (@Sendable (RTCVideoFrame) -> Void)?) {
        self.handler.withLock { $0 = handler }
    }

    func capturer(_ capturer: RTCVideoCapturer, didCapture frame: RTCVideoFrame) {
        handler.withLock { $0 }?(frame)
    }
}
