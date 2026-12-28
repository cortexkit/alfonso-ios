import Foundation
import Testing
@testable import Alfonso

/// Records waits, completing only a bounded number. Later waits stay suspended
/// until cancellation, keeping timer-driven reads under the test's control.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    private var allowedWaits: Int

    init(allowedWaits: Int = 1) { self.allowedWaits = allowedWaits }

    func record(_ duration: Duration) async throws {
        let permitted = lock.withLock {
            recorded.append(duration)
            guard allowedWaits > 0 else { return false }
            allowedWaits -= 1
            return true
        }
        if !permitted { try await ScriptedFeedClient.ReadGate().wait() }
    }

    var waited: [Duration] { lock.withLock { recorded } }

    func count(of duration: Duration) -> Int { waited.count { $0 == duration } }
}
