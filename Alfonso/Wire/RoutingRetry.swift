import Foundation

/// Right after a computer woke up, or while the vault that keeps its AI keys
/// and sign-ins starts, routing doesn't know yet which there are. It answers `routing_not_ready` and says when to ask again.
/// It chose nothing then, so asking anew is safe, also for a choice.
enum RoutingRetry {
    /// Asks again up to three times. After that the refusal goes to the caller.
    static func run<T>(
        isolation: isolated (any Actor)? = #isolation,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        operation: () async throws -> T
    ) async throws -> T {
        for _ in 0..<3 {
            do { return try await operation() } catch {
                guard let wait = wait(after: error) else { throw error }
                try await sleep(wait)
            }
        }
        return try await operation()
    }

    private static func wait(after error: any Error) -> Duration? {
        guard let refusal = VoiceTranscriber.refusal(from: error), refusal.code == "routing_not_ready" else { return nil }
        return .milliseconds(min(5_000, max(500, refusal.retryAfterMs ?? 1_000)))
    }
}
