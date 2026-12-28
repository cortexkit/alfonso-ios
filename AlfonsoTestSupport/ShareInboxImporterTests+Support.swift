import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Answers room posts, recording each, or fails them while `failure` is set.
final class ShareRoomsClient: ManagementClient, @unchecked Sendable {
    struct Post: Equatable {
        var roomId: String
        var text: String
        var sendId: String
    }

    private let lock = NSLock()
    private var recorded: [Post] = []
    private var currentFailure: (any Error)?

    init(failure: (any Error)? = nil) {
        currentFailure = failure
    }

    var posts: [Post] { lock.withLock { recorded } }

    var failure: (any Error)? {
        get { lock.withLock { currentFailure } }
        set { lock.withLock { currentFailure = newValue } }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.roomsPost.rawValue else {
            return try JSONSerialization.data(withJSONObject: [String: Any]())
        }
        let failure = lock.withLock { () -> (any Error)? in
            recorded.append(Post(
                roomId: params["roomId"] as? String ?? "", text: params["text"] as? String ?? "",
                sendId: params["sendId"] as? String ?? ""))
            return currentFailure
        }
        if let failure { throw failure }
        return try JSONEncoder().encode(RoomWriteReceipt(roomId: params["roomId"] as? String ?? "",
            eventId: params["sendId"] as? String ?? "", state: .committed))
    }
}
