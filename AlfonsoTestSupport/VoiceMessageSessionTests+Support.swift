import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Recorder stand-in: writes a few bytes where the real one would record.
@MainActor
final class FakeVoiceRecorder: VoiceRecorderControlling {
    var current: VoiceRecording?
    func start(in store: VoiceRecordingStore) throws -> VoiceRecording {
        let recording = store.newRecording(fileExtension: "wav")
        try Data(repeating: 1, count: 64).write(to: recording.url)
        current = recording
        return recording
    }
    func level() -> CGFloat { 0.5 }
    func stop() -> VoiceRecording? {
        defer { current = nil }
        return current
    }
}
