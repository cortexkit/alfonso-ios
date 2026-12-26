import Foundation
import os
import QuartzCore

/// Timings contain operation names and durations only, never request or model contents.
enum ModelPickerTiming {
    private static let logger = Logger(subsystem: "io.cortexkit.alfonso", category: "model-picker")

    @discardableResult
    static func begin(_ step: String) -> CFTimeInterval {
        let time = CACurrentMediaTime()
        logger.info("\(step, privacy: .public) issue uptime=\(time, privacy: .public)")
        return time
    }

    static func end(_ step: String, since start: CFTimeInterval) {
        let elapsed = (CACurrentMediaTime() - start) * 1_000
        logger.info("\(step, privacy: .public) reply elapsed_ms=\(elapsed, privacy: .public)")
    }

    @MainActor
    static func call(_ client: any ManagementClient, method: String, params: [String: any Sendable]) async throws -> Data {
        let start = begin(method)
        defer { end(method, since: start) }
        return try await client.call(method: method, params: params)
    }
}
