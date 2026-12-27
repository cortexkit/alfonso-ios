import Foundation

enum LegacyChatKeySweep {
    static func remove(from defaults: UserDefaults) {
        defaults.removeObject(forKey: "reader.transcript-content")
        defaults.removeObject(forKey: "chatToolDetails")
        defaults.removeObject(forKey: "messageDedupeEvidenceByComputer")
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("reader.transcript-content.simple.") {
            defaults.removeObject(forKey: key)
        }
    }

    /// Earlier builds could write speech into the message field as it was
    /// spoken, and kept a list of its failures in the shared defaults: times
    /// and causes, never words. Nothing reads it now.
    static func removeShared(from defaults: UserDefaults?) {
        defaults?.removeObject(forKey: "dictation.failures.v1")
    }
}
