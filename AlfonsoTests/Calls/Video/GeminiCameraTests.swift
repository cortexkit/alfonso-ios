import AVFoundation
import CallKit
import Foundation
import Synchronization
import Testing
import UIKit
import WebRTC
@testable import Alfonso

// MARK: - Stand-ins

/// The phone's camera, standing in for WebRTC's capturer. It counts each
/// permission request, start and stop, and hands the controller frames only
/// when a test emits them.
@MainActor
final class FakeCallCamera: CallCameraDevice {
    var authorization = CallCameraAuthorization.notDetermined
    private(set) var permissionRequests = 0
    private(set) var starts: [CallCameraPosition] = []
    private(set) var stops = 0
    /// The cameras this phone lacks.
    var missing: Set<CallCameraPosition> = []
    /// How the next starts are answered: at once, or, when nil, later by
    /// `finishStart(_:started:)`.
    var startAnswer: Bool? = true
    private var startCompletions: [@MainActor @Sendable (Bool) -> Void] = []
    private var pendingAnswers: [@MainActor @Sendable (Bool) -> Void] = []
    private var frames: (@Sendable (RTCVideoFrame) -> Void)?
    private var interruption: (@MainActor (Bool) -> Void)?
    let preview: CallCameraPreview? = nil

    var isCapturing: Bool { frames != nil }
    var hasPendingAnswer: Bool { !pendingAnswers.isEmpty }

    func requestAccess(_ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        permissionRequests += 1
        pendingAnswers.append(completion)
    }

    /// The person answers the oldest prompt. A grant, like iOS, also changes
    /// the permission read afterwards.
    func answer(_ granted: Bool) {
        guard !pendingAnswers.isEmpty else {
            Issue.record("no permission prompt is waiting")
            return
        }
        authorization = granted ? .authorized : .denied
        pendingAnswers.removeFirst()(granted)
    }

    func canCapture(_ position: CallCameraPosition) -> Bool { !missing.contains(position) }

    func start(_ position: CallCameraPosition, frames: @escaping @Sendable (RTCVideoFrame) -> Void,
               completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        starts.append(position)
        self.frames = frames
        startCompletions.append(completion)
        if let startAnswer { completion(startAnswer) }
    }

    /// Answers the start with this index in `starts`, whatever came after it.
    func finishStart(_ index: Int, started: Bool) { startCompletions[index](started) }

    func stop() {
        stops += 1
        frames = nil
    }

    func setInterruptionHandler(_ handler: (@MainActor (Bool) -> Void)?) { interruption = handler }
    func interrupt(_ began: Bool) { interruption?(began) }

    /// Delivers one captured frame as the camera's thread would.
    func emit(_ frame: RTCVideoFrame = SyntheticFrames.frame()) {
        frames?(frame)
    }

    /// The frame callback of the most recent start, even after a stop, so a
    /// test can deliver a frame that was already on its way.
    private(set) var lastFrames: (@Sendable (RTCVideoFrame) -> Void)?
    func keepCallback() { lastFrames = frames }
}

/// A vendor peer's video slot that counts what it is given.
@MainActor
final class RecordingVideoSink: CallVideoSink {
    private(set) var attachments = 0
    private(set) var detachments = 0
    private(set) var track: RTCVideoTrack?
    var accepts = true
    var videoNegotiated = true

    func attachVideo(_ track: RTCVideoTrack) -> Bool {
        guard accepts else { return false }
        attachments += 1
        self.track = track
        return true
    }

    func detachVideo() {
        if track != nil { detachments += 1 }
        track = nil
    }
}

/// Makes one recording video slot per vendor peer, keeping them in order,
/// and counts readiness changes.
@MainActor
final class SinkFactory {
    private(set) var sinks: [RecordingVideoSink] = []
    var changes = 0

    func make() -> RecordingVideoSink {
        let sink = RecordingVideoSink()
        sinks.append(sink)
        return sink
    }
}

/// The outgoing track's source, keeping every frame it is fed.
@MainActor
final class RecordingVideoOutput: CallVideoOutput {
    let track: RTCVideoTrack
    private(set) var frames: [RTCVideoFrame] = []

    init() {
        let factory = WebRTCShared.factory
        track = factory.videoTrack(with: factory.videoSource(), trackId: "test-camera")
    }

    func feed(_ frame: RTCVideoFrame) { frames.append(frame) }
}

