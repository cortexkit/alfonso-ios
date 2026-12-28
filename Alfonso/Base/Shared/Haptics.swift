import CoreHaptics
import UIKit

/// All tactile feedback observes the same App Group preference, including in the share sheet.
@MainActor
package enum Haptics {
    package enum Pattern: Equatable, Sendable {
        case selection, light, medium, rigid, success, warning, error
    }

    package static let preferenceKey = "hapticsEnabled"
    package static var isEnabled: Bool {
        get {
            let store = SharedPreferences.current.store(forKey: preferenceKey)
            return store.object(forKey: preferenceKey) as? Bool ?? true
        }
        set {
            SharedPreferences.current.store(forKey: preferenceKey).set(newValue, forKey: preferenceKey)
            if !newValue { activeRamps.forEach { $0.value?.cancel() } }
        }
    }

    #if DEBUG
    package enum Recorded: Equatable {
        case pattern(Pattern), begin, cancel, complete
    }
    // Task-local injection keeps concurrent tests from capturing one another's feedback.
    @TaskLocal package static var recordingSink: (@MainActor @Sendable (Recorded) -> Void)?
    #endif

    package static func play(_ pattern: Pattern) {
        guard isEnabled else { return }
        #if DEBUG
        if let recordingSink {
            recordingSink(.pattern(pattern))
            return
        }
        #endif
        switch pattern {
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .medium: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .rigid: UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private static var engine: CHHapticEngine?
    private static var needsStart = true
    private final class WeakRamp {
        weak var value: HoldRamp?
        init(_ value: HoldRamp) { self.value = value }
    }
    private static var activeRamps: [WeakRamp] = []

    private static func readyEngine() throws -> CHHapticEngine? {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return nil }
        if engine == nil {
            let created = try CHHapticEngine()
            created.playsHapticsOnly = true
            created.isAutoShutdownEnabled = true
            created.stoppedHandler = { _ in
                Task { @MainActor in needsStart = true }
            }
            created.resetHandler = {
                Task { @MainActor in needsStart = true }
            }
            engine = created
        }
        if needsStart {
            try engine?.start()
            needsStart = false
        }
        return engine
    }

    /// A gesture owns its ramp so releasing one hold cannot stop another hold's player.
    @MainActor
    package final class HoldRamp {
        package let duration: TimeInterval
        private var player: (any CHHapticAdvancedPatternPlayer)?
        private var active = false

        package init(duration: TimeInterval) { self.duration = duration }

        package static func pattern(duration: TimeInterval) throws -> CHHapticPattern {
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                .init(parameterID: .hapticIntensity, value: 1),
                .init(parameterID: .hapticSharpness, value: 0)
            ], relativeTime: 0, duration: duration + 0.5)
            let curves = [
                CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
                    .init(relativeTime: 0, value: 0), .init(relativeTime: duration, value: 1)
                ], relativeTime: 0),
                CHHapticParameterCurve(parameterID: .hapticSharpnessControl, controlPoints: [
                    .init(relativeTime: 0, value: 0), .init(relativeTime: duration, value: 0.8)
                ], relativeTime: 0)
            ]
            return try CHHapticPattern(events: [event], parameterCurves: curves)
        }

        package func begin() {
            cancel()
            guard Haptics.isEnabled else { return }
            active = true
            Haptics.activeRamps.removeAll { $0.value == nil }
            Haptics.activeRamps.append(WeakRamp(self))
            #if DEBUG
            if let recordingSink {
                recordingSink(.begin)
                return
            }
            #endif
            do {
                guard let engine = try Haptics.readyEngine() else { return }
                player = try engine.makeAdvancedPlayer(with: Self.pattern(duration: duration))
                try player?.start(atTime: CHHapticTimeImmediate)
            } catch {
                player = nil
                Haptics.needsStart = true
            }
        }

        private func stop() {
            try? player?.stop(atTime: CHHapticTimeImmediate)
            player = nil
            active = false
            Haptics.activeRamps.removeAll { $0.value == nil || $0.value === self }
        }

        package func cancel() {
            guard active else { return }
            #if DEBUG
            if Haptics.isEnabled { recordingSink?(.cancel) }
            #endif
            stop()
        }

        package func complete() {
            #if DEBUG
            if Haptics.isEnabled { recordingSink?(.complete) }
            #endif
            stop()
            Haptics.play(.rigid)
        }
    }
}
