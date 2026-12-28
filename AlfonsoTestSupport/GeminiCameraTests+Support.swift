import AVFoundation
import CallKit
import Foundation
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