/// A monotonic clock the test moves by hand.
final class CameraTestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: @Sendable () -> ContinuousClock.Instant { { self.instant.withLock { $0 } } }
    func advance(_ seconds: Double) {
        instant.withLock { $0 += .milliseconds(Int64((seconds * 1_000).rounded())) }
    }
}

/// Synthetic camera frames: four solid quadrants, red top left, green top
/// right, blue bottom left and white bottom right, in memory order (row 0
/// is the top of the buffer).
enum SyntheticFrames {
    struct Pixel: Equatable, CustomStringConvertible {
        let red: UInt8, green: UInt8, blue: UInt8
        static let red = Pixel(red: 255, green: 0, blue: 0)
        static let green = Pixel(red: 0, green: 255, blue: 0)
        static let blue = Pixel(red: 0, green: 0, blue: 255)
        static let white = Pixel(red: 255, green: 255, blue: 255)
        static let black = Pixel(red: 0, green: 0, blue: 0)
        var description: String { "(\(red), \(green), \(blue))" }

        /// Within a small tolerance of `other`, for scaled edges.
        func matches(_ other: Pixel) -> Bool {
            abs(Int(red) - Int(other.red)) < 40 && abs(Int(green) - Int(other.green)) < 40
                && abs(Int(blue) - Int(other.blue)) < 40
        }
    }

    static func quadrants(width: Int = 160, height: Int = 120) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]() as CFDictionary] as CFDictionary,
                            &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<height {
            for x in 0..<width {
                let colour: Pixel = switch (x < width / 2, y < height / 2) {
                case (true, true): .red
                case (false, true): .green
                case (true, false): .blue
                case (false, false): .white
                }
                let offset = y * stride + x * 4
                base[offset] = colour.blue
                base[offset + 1] = colour.green
                base[offset + 2] = colour.red
                base[offset + 3] = 255
            }
        }
        return pixels
    }

    static func frame(width: Int = 160, height: Int = 120, rotation: RTCVideoRotation = ._90) -> RTCVideoFrame {
        RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: quadrants(width: width, height: height)),
                      rotation: rotation, timeStampNs: 1)
    }

    static func pixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> Pixel {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let offset = y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
        return Pixel(red: base[offset + 2], green: base[offset + 1], blue: base[offset])
    }
}

/// One camera controller on stand-ins, with every gate open unless a test
/// closes one.
@MainActor
final class CameraRig {
    let device = FakeCallCamera()
    let sink = RecordingVideoSink()
    let output = RecordingVideoOutput()
    let clock = CameraTestClock()
    var sinkAvailable = true
    private(set) lazy var camera = GeminiCameraController(
        device: device, sink: { [unowned self] in sinkAvailable ? sink : nil },
        makeOutput: { [unowned self] in output }, now: clock.now)

    init(open: Bool = true) {
        if open { camera.gates = Self.allOpen }
    }

    static let allOpen = CallCameraGates(live: true, held: false, audioActive: true, foreground: true,
                                         screenVisible: true, connectionReady: true)

    /// Lets the main-actor hop of every frame already handed over run.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

// MARK: - Capture

@MainActor
@Suite(.serialized)
struct GeminiCameraTests {
    // MARK: Geometry

    struct Corners: Sendable, CustomTestStringConvertible {
        let rotation: RTCVideoRotation
        /// Expected colours at the top left, top right, bottom right and
        /// bottom left of the upright picture.
        let upright: [String]
        var testDescription: String { "rotation \(rotation.rawValue)" }
    }

