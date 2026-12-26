import AvatarKit
import AvatarStage
import Foundation

struct AvatarStagePlayback: Equatable, Sendable {
    static let stageFrameRate: UInt32 = 60
    static let workingFrameRate: UInt32 = 30

    enum Mode: Equatable, Sendable {
        case stage, plaza

        var frameRate: UInt32 { self == .stage ? AvatarStagePlayback.stageFrameRate : AvatarStagePlayback.workingFrameRate }
    }

    enum Limit: Equatable, Sendable {
        case lowPower, heat
    }

    enum Policy: Equatable, Sendable {
        case paused(heat: Bool)
        case running(fps: UInt32, limits: [Limit])
    }

    var inWindow = false
    var pageVisible = false
    var sceneForeground = false
    var lowPower = false
    var thermalState: ProcessInfo.ThermalState = .nominal
    var mode: Mode = .stage
    var pausesForPowerAndHeat = false

    var policy: Policy {
        let critical = thermalState == .critical
        guard !critical, inWindow, pageVisible, sceneForeground else {
            return .paused(heat: critical)
        }
        var limits: [Limit] = []
        if lowPower { limits.append(.lowPower) }
        if thermalState == .serious { limits.append(.heat) }
        if pausesForPowerAndHeat, !limits.isEmpty {
            return .paused(heat: thermalState == .serious)
        }
        return .running(fps: limits.isEmpty ? mode.frameRate : min(mode.frameRate, 30), limits: limits)
    }
}

/// Motion commands for the single creature on an agent page. A settled pose
/// needs no more display-link ticks unless the view resizes or motion wakes it.
struct AvatarStagePageMotion {
    struct SettleRequest: Equatable {
        let rest: Rest
        let instantly: Bool
    }

    private(set) var mood: Mood
    private(set) var reduceMotion: Bool
    private let allowsWorkingLoop: Bool
    private(set) var settled = false
    private var settling = false
    private var pendingReaction: Reaction?
    private var reactionUntil = 0.0

    init(mood: Mood, reduceMotion: Bool, allowsWorkingLoop: Bool = true) {
        self.mood = mood
        self.reduceMotion = reduceMotion
        self.allowsWorkingLoop = allowsWorkingLoop
    }

    var statusLoop: StatusLoop? { allowsWorkingLoop && mood == .working && !reduceMotion ? .working : nil }

    mutating func setMood(_ mood: Mood, reduceMotion: Bool) -> Bool {
        guard self.mood != mood || self.reduceMotion != reduceMotion else { return false }
        self.mood = mood
        self.reduceMotion = reduceMotion
        wake()
        if reduceMotion { pendingReaction = nil; reactionUntil = 0 }
        return true
    }

    mutating func queue(_ reaction: Reaction) {
        guard !reduceMotion else { return }
        pendingReaction = reaction
        wake()
    }

    mutating func takeReaction(ready: Bool, at time: TimeInterval) -> Reaction? {
        guard ready, let pendingReaction else { return nil }
        self.pendingReaction = nil
        reactionUntil = time + 3
        return pendingReaction
    }

    func isReacting(at time: TimeInterval) -> Bool { pendingReaction != nil || time < reactionUntil }

    /// Ask the stage to settle once; if a reaction was just sent, the stage
    /// waits for it to finish before easing into the awake pose.
    mutating func beginSettle(ready: Bool) -> SettleRequest? {
        guard !settled, !settling, reduceMotion || (ready && statusLoop == nil && pendingReaction == nil) else { return nil }
        settling = true
        return SettleRequest(rest: .awake, instantly: reduceMotion)
    }

    mutating func didSettle() -> Bool {
        guard settling else { return false }
        settling = false
        settled = true
        reactionUntil = 0
        return true
    }

    mutating func wake() {
        settled = false
        settling = false
    }

    func wantsFrame(ready: Bool, resized: Bool) -> Bool { !ready || resized || !settled }
}
