import Foundation
import SwiftUI
import UIKit

/// A hosting controller whose tests can follow UIKit's layout events instead of
/// guessing when SwiftUI has realized its view and accessibility trees.
@MainActor
final class LayoutNotifyingHostingController<Content: View>: UIHostingController<Content> {
    private enum WaitFailure: Error, CustomStringConvertible {
        case timedOut

        var description: String {
            "The hosted view did not render its expected content within 30 seconds."
        }
    }

    private var layoutWaits: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var expiredWaits: Set<UUID> = []

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let waits = layoutWaits
        layoutWaits.removeAll()
        for continuation in waits.values { continuation.resume() }
    }

    /// Returns only when the expected content is present. The ceiling covers the
    /// whole wait, so unrelated layout events cannot extend it indefinitely.
    func waitForRenderedContent(until condition: @MainActor () -> Bool) async throws {
        if condition() { return }
        let id = UUID()
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.expireWait(id)
        }
        defer {
            timeout.cancel()
            expiredWaits.remove(id)
            layoutWaits.removeValue(forKey: id)?.resume(throwing: CancellationError())
        }
        while !condition() {
            try Task.checkCancellation()
            try await waitForNextLayout(id)
        }
    }

    private func waitForNextLayout(_ id: UUID) async throws {
        if expiredWaits.contains(id) { throw WaitFailure.timedOut }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if expiredWaits.contains(id) {
                continuation.resume(throwing: WaitFailure.timedOut)
            } else if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                layoutWaits[id] = continuation
            }
        }
    }

    private func expireWait(_ id: UUID) {
        expiredWaits.insert(id)
        layoutWaits.removeValue(forKey: id)?.resume(throwing: WaitFailure.timedOut)
    }
}
