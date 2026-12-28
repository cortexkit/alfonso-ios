import Foundation

extension AppStores {
    var voiceRecordings: VoiceRecordingStore { store { VoiceRecordingStore(directory: places.voiceRecordings) } }
    var voiceWordLists: VoiceWordListCache { store { VoiceWordListCache() } }
}
