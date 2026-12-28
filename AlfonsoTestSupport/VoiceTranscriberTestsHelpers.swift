import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum VoiceTranscriberTestsHelpers {
    static let wordList = VoiceWordList(
        version: "v1", terms: [.init(text: "Fusiform", weight: 1), .init(text: "Ada", weight: 0.4)],
        privacy: .remoteAllowed, biasRemote: true)
}
