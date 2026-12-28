import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

struct AcceptOperatorAuthentication: OperatorAuthenticating {
    func authenticate(action: OperatorAction) async throws {}
}

final class OperatorTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock().now
    var now: ContinuousClock.Instant { lock.withLock { instant } }
    func advance(_ duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}