    /// Turning the frame clockwise by WebRTC's rotation moves each marked
    /// corner one place round per quarter turn; the upright picture is then
    /// fitted into 640x360 with black bars and nothing cut off.
    @Test(arguments: [
        Corners(rotation: ._0, upright: ["red", "green", "white", "blue"]),
        Corners(rotation: ._90, upright: ["blue", "red", "green", "white"]),
        Corners(rotation: ._180, upright: ["white", "blue", "red", "green"]),
        Corners(rotation: ._270, upright: ["green", "white", "blue", "red"]),
    ])
    func framesAreTurnedUprightAndFittedWholeIntoOneLandscapeFrame(_ corners: Corners) throws {
        let colours: [String: SyntheticFrames.Pixel] = ["red": .red, "green": .green, "blue": .blue, "white": .white]
        let shaped = try #require(CallFrameShaper().shape(SyntheticFrames.quadrants(width: 160, height: 120),
                                                          rotation: corners.rotation))
        #expect(CVPixelBufferGetWidth(shaped) == 640 && CVPixelBufferGetHeight(shaped) == 360)
        // A 160x120 picture upright is 160x120 or 120x160; either is scaled
        // to the full 360 height and centred.
        let quarterTurn = corners.rotation == ._90 || corners.rotation == ._270
        let contentWidth = quarterTurn ? 270 : 480
        let minX = (640 - contentWidth) / 2
        let maxX = minX + contentWidth - 1
        let inset = 6
        let samples = [(minX + inset, inset), (maxX - inset, inset), (maxX - inset, 359 - inset), (minX + inset, 359 - inset)]
        for (index, (x, y)) in samples.enumerated() {
            let pixel = SyntheticFrames.pixel(shaped, x: x, y: y)
            let expected = try #require(colours[corners.upright[index]])
            #expect(pixel.matches(expected), "corner \(index) at \(x),\(y) is \(pixel), expected \(corners.upright[index])")
        }
        // Black bars on both sides, and no stretching: the picture's middle
        // column and row split the quadrants exactly at the centre.
        #expect(SyntheticFrames.pixel(shaped, x: minX / 2, y: 180).matches(.black))
        #expect(SyntheticFrames.pixel(shaped, x: 639 - minX / 2, y: 180).matches(.black))
        let midX = minX + contentWidth / 2
        #expect(!SyntheticFrames.pixel(shaped, x: midX - 4, y: inset).matches(SyntheticFrames.pixel(shaped, x: midX + 4, y: inset)))
        #expect(!SyntheticFrames.pixel(shaped, x: minX + inset, y: 176).matches(SyntheticFrames.pixel(shaped, x: minX + inset, y: 184)))
    }

    @Test func aSixteenByNineFrameFillsTheWholeFrameWithoutBars() throws {
        let shaped = try #require(CallFrameShaper().shape(SyntheticFrames.quadrants(width: 320, height: 180), rotation: ._0))
        #expect(SyntheticFrames.pixel(shaped, x: 2, y: 2).matches(.red))
        #expect(SyntheticFrames.pixel(shaped, x: 637, y: 2).matches(.green))
        #expect(SyntheticFrames.pixel(shaped, x: 637, y: 357).matches(.white))
        #expect(SyntheticFrames.pixel(shaped, x: 2, y: 357).matches(.blue))
    }

    // MARK: Opting in

    @Test func theFirstEligibleTapAsksOnceAttachesOnceAndSendsUprightLandscapeFrames() async throws {
        let rig = CameraRig()
        #expect(rig.device.permissionRequests == 0 && rig.device.starts.isEmpty, "nothing before a tap")
        rig.camera.toggle()
        #expect(rig.camera.state == .requesting && rig.device.permissionRequests == 1)
        #expect(rig.sink.attachments == 0)
        rig.device.answer(true)
        #expect(rig.camera.state == .on)
        #expect(rig.sink.attachments == 1 && rig.device.starts == [.back])
        rig.device.emit()
        await rig.settle()
        let frame = try #require(rig.output.frames.first)
        #expect(frame.width == 640 && frame.height == 360 && frame.rotation == ._0)
        #expect(rig.camera.framesFed == 1)
    }

    @Test func atMostOneFrameASecondIsSentIncludingAcrossASwitch() async throws {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        rig.device.emit()
        await rig.settle()
        rig.clock.advance(0.5)
        rig.camera.switchCamera()
        #expect(rig.device.starts == [.back, .front] && rig.camera.position == .front)
        rig.device.emit()
        await rig.settle()
        rig.clock.advance(0.499)
        rig.device.emit()
        await rig.settle()
        #expect(rig.output.frames.count == 1, "the switch does not restart the second")
        rig.clock.advance(0.001)
        rig.device.emit()
        await rig.settle()
        #expect(rig.output.frames.count == 2)
        #expect(rig.sink.attachments == 1, "a switch keeps the same attached track")
    }

    struct ClosedGate: Sendable, CustomTestStringConvertible {
        let name: String
        let close: @Sendable (inout CallCameraGates) -> Void
        var testDescription: String { name }
    }

    nonisolated static let closedGates: [ClosedGate] = [
        ClosedGate(name: "not live") { $0.live = false },
        ClosedGate(name: "held") { $0.held = true },
        ClosedGate(name: "CallKit audio inactive") { $0.audioActive = false },
        ClosedGate(name: "background") { $0.foreground = false },
        ClosedGate(name: "screen not visible") { $0.screenVisible = false },
        ClosedGate(name: "connection being replaced") { $0.connectionReady = false },
    ]

    /// A tap while any one gate is closed does nothing at all.
    @Test(arguments: closedGates)
    func aTapWithAnyGateClosedDoesNothing(_ gate: ClosedGate) async throws {
        let rig = CameraRig()
        var gates = CameraRig.allOpen
        gate.close(&gates)
        rig.camera.gates = gates
        rig.camera.toggle()
        #expect(rig.camera.state == .off)
        #expect(rig.device.permissionRequests == 0 && rig.device.starts.isEmpty && rig.sink.attachments == 0)
    }

    /// The camera is interrupted while every other gate holds: a tap does
    /// nothing until the interruption's matching end.
    @Test func aTapDuringACameraOnlyInterruptionDoesNothingUntilItEnds() async throws {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        #expect(rig.camera.state == .on)
        rig.device.interrupt(true)
        #expect(rig.camera.state == .off && rig.sink.detachments == 1 && !rig.device.isCapturing)
        #expect(rig.camera.gates == CameraRig.allOpen)
        rig.camera.toggle()
        rig.device.emit()
        await rig.settle()
        #expect(rig.camera.state == .off && rig.device.starts.count == 1 && rig.sink.attachments == 1)
        #expect(rig.output.frames.isEmpty)
        rig.device.interrupt(false)
        #expect(rig.camera.state == .off, "no automatic restart")
        rig.camera.toggle()
        #expect(rig.camera.state == .on && rig.device.starts.count == 2 && rig.sink.attachments == 2)
    }

    /// A permission answer that arrives after a gate closed and opened again
    /// supplies nothing; only a new tap turns the camera on.
    @Test(arguments: closedGates)
    func aDelayedPermissionAnswerAfterRecoverySuppliesNothing(_ gate: ClosedGate) async throws {
        let rig = CameraRig()
        rig.camera.toggle()
        #expect(rig.device.permissionRequests == 1)
        var gates = CameraRig.allOpen
        gate.close(&gates)
        rig.camera.gates = gates
        rig.camera.gates = CameraRig.allOpen
        rig.device.answer(true)
        rig.device.emit()
        await rig.settle()
        #expect(rig.camera.state == .off)
        #expect(rig.sink.attachments == 0 && rig.device.starts.isEmpty && rig.output.frames.isEmpty)
        rig.camera.toggle()
        #expect(rig.device.permissionRequests == 1, "the grant is remembered; no second prompt")
        #expect(rig.camera.state == .on && rig.sink.attachments == 1)
    }

    /// Each of these stops capture, detaches the track and drops a frame
    /// that was already on its way; nothing restarts afterwards.
    @Test(arguments: closedGates)
    func closingAGateStopsCaptureDetachesAndDropsFramesInFlight(_ gate: ClosedGate) async throws {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        rig.device.keepCallback()
        var gates = CameraRig.allOpen
        gate.close(&gates)
        rig.camera.gates = gates
        #expect(rig.camera.state == .off && rig.device.stops == 1 && rig.sink.detachments == 1)
        rig.device.lastFrames?(SyntheticFrames.frame())
        await rig.settle()
        rig.camera.gates = CameraRig.allOpen
        await rig.settle()
        #expect(rig.output.frames.isEmpty && rig.camera.state == .off)
        #expect(rig.device.starts.count == 1 && rig.sink.attachments == 1)
    }

    @Test func aFrameAlreadyShapedIsDroppedWhenTheCameraTurnsOffBeforeItArrives() async throws {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        rig.device.emit()
        rig.camera.toggle()
        await rig.settle()
        #expect(rig.output.frames.isEmpty && rig.camera.state == .off && rig.sink.detachments == 1)
    }

    @Test func endingTheCallStopsTheCameraForGood() async throws {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        rig.camera.end()
        #expect(rig.camera.state == .off && rig.sink.detachments == 1)
        rig.camera.toggle()
        #expect(rig.device.starts.count == 1)
    }

    @Test func aRefusedTrackAttachmentStopsBeforeAnyCapture() {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.sink.accepts = false
        rig.camera.toggle()
        #expect(rig.camera.state == .off && rig.device.starts.isEmpty)
        rig.sinkAvailable = false
        rig.sink.accepts = true
        rig.camera.toggle()
        #expect(rig.camera.state == .off && rig.device.starts.isEmpty && rig.sink.attachments == 0)
    }

    @Test(arguments: [true, false])
    func aRefusedPermissionShowsTheSettingsLineAndCapturesNothing(_ alreadyDenied: Bool) {
        let rig = CameraRig()
        if alreadyDenied { rig.device.authorization = .denied }
        rig.camera.toggle()
        if !alreadyDenied { rig.device.answer(false) }
        #expect(rig.camera.denied && rig.camera.state == .off)
        #expect(rig.device.starts.isEmpty && rig.sink.attachments == 0)
        #expect(rig.device.permissionRequests == (alreadyDenied ? 0 : 1))
    }

    // MARK: Starting and switching the camera

    @Test func aPhoneWithoutAUsableCameraAttachesNothing() {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.device.missing = [.front, .back]
        rig.camera.toggle()
        #expect(rig.camera.state == .off && !rig.camera.denied)
        #expect(rig.sink.attachments == 0 && rig.device.starts.isEmpty)
    }

    /// The simulator has no camera, so the production camera reports that
    /// rather than leaving the caller waiting.
    @Test func theProductionCameraReportsAMissingCamera() {
        let camera = WebRTCCallCamera()
        var answers: [Bool] = []
        #expect(!camera.canCapture(.front) && !camera.canCapture(.back))
        camera.start(.front, frames: { _ in }, completion: { answers.append($0) })
        #expect(answers == [false] && camera.preview == nil)
    }

    @Test func aStartThatFailsDetachesAndLeavesTheCameraOff() async {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.device.startAnswer = nil
        rig.camera.toggle()
        #expect(rig.camera.state == .starting && rig.camera.preview == nil && rig.sink.attachments == 1)
        rig.device.emit()
        await rig.settle()
        #expect(rig.output.frames.isEmpty, "nothing is sent before the camera is confirmed")
        rig.device.finishStart(0, started: false)
        #expect(rig.camera.state == .off && rig.sink.detachments == 1 && !rig.device.isCapturing)

        rig.device.startAnswer = true
        rig.camera.toggle()
        rig.device.emit()
        await rig.settle()
        #expect(rig.camera.state == .on && rig.output.frames.count == 1, "another tap tries again")
    }

    /// The answer to a start that was turned off arrives while a later one
    /// waits, or after it is on.
    @Test(arguments: [false, true])
    func aLateStartAnswerDoesNotTouchALaterCapture(_ started: Bool) {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.device.startAnswer = nil
        rig.camera.toggle()
        rig.camera.toggle()
        #expect(rig.camera.state == .off)
        rig.device.finishStart(0, started: started)
        #expect(rig.camera.state == .off && rig.sink.detachments == 1, "a late answer turns nothing on")
        rig.camera.toggle()
        rig.device.finishStart(0, started: started)
        #expect(rig.camera.state == .starting)
        rig.device.finishStart(1, started: true)
        rig.device.finishStart(0, started: started)
        #expect(rig.camera.state == .on && rig.sink.detachments == 1 && rig.device.isCapturing)
    }

    /// The other camera is missing, or is there and does not start.
    @Test(arguments: [true, false])
    func aFailedSwitchTurnsTheCameraOffAndKeepsTheWorkingOne(_ missing: Bool) async {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        if missing { rig.device.missing = [.front] } else { rig.device.startAnswer = nil }
        rig.camera.switchCamera()
        if !missing {
            #expect(rig.camera.state == .on && rig.camera.position == .front)
            rig.device.emit()
            await rig.settle()
            #expect(rig.output.frames.isEmpty)
            rig.device.finishStart(1, started: false)
        }
        #expect(rig.camera.state == .off && rig.sink.detachments == 1 && !rig.device.isCapturing)
        #expect(rig.camera.position == .back, "the next tap uses the camera that worked")
    }

    @Test func aSupersededSwitchsFailureDoesNotStopTheNewerOne() {
        let rig = CameraRig()
        rig.device.authorization = .authorized
        rig.camera.toggle()
        rig.device.startAnswer = nil
        rig.camera.switchCamera()
        rig.camera.switchCamera()
        rig.device.finishStart(1, started: false)
        #expect(rig.camera.state == .on && rig.sink.detachments == 0)
        rig.device.finishStart(2, started: true)
        rig.device.finishStart(1, started: false)
        #expect(rig.camera.state == .on && rig.camera.position == .back && rig.sink.detachments == 0)
        #expect(rig.sink.attachments == 1)
    }

    @Test func callKitStartsEveryCallAudioOnly() {
        #expect(CallCoordinator.startAction(id: UUID(), agentID: "synthetic-agent").isVideo == false)
        #expect(CallCoordinator.providerConfiguration().supportsVideo == false)
    }

    // MARK: Vendor peers

    @Test func aWatchedPeerIsReadyOnlyWhileOpenAndCurrent() async throws {
        let h = try await GeminiCallHarness.make()
        let made = SinkFactory()
        let peers = GeminiPeerWatch(videoSink: { _ in made.make() })
        let changes = SinkFactory()
        peers.onChange = { changes.changes += 1 }
        let environment = peers.watching(h.environment)
        let budget = CallPayloadBudget()
        let first = environment.makePeer(GeminiCallComputer.interactionID, budget)
        #expect(!peers.isReady && peers.readySink == nil, "a new peer is not ready")
        try await first.open(url: URL(string: "https://synthetic.invalid/connect/1")!)
        #expect(peers.isReady && !peers.declinedVideo)
        made.sinks[0].videoNegotiated = false
        #expect(!peers.isReady && peers.declinedVideo, "Google took no video")
        #expect(peers.current?.attachVideo(RecordingVideoOutput().track) == false)
        made.sinks[0].videoNegotiated = true
        let track = RecordingVideoOutput().track
        #expect(peers.readySink?.attachVideo(track) == true && made.sinks[0].attachments == 1)

        first.setVendorLossHandler { _, _ in }
        h.peers[0].lose()
        #expect(!peers.isReady, "a lost peer is not ready, even before it closes")
        _ = environment.makePeer(GeminiCallComputer.interactionID, budget)
        #expect(!peers.isReady && !peers.declinedVideo, "its replacement is not ready until it opens")
        first.close()
        #expect(made.sinks[0].detachments == 1)
        #expect(changes.changes >= 4)
        h.peers.forEach { $0.close() }
        await h.tearDown()
    }

    @Test func stoppingAPeersMediaDetachesTheCameraAndEndsReadiness() async throws {
        let h = try await GeminiCallHarness.make()
        let sink = RecordingVideoSink()
        let peers = GeminiPeerWatch(videoSink: { _ in sink })
        let peer = peers.watching(h.environment).makePeer(GeminiCallComputer.interactionID, CallPayloadBudget())
        try await peer.open(url: URL(string: "https://synthetic.invalid/connect/1")!)
        _ = peers.readySink?.attachVideo(RecordingVideoOutput().track)
        peer.stopMedia()
        #expect(!peers.isReady && sink.detachments == 1)
        #expect(peers.current?.attachVideo(RecordingVideoOutput().track) == false)
        peer.close()
        await h.tearDown()
    }
}

