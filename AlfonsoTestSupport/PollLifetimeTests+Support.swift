import Foundation
import Observation
import SwiftUI
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// Manually advances poll deadlines; assertions count reads and sleeps, not time.
@MainActor final class PollSleeper {
    private(set) var durations: [Duration] = []
    private var waits: [CheckedContinuation<Void, Never>] = []
    private(set) var cancellations = 0
    private(set) var cancellationSignals = 0

    func sleep(_ duration: Duration) async {
        durations.append(duration)
        await withTaskCancellationHandler {
            await withCheckedContinuation { waits.append($0) }
        } onCancel: {
            Task { @MainActor in self.cancellationSignals += 1 }
        }
        if Task.isCancelled { cancellations += 1 }
    }

    func release() {
        let pending = waits
        waits.removeAll()
        for wait in pending { wait.resume() }
    }
}
