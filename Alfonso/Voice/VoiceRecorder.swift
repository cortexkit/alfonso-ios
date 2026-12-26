import AVFoundation
import Foundation
import Speech

/// Records one voice message into a WAV file, and reports its level for the
/// strip's live line.
///
/// 16 kHz, 16-bit mono PCM: what both the phone's recognizer and the remote
/// engines read, at about 1.9 MB a minute.
@MainActor
final class VoiceRecorder {
    /// The longest recording kept. The recorder stops by itself here, well
    /// under the engines' 25 MiB input limit (about 13 minutes of this format).
    static let maximumDuration: TimeInterval = 10 * 60
    nonisolated static let maximumDurationMs = 10 * 60 * 1000

    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
    ]

    private var recorder: AVAudioRecorder?
    private(set) var recording: VoiceRecording?

    /// Starts recording into a new file from `store`. Throws when the audio
    /// session or the recorder can't start.
    func start(in store: VoiceRecordingStore) throws -> VoiceRecording {
        let session = AVAudioSession.sharedInstance()
        // Recording keeps the keyboard and whatever else is on screen; only
        // the audio route changes, and other audio is ducked while it runs.
        try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.duckOthers, .defaultToSpeaker])
        try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
        let recording = store.newRecording(fileExtension: "wav")
        let recorder = try AVAudioRecorder(url: recording.url, settings: Self.settings)
        recorder.isMeteringEnabled = true
        guard recorder.record(forDuration: Self.maximumDuration) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw VoiceTranscriptionFailure(code: "recorder_unavailable")
        }
        self.recorder = recorder
        self.recording = recording
        return recording
    }

    /// The current level, 0 (silence) to 1 (loud).
    func level() -> CGFloat {
        guard let recorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        return Self.level(fromDecibels: recorder.averagePower(forChannel: 0))
    }

    /// The quietest reading drawn above the floor: room noise and pauses
    /// read as silence.
    nonisolated static let silenceDecibels: Float = -50
    /// The reading drawn at full height: a loud syllable spoken into the phone.
    nonisolated static let fullDecibels: Float = -10

    /// Maps the recorder's average power, in decibels below the loudest
    /// sound the recording can hold (0 dB), to a level from 0 to 1.
    ///
    /// Speech sits in the top 20 to 30 dB of the range, so a straight line
    /// from -50 to 0 dB put every syllable in one narrow band in the upper
    /// middle and the bars barely moved. The span ends at -10 dB instead,
    /// and the curve below it widens the differences between louder and
    /// softer syllables while pauses stay at the floor.
    nonisolated static func level(fromDecibels decibels: Float) -> CGFloat {
        guard decibels.isFinite else { return 0 }
        let span = fullDecibels - silenceDecibels
        let linear = max(0, min(1, (decibels - silenceDecibels) / span))
        return CGFloat(pow(linear, 1.5))
    }

    var isRecording: Bool { recorder?.isRecording ?? false }

    /// Stops and returns the finished recording, or nil when nothing was recording.
    @discardableResult
    func stop() -> VoiceRecording? {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        defer { recording = nil }
        return recording
    }
}

/// Asks for the microphone and speech recognition the way iOS requires.
enum VoicePermissions {
    enum State: Equatable { case granted, denied, undetermined }

    static let microphoneSentence = "Microphone access is off for Alfonso. You can turn it on in Settings."

    static var microphone: State {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .undetermined
        }
    }

    static func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    static var speech: State {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: .granted
        case .denied, .restricted: .denied
        default: .undetermined
        }
    }

    static func requestSpeech() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}

/// Apple's speech recognizer, always on the device, so the audio never leaves
/// the phone. The agent's word list goes in as contextual strings.
struct OnDeviceSpeechRecognizer: VoicePhoneRecognizer {
    let locale: Locale

    init(locale: Locale = .current) {
        self.locale = locale
    }

    var supportsOnDevice: Bool {
        #if DEBUG
        if let pinned = Self.pinnedForTests { return pinned }
        #endif
        return SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    #if DEBUG
    /// Simulators differ in whether they hold the on-device speech model, and
    /// every send box shows its microphone only where speech can be turned
    /// into text. `scripts/run-suite.sh` pins the answer, so a screen draws
    /// the same on every simulator and its stored reference stays valid.
    private static let pinnedForTests = ProcessInfo.processInfo.environment["ALFONSO_ON_DEVICE_SPEECH"].map { $0 == "1" }
    #endif

    var language: String { locale.identifier(.bcp47) }

    func transcribe(_ url: URL, contextualStrings: [String]) async throws -> String {
        switch VoicePermissions.speech {
        case .denied: throw VoiceTranscriptionFailure.speechPermissionDenied
        case .undetermined:
            guard await VoicePermissions.requestSpeech() else { throw VoiceTranscriptionFailure.speechPermissionDenied }
        case .granted: break
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw VoiceTranscriptionFailure.onDeviceUnavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.contextualStrings = contextualStrings
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let box = RecognitionTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                var finished = false
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    guard !finished else { return }
                    if let result, result.isFinal {
                        finished = true
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    } else if error != nil {
                        finished = true
                        continuation.resume(throwing: VoiceTranscriptionFailure(code: "on_device_failed"))
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

private final class RecognitionTaskBox: @unchecked Sendable {
    var task: SFSpeechRecognitionTask?
}