// MARK: - Screen

/// The call screen's camera controls and self-view, on a live Gemini call
/// and, for comparison, on a call that offers no camera.
@MainActor
@Suite(.serialized)
struct GeminiCallScreenCameraTests {
    struct Layout: Sendable, CustomTestStringConvertible {
        let name: String
        let size: CGSize
        let compactHeight: Bool
        let largestText: Bool
        let dark: Bool
        var testDescription: String { name }
    }

    nonisolated static let layouts: [Layout] = [
        Layout(name: "phone", size: CGSize(width: 402, height: 874), compactHeight: false, largestText: false, dark: false),
        Layout(name: "compact-portrait", size: CGSize(width: 375, height: 667), compactHeight: false, largestText: false, dark: false),
        Layout(name: "compact-landscape", size: CGSize(width: 667, height: 375), compactHeight: true, largestText: false, dark: false),
        Layout(name: "largest-text-light", size: CGSize(width: 402, height: 874), compactHeight: false, largestText: true, dark: false),
        Layout(name: "largest-text-dark", size: CGSize(width: 402, height: 874), compactHeight: false, largestText: true, dark: true),
        Layout(name: "compact-portrait-largest-text", size: CGSize(width: 375, height: 667), compactHeight: false, largestText: true, dark: true),
        Layout(name: "compact-landscape-largest-text", size: CGSize(width: 667, height: 375), compactHeight: true, largestText: true, dark: false),
        Layout(name: "ipad", size: CGSize(width: 820, height: 1180), compactHeight: false, largestText: false, dark: true),
    ]

