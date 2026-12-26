import Foundation

/// A send box can share the screen with a chat, but cannot take its microphone.
@MainActor
final class VoiceMicrophoneUse {
    static let shared = VoiceMicrophoneUse()

    private weak var sendBox: VoiceMessageSession?
    private weak var chat: VoiceMessageSession?

    var sendBoxIsBusy: Bool { sendBox?.usesMicrophone == true }

    func blocks(_ session: VoiceMessageSession) -> Bool {
        if sendBox !== session, sendBoxIsBusy { return true }
        return session.isSendBox && chat?.usesMicrophone == true
    }

    func started(_ session: VoiceMessageSession) {
        if session.isSendBox { sendBox = session }
        else { chat = session }
    }
}
