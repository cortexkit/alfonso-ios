import Foundation
@testable import Alfonso

extension SentMessageStore {
    static func scratch() -> SentMessageStore {
        SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("sent-\(UUID())", isDirectory: true))
    }
}