    private func host(_ state: CallScreenState, _ layout: Layout) throws -> (UIWindow, CallScreen) {
        let window = try MentionRenderTests.window(style: layout.dark ? .dark : .light)
        window.frame = CGRect(origin: .zero, size: layout.size)
        let screen = CallScreen(agentName: "ALF", creature: UIImage(systemName: "person.crop.circle"), makeRobot: nil)
        if layout.compactHeight { screen.traitOverrides.verticalSizeClass = .compact }
        if layout.largestText { screen.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
        screen.state = state
        window.rootViewController = screen
        window.makeKeyAndVisible()
        screen.view.setNeedsLayout()
        window.layoutIfNeeded()
        return (window, screen)
    }

    private func release(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func visible(_ view: UIView, in root: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current, candidate !== root {
            if candidate.isHidden || candidate.alpha == 0 { return false }
            current = candidate.superview
        }
        return true
    }

    private func frame(_ view: UIView, in root: UIView) -> CGRect { view.convert(view.bounds, to: root) }

    private func render(_ window: UIWindow, name: String) throws {
        guard let folder = try TestRenders.folder("gemini-camera") else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func liveGemini(cameraOn: Bool, denied: Bool = false, caption: String = "") -> CallScreenState {
        var state = CallScreenState(phase: .live, caption: caption, elapsed: 12, gemini: true)
        state.videoCapable = true
        state.cameraOn = cameraOn
        state.cameraDenied = denied
        return state
    }

    @Test func aCallWithoutACameraKeepsItsThreeControls() throws {
        let (window, screen) = try host(CallScreenState(phase: .live, elapsed: 1), Self.layouts[0])
        defer { release(window) }
        let buttons = MentionRenderTests.descendants(screen.view).compactMap { $0 as? UIButton }
            .filter { visible($0, in: screen.view) }
        #expect(Set(buttons.compactMap(\.accessibilityLabel)) == ["Mute", "Speaker", "End call"])
        #expect(!MentionRenderTests.descendants(screen.view).contains { $0 is CallSelfView && visible($0, in: screen.view) })
        #expect(screen.view.accessibilityElements == nil)
    }

    @Test func aGeminiCallShowsNoCameraBeforeItIsLive() throws {
        var state = CallScreenState(phase: .connecting, gemini: true)
        state.cameraOn = true
        let (window, screen) = try host(state, Self.layouts[0])
        defer { release(window) }
        let labels = MentionRenderTests.descendants(screen.view).compactMap { $0 as? UIButton }
            .filter { visible($0, in: screen.view) }.compactMap(\.accessibilityLabel)
        #expect(!labels.contains("Camera") && !labels.contains("Switch camera"))
    }

    /// Mute, Speaker, Camera and End in visual order, each at least 44 pt,
    /// none overlapping, every label whole; with the camera on, the self-view
    /// in the creature area's upper trailing corner, clear of Close, the
    /// text and the controls, and the creature clear of it.
    @Test(arguments: layouts)
    func theCameraControlsAndSelfViewFitWithoutOverlap(_ layout: Layout) throws {
        for (cameraOn, denied) in [(false, true), (true, false)] {
            let state = liveGemini(cameraOn: cameraOn, denied: denied,
                                   caption: layout.compactHeight && layout.largestText ? "" : "Check the build for me.")
            let (window, screen) = try host(state, layout)
            defer { release(window) }
            try render(window, name: "\(layout.name)-camera-\(cameraOn ? "on" : "off")")
            let root = screen.view!
            let views = MentionRenderTests.descendants(root)
            let buttons = views.compactMap { $0 as? UIButton }.filter { visible($0, in: root) }
            let byLabel = Dictionary(buttons.map { ($0.accessibilityLabel ?? "", $0) }, uniquingKeysWith: { first, _ in first })
            let controls = try ["Mute", "Speaker", "Camera", "End call"].map { try #require(byLabel[$0], "\($0) is shown") }

            // Order and size.
            for button in buttons { #expect(frame(button, in: root).width >= 44 && frame(button, in: root).height >= 44) }
            let frames = controls.map { frame($0, in: root) }
            for (index, current) in frames.enumerated().dropFirst() {
                let previous = frames[index - 1]
                let laterInRow = abs(current.minY - previous.minY) < 1 && current.minX > previous.maxX
                #expect(laterInRow || current.minY > previous.maxY, "control \(index) follows the one before it")
            }
            let rows = Set(frames.map { Int($0.minY.rounded()) }).count
            #expect(rows == 1 || rows == 2)
            if rows == 2 { #expect(abs(frames[0].minY - frames[1].minY) < 1 && abs(frames[2].minY - frames[3].minY) < 1) }
            for (index, first) in buttons.enumerated() {
                for second in buttons.dropFirst(index + 1) {
                    #expect(!frame(first, in: root).intersects(frame(second, in: root)),
                            "\(first.accessibilityLabel ?? "") overlaps \(second.accessibilityLabel ?? "")")
                }
            }
            for button in buttons { #expect(root.bounds.contains(frame(button, in: root))) }

            // Every visible label is whole.
            let labels = views.compactMap { $0 as? UILabel }.filter { visible($0, in: root) && !($0.text ?? "").isEmpty }
            for text in ["Mute", "Speaker", "Camera", "End call"] {
                let label = try #require(labels.first { $0.text == text }, "the \(text) caption is shown")
                let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(needed.height <= label.bounds.height + 0.5, "\(text) is not cut off")
                for button in controls { #expect(!frame(label, in: root).intersects(frame(button, in: root))) }
            }

            // VoiceOver reads the camera control with its state.
            let camera = controls[2]
            #expect(camera.accessibilityValue == (cameraOn ? "On" : "Off"))
            #expect(camera.accessibilityTraits.contains(.selected) == cameraOn)
            let elements = try #require(root.accessibilityElements as? [UIView])
            let spoken = elements.map { $0.accessibilityLabel ?? "" }
            #expect(Array(spoken.suffix(4)) == ["Mute", "Speaker", "Camera", "End call"])

            let notice = labels.first { $0.text == CallScreen.cameraDeniedLine }
            #expect((notice != nil) == denied, "the Settings line shows only after a refusal")
            if let notice {
                #expect(root.bounds.contains(frame(notice, in: root)))
                for button in controls { #expect(!frame(notice, in: root).intersects(frame(button, in: root))) }
                #expect(spoken.contains(CallScreen.cameraDeniedLine))
            }

            let tileView = views.first { $0 is CallSelfView && visible($0, in: root) }
            #expect((tileView != nil) == cameraOn)
            guard let tileView else { continue }
            let tile = frame(tileView, in: root)
            let compact = layout.compactHeight || layout.size.height < 700
            #expect(tile.size == (compact ? CallSelfView.compactSize : CallSelfView.regularSize))
            #expect(root.bounds.contains(tile))
            let close = try #require(views.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "Close" })
            #expect(!tile.insetBy(dx: -8, dy: -8).intersects(frame(close, in: root)), "clear of Close")
            for label in labels { #expect(!tile.insetBy(dx: -8, dy: -8).intersects(frame(label, in: root)), "clear of \(label.text ?? "")") }
            for button in controls { #expect(!tile.insetBy(dx: -8, dy: -8).intersects(frame(button, in: root))) }
            let face = try #require(root.subviews.compactMap { $0 as? UIImageView }.first)
            #expect(!face.frame.intersects(tile), "the creature makes room for the self-view")
            let switchButton = try #require(byLabel["Switch camera"])
            #expect(tile.contains(frame(switchButton, in: root)))
            #expect(switchButton.accessibilityValue == "Back")
            let switchIndex = try #require(spoken.firstIndex(of: "Switch camera"))
            #expect(switchIndex < spoken.count - 4, "Switch camera is read before the controls")
            if !layout.compactHeight { #expect(spoken.firstIndex(of: "ALF")! < switchIndex) }
        }
    }

    @Test func theSwitchControlNamesTheCurrentCamera() throws {
        var state = liveGemini(cameraOn: true)
        state.cameraPosition = .front
        let (window, screen) = try host(state, Self.layouts[0])
        defer { release(window) }
        let switchButton = try #require(MentionRenderTests.descendants(screen.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Switch camera" })
        #expect(switchButton.accessibilityValue == "Front")
        var tapped = 0
        screen.onSwitchCamera = { tapped += 1 }
        switchButton.sendActions(for: .touchUpInside)
        #expect(tapped == 1)
    }

    @Test func theCameraControlReportsItsTap() throws {
        let (window, screen) = try host(liveGemini(cameraOn: false), Self.layouts[0])
        defer { release(window) }
        var taps = 0
        screen.onCamera = { taps += 1 }
        let camera = try #require(MentionRenderTests.descendants(screen.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Camera" })
        camera.sendActions(for: .touchUpInside)
        #expect(taps == 1)
    }
}
