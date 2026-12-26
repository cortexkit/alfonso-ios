import CoreHaptics
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct HapticsTests {
    private final class Recording {
        var events: [Haptics.Recorded] = []
        func append(_ event: Haptics.Recorded) { events.append(event) }
    }

    private func withFeedback(_ body: @MainActor (Recording, SharedPreferences) throws -> Void) rethrows {
        let name = "HapticsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = UserDefaults(suiteName: name + ".legacy")!
        defer { legacy.removePersistentDomain(forName: name + ".legacy") }
        let preferences = SharedPreferences(shared: defaults, legacy: legacy)
        let recording = Recording()
        try SharedPreferences.$injected.withValue(preferences) {
            try Haptics.$recordingSink.withValue({ recording.append($0) }) {
                try body(recording, preferences)
            }
        }
    }

    @Test func patternsAreEnabledByDefaultAndUseTheSharedStore() throws {
        withFeedback { recording, preferences in
            #expect(Haptics.isEnabled)
            for pattern: Haptics.Pattern in [.selection, .light, .medium, .rigid, .success, .warning, .error] {
                Haptics.play(pattern)
            }
            #expect(recording.events == [.pattern(.selection), .pattern(.light), .pattern(.medium),
                                         .pattern(.rigid), .pattern(.success), .pattern(.warning), .pattern(.error)])
            Haptics.isEnabled = false
            #expect(preferences.shared?.object(forKey: Haptics.preferenceKey) as? Bool == false)
            #expect(preferences.legacy.object(forKey: Haptics.preferenceKey) == nil)
        }
    }

    @Test func offSilencesGeneratorsAndEveryRampOperation() throws {
        withFeedback { recording, _ in
            Haptics.isEnabled = false
            Haptics.play(.success)
            let ramp = Haptics.HoldRamp(duration: HoldToConfirm.duration)
            ramp.begin()
            ramp.cancel()
            ramp.complete()
            #expect(recording.events.isEmpty)
        }
    }

    @Test func rampBeginsCancelsAndCompletesWithExactlyOneRigidImpact() throws {
        try withFeedback { recording, _ in
            let ramp = Haptics.HoldRamp(duration: HoldToConfirm.duration)
            ramp.begin()
            ramp.cancel()
            ramp.begin()
            ramp.complete()
            ramp.cancel()
            #expect(recording.events == [.begin, .cancel, .begin, .complete, .pattern(.rigid)])
            let pattern = try Haptics.HoldRamp.pattern(duration: HoldToConfirm.duration)
            // The ramp runs the hold, then half a second of release.
            #expect(pattern.duration == HoldToConfirm.duration + 0.5)
        }
    }

    @Test func turningOffStopsAnAlreadyPlayingRamp() throws {
        withFeedback { recording, _ in
            let ramp = Haptics.HoldRamp(duration: HoldToConfirm.duration)
            ramp.begin()
            Haptics.isEnabled = false
            Haptics.isEnabled = true
            ramp.cancel()
            #expect(recording.events == [.begin])
        }
    }

    @Test func recordingStartAndStopUseTheService() throws {
        withFeedback { recording, _ in
            VoiceMessageSession.playHaptic(.start)
            VoiceMessageSession.playHaptic(.stop)
            #expect(recording.events == [.pattern(.medium), .pattern(.light)])
        }
    }

    @Test func deliveredAndQueuedSharesHaveDifferentFeedback() throws {
        withFeedback { recording, _ in
            ShareSuccessPanel.playFeedback(delivered: true)
            ShareSuccessPanel.playFeedback(delivered: false)
            #expect(recording.events == [.pattern(.success), .pattern(.light)])
            Haptics.isEnabled = false
            ShareSuccessPanel.playFeedback(delivered: true)
            #expect(recording.events.count == 2)
            ShareSuccessPanel.playFeedback(delivered: false)
            #expect(recording.events.count == 2)
        }
    }

    @Test func deviceApprovalRecordsSuccessChangedCardAndFailurePatterns() throws {
        withFeedback { recording, _ in
            DeviceApprovalScreenModel.playFeedback(.done, action: .approve)
            DeviceApprovalScreenModel.playFeedback(.cardChanged, action: .approve)
            DeviceApprovalScreenModel.playFeedback(.outcomeUnknown, action: .approve)
            #expect(recording.events == [.pattern(.success), .pattern(.warning), .pattern(.error)])
        }
    }

    @Test func savedResetConfirmsOnlyAnActualReset() {
        withFeedback { recording, _ in
            SavedResetControl.playFeedback(.reset)
            SavedResetControl.playFeedback(.notSent)
            #expect(recording.events == [.pattern(.success), .pattern(.warning)])
        }
    }

    @Test func recoveredApprovalsStaySilentAndForegroundAnswersOptIn() async throws {
        let name = "HapticsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = SharedPreferences(shared: defaults, legacy: defaults)
        let recording = Recording()
        try await SharedPreferences.$injected.withValue(preferences) {
            try await Haptics.$recordingSink.withValue({ recording.append($0) }) {
                for foreground in [false, true] {
                    let fixture = SecretSessionFixture()
                    await fixture.vault.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow")))
                    // The store's dispatch deadline and the vault use the same sample clock.
                    let store = ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt }, makeSecretSession: { _ in fixture.session() })
                    let record = try SecretUseSamples.record("single-phone-get.json")
                    store.apply(page: ElicitationListPage(records: [record], unreadable: []))
                    if foreground {
                        _ = await store.answerSecretUse(record, envelope: Data(), feedback: true)
                    } else {
                        _ = await store.answerSecretUse(record, envelope: Data())
                        #expect(recording.events.isEmpty)
                    }
                    #expect(store.localState(id: record.id) == .answeredHere)
                }
                #expect(recording.events == [.pattern(.success)])
            }
        }
    }

    @Test func rampHasOneContinuousEventAndTwoLinearCurves() throws {
        let pattern = try Haptics.HoldRamp.pattern(duration: 3)
        let data = try JSONSerialization.data(withJSONObject: pattern.exportDictionary())
        let dictionary = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try #require(dictionary["Pattern"] as? [[String: Any]])
        let events = entries.compactMap { $0["Event"] as? [String: Any] }
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event["EventType"] as? String == "HapticContinuous")
        #expect((event["EventDuration"] as? NSNumber)?.doubleValue == 3.5)
        let curves = entries.compactMap { $0["ParameterCurve"] as? [String: Any] }
        #expect(curves.count == 2)
        for (id, peak) in [("HapticIntensityControl", 1.0), ("HapticSharpnessControl", 0.8)] {
            let curve = try #require(curves.first { $0["ParameterID"] as? String == id })
            let points = try #require(curve["ParameterCurveControlPoints"] as? [[String: Any]])
            #expect(points.count == 2)
            let start = try #require(points.first)
            let end = try #require(points.last)
            #expect((start["Time"] as? NSNumber)?.doubleValue == 0)
            #expect((start["ParameterValue"] as? NSNumber)?.doubleValue == 0)
            #expect((end["Time"] as? NSNumber)?.doubleValue == 3)
            let value = try #require((end["ParameterValue"] as? NSNumber)?.doubleValue)
            #expect(abs(value - peak) < 0.0001)
        }
    }

    @Test func allThreeHoldsDriveTheirOwnRamp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        // The shared full-width hold uses the duration supplied by its caller.
        for (file, ramp, duration) in [("Alfonso/Chat/KeyboardAttachedComposer.swift", "stopRamp", "HoldToConfirm.stopDuration"),
                                       ("Alfonso/Commands/CommandComposerRow.swift", "holdRamp", "HoldToConfirm.duration"),
                                       ("Alfonso/Shared/UIKit/PaperHoldButton.swift", "ramp", "duration")] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for method in ["begin", "cancel", "complete"] {
                #expect(source.contains("\(ramp).\(method)()"), "\(file) does not drive ramp \(method)")
            }
            #expect(source.contains("Haptics.HoldRamp(duration: \(duration))"), "\(file) ramp duration")
        }
        let shared = try String(contentsOf: root.appendingPathComponent("Alfonso/Shared/UIKit/PaperHoldButton.swift"), encoding: .utf8)
        #expect(shared.contains("duration: TimeInterval = HoldToConfirm.duration"))
        let shell = try String(contentsOf: root.appendingPathComponent("Alfonso/Shells/ShellScreenView.swift"), encoding: .utf8)
        #expect(shell.contains("duration: HoldToConfirm.stopDuration"))
        #expect(SavedResetControl.button(width: 320, action: {}).make() is PaperHoldButton)
    }

    @Test func dockTicksOncePerUserLensChangeAndNeverForAppMovement() throws {
        try withFeedback { recording, _ in
            let dock = AlfonsoDockView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
            let items = (0..<5).map {
                DockItem(agentID: "agent\($0)", displayName: "Agent \($0)", avatar: nil,
                         waitingCount: 0, isBlocking: false)
            }
            dock.setItems(items, focusedID: "agent0")
            dock.layoutIfNeeded()
            let scroll = try #require(dock.subviews.compactMap { $0 as? UIScrollView }.first)
            dock.focus(index: 2, animated: false, notify: true)
            dock.scrollViewDidEndScrollingAnimation(scroll)
            dock.setItems(Array(items.reversed()), focusedID: "agent2")
            dock.perform(NSSelectorFromString("didDoubleTap"))
            #expect(recording.events.isEmpty)

            @MainActor func putLens(on index: Int) {
                scroll.contentOffset.x = CGFloat(index) * AlfonsoDockView.itemWidth
                    + AlfonsoDockView.itemWidth / 2 - dock.bounds.width / 2
            }
            putLens(on: 3)
            dock.scrollViewDidEndDragging(scroll, willDecelerate: false)
            dock.scrollViewDidEndDragging(scroll, willDecelerate: false)
            putLens(on: 4)
            dock.scrollViewDidEndDecelerating(scroll)
            dock.scrollViewDidEndDecelerating(scroll)
            #expect(recording.events == [.pattern(.selection), .pattern(.selection)])
        }
    }

    @Test func generatorsAndCoreHapticsAreConfinedToTheService() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let forbidden = ["UIImpactFeedbackGenerator", "UISelectionFeedbackGenerator",
                         "UINotificationFeedbackGenerator", ".sensoryFeedback(", "CHHapticEngine"]
        for directory in ["Alfonso", "AlfonsoShare"] {
            let files = try #require(FileManager.default.enumerator(
                at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" && url.lastPathComponent != "Haptics.swift" {
                let source = try String(contentsOf: url, encoding: .utf8)
                for token in forbidden {
                    #expect(!source.contains(token), "\(url.lastPathComponent) bypasses Haptics with \(token)")
                }
            }
        }
    }
}
