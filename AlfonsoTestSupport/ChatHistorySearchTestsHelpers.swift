import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ChatHistorySearchTestsHelpers {
    static func hit(snippet: String, ranges: [[Int]]) -> ChatSearchHit {
        ChatSearchHit(session: .init(runner: "pi", harness: "pi", session: "s"), messageID: "id",
                      role: "assistant", atMs: 1, snippet: snippet, matchRanges: ranges, source: "message")
    }
}
