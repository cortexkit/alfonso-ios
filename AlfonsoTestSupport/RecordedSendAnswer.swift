import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoBase

enum RecordedSendAnswer {
    /// Gives the pretend computer the same result or refusal a live call would pass to the outbox.
    static func decode(_ data: Data) throws -> PretendSendingComputer.Answer {
        do {
            let result = try FedManagementClient.decodeReply(body: data, method: "session.enqueue_user_message")
            return .body(String(decoding: result, as: UTF8.self))
        } catch let error as ManagementCallError {
            let code = try #require(error.code)
            let detail = try error.detail.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            return .refused(code, detail: detail)
        }
    }
}
