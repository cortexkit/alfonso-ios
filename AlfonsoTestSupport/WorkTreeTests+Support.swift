import Foundation
import Testing
@testable import Alfonso

actor WorkTreeSampleClient: ManagementClient {
    private var replies: [Data]
    init(_ replies: [Data]) { self.replies = replies }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if replies.count > 1 { return replies.removeFirst() }
        return replies[0]
    }
}
