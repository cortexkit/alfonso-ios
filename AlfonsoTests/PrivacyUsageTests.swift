import Foundation
import Testing

/// iOS terminates an app that uses a protected capability without saying why
/// in its Info.plist. The tests run inside the app, so they read the bundle the
/// app ships with, not project.yml.
struct PrivacyUsageTests {
    /// Device approvals and the signing test sign with a Secure Enclave key
    /// that asks for Face ID. Without the NSFaceIDUsageDescription entry in
    /// Info.plist, iOS closes the app when that signing key is used.
    @Test func theAppSaysWhyItUsesFaceID() throws {
        let reason = try #require(Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String)
        #expect(!reason.isEmpty)
    }

    /// Holding the creature button records a voice message, and the phone's
    /// own recognizer may turn it into text. iOS closes an app that records or
    /// recognizes speech without these two entries, so both must ship.
    @Test func theAppSaysWhyItRecordsAndRecognizesSpeech() throws {
        for key in ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"] {
            let reason = try #require(Bundle.main.object(forInfoDictionaryKey: key) as? String, "\(key) is missing")
            #expect(!reason.isEmpty, "\(key) is empty")
        }
    }
}
