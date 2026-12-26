import AvatarStage
import Foundation
import OSLog
import QuartzCore
import Synchronization

final class AvatarStageStatsSession: Sendable {
    struct Frame {
        struct Timing {
            let p50Us: UInt64
            let p99Us: UInt64
            let maxUs: UInt64
            let count: UInt32
        }

        let cpu: Timing?
        let acquire: Timing
        let gpu: Timing?
        let framesDropped: UInt64
        let gpuMemoryBytes: UInt64
    }

    struct MemoryPart {
        let name: String
        let bytes: UInt64
        let peakBytes: UInt64

        static func parts(of report: StageMemoryReport) -> [Self] {
            [
                ("layers", report.layers),
                ("residentLayers", report.residentLayers),
                ("targets", report.targets),
                ("meshes", report.meshes),
                ("cpuPixels", report.cpuPixels),
                ("cpuRobotPixels", report.cpuRobotPixels),
                ("cpuStagePixels", report.cpuStagePixels),
                ("cpuWorkerPixels", report.cpuWorkerPixels),
            ].map { name, figure in
                Self(name: name, bytes: figure.bytes, peakBytes: figure.peakBytes)
            }
        }
    }

    private struct Buffer {
        var runID: UInt64 = 0
        var nextLogTime = -Double.infinity
        var lines: [String] = []
        var oldest = 0

        mutating func append(_ line: String, capacity: Int) {
            if lines.count < capacity {
                lines.append(line)
            } else {
                lines[oldest] = line
                oldest = (oldest + 1) % capacity
            }
        }
    }

    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "AvatarStageStats")
    private let buffer = Mutex(Buffer())
    private let openedAt: TimeInterval
    private let capacity: Int
    private let writeNotice: @Sendable (String) -> Void

    init(openedAt: TimeInterval = CACurrentMediaTime(), capacity: Int = 900,
         writeNotice: (@Sendable (String) -> Void)? = nil) {
        precondition(capacity > 0)
        self.openedAt = openedAt
        self.capacity = capacity
        self.writeNotice = writeNotice ?? { line in Self.logger.notice("\(line, privacy: .public)") }
    }

    // Called from the render thread's stats sample (every 0.5 s, and once on pause).
    // Reads memory and writes at most once a second, and does neither while paused or without a frame reading.
    func record(_ frame: Frame?, at time: TimeInterval, mode: AvatarStagePlayback.Mode,
                policy: AvatarStagePlayback.Policy, robotCount: Int, skipped: Int, runID: UInt64 = 0,
                memory: () -> [MemoryPart]?) {
        guard let frame, case .running(let fps, let limits) = policy else { return }
        let line = buffer.withLock { buffer -> String? in
            if buffer.runID != runID { buffer = Buffer(runID: runID) }
            guard time >= buffer.nextLogTime else { return nil }
            buffer.nextLogTime = time + 1
            let reasons = limits.map { $0 == .lowPower ? "lowPower" : "heat" }.joined(separator: ",")
            let count = max(0, robotCount - skipped)
            let shown = mode == .stage ? min(1, count) : count
            var line = "mode=\(mode == .stage ? "stage" : "plaza") fpsCap=\(fps) limits=\(reasons.isEmpty ? "none" : reasons)"
                + " robotsShown=\(shown) robotsSkipped=\(skipped)"
            line += timingFields("cpu", frame.cpu)
            line += timingFields("acquire", frame.acquire) + " acquireCount=\(frame.acquire.count)"
            line += timingFields("gpu", frame.gpu)
            line += " framesDropped=\(frame.framesDropped) gpuMemoryBytes=\(frame.gpuMemoryBytes)"
            line += memoryFields(memory())
            let elapsed = String(format: "%.3f", time - openedAt)
            buffer.append("+\(elapsed)s \(line)", capacity: capacity)
            return line
        }
        if let line { writeNotice(line) }
    }

    /// The seed and creature versions identify comparable workloads across devices.
    func shareText(deviceModel: String, iOSVersion: String, appVersion: String, appBuild: String,
                   cast: AvatarStageCast?, runID: UInt64 = 0) -> String {
        let snapshot = buffer.withLock { $0 }
        let kinds = cast?.kinds.map { "\($0.type):v\($0.version)" }.joined(separator: ",") ?? ""
        let header = "device=\(deviceModel) iOS=\(iOSVersion) appVersion=\(appVersion) appBuild=\(appBuild)"
            + " stageRobot=\(cast?.seeds.first?.id ?? "none") creatures=\(kinds.isEmpty ? "none" : kinds)"
        // A share can arrive before the first sample of the newly selected cast.
        guard snapshot.runID == runID else { return header }
        return ([header] + snapshot.lines[snapshot.oldest...] + snapshot.lines[..<snapshot.oldest])
            .joined(separator: "\n")
    }

    private func timingFields(_ kind: String, _ timing: Frame.Timing?) -> String {
        guard let timing else { return " \(kind)=unavailable" }
        return " \(kind)P50Us=\(timing.p50Us) \(kind)P99Us=\(timing.p99Us) \(kind)MaxUs=\(timing.maxUs)"
    }

    private func memoryFields(_ parts: [MemoryPart]?) -> String {
        guard let parts else { return " memory=unavailable" }
        return parts.map { " \($0.name)Bytes=\($0.bytes) \($0.name)PeakBytes=\($0.peakBytes)" }.joined()
    }
}

extension AvatarStageStatsSession.Frame {
    init(_ stats: StageFrameStats) {
        cpu = Self.timing(stats.cpu)
        acquire = Timing(stats.acquire)
        gpu = Self.timing(stats.gpu)
        framesDropped = stats.framesDropped
        gpuMemoryBytes = stats.gpuMemoryBytes
    }

    private static func timing(_ timing: StageTiming?) -> Timing? {
        guard let timing, timing.count > 0 else { return nil }
        return Timing(timing)
    }
}

extension AvatarStageStatsSession.Frame.Timing {
    fileprivate init(_ timing: StageTiming) {
        self.init(p50Us: timing.p50Us, p99Us: timing.p99Us, maxUs: timing.maxUs, count: timing.count)
    }
}
