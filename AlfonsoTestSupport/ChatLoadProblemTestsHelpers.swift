import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum ChatLoadProblemTestsHelpers {
    static func readCauseSamples() throws -> [(file: String, operation: FedOperation, body: Data, expected: String)] {
        let folder = TestFolders.fixtures
            .appendingPathComponent("phone-reader-read-cause-v1")
        let samples: [(String, FedOperation, Bool)] = [
            ("01-page-key-unavailable.json", .sessionTranscriptPage, true),
            ("02-details-key-unavailable.json", .sessionDetails, true),
            ("03-page-credentials-unavailable.json", .sessionTranscriptPage, true),
            ("04-page-no-cause.json", .sessionTranscriptPage, false),
            ("05-page-cause-not-a-code.json", .sessionTranscriptPage, false),
        ]
        return try samples.map { file, operation, unlocking in
            let body = try Data(contentsOf: folder.appendingPathComponent(file))
            let expected = unlocking
                ? "This chat is still unlocking after a restart. It tries again by itself."
                : "Studio can't be reached right now, so this chat can't be read. It tries again by itself."
            return (file, operation, body, expected)
        }
    }
}
