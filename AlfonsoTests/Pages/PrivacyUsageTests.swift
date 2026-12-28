import Foundation
import Testing
@testable import AlfonsoTestSupport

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

    /// iOS takes the translations of these texts and of the app's name from a catalog in the target that asks, and
    /// Apple's review reads the English that project.yml puts into the Info.plist. `scripts/words.py check` compares
    /// the files; this looks at what the app and its share extension were built with.
    @Test func theAppAndItsShareExtensionCarryTheseTextsForTranslation() throws {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        let share = try #require(Bundle(url: plugIns.appendingPathComponent("AlfonsoShare.appex")))
        for (bundle, count) in [(Bundle.main, 7), (share, 2)] {
            let plist = try #require(bundle.infoDictionary)
            let file = try #require(bundle.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: nil,
                                               localization: "en"), "\(bundle.bundlePath) has no InfoPlist.strings")
            let english = try #require(NSDictionary(contentsOf: file) as? [String: String])
            let shown = plist.filter { $0.key.hasSuffix("UsageDescription") || $0.key == "CFBundleDisplayName" }
            #expect(shown.count == count)
            for (key, text) in shown { #expect(english[key] == text as? String, "\(bundle.bundlePath): \(key)") }
        }
    }
}
