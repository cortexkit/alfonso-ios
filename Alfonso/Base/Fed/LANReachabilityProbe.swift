import Foundation
import Network
import os

/// Answers one question the dial trace cannot: when the LAN candidate fails,
/// did the packet reach the computer at all?
///
/// The transport reports a lost LAN candidate as a failure at `carrierConnect`,
/// which covers two situations with opposite causes and opposite fixes:
///
/// - REFUSED, in milliseconds. The packet arrived and something answered "no".
///   The path works; the daemon is not listening where expected.
/// - TIMED OUT, after seconds. Nothing answered at all, so the packet never
///   completed the trip — a network or permission fact between the two devices,
///   which no amount of code on either end can fix.
///
/// Telling those apart otherwise needs a person to run an experiment on the
/// phone while on the right network. This does it in one tap, using a plain TCP
/// connection with no protocol on top, so nothing about trust material,
/// handshakes or module ids can colour the result.
package enum LANReachabilityProbe {

    package struct Result: Sendable {
        package let summary: String
        package let milliseconds: Int

        package init(summary: String, milliseconds: Int) {
            self.summary = summary
            self.milliseconds = milliseconds
        }
    }

    /// Opens a bare TCP connection and reports what happened.
    ///
    /// The timeout is deliberately short: a LAN connect either completes in tens
    /// of milliseconds or is not going to complete, so waiting the full dial
    /// budget would only make the reader wait to learn the same thing.
    package static func probe(host: String, port: UInt16, timeout: Duration = .seconds(4)) async -> Result {
        let start = DispatchTime.now().uptimeNanoseconds
        let elapsed = { Int((DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000) }

        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return Result(summary: "\(port) is not a valid port", milliseconds: 0)
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: endpointPort,
            using: .tcp)

        let outcome: String = await withCheckedContinuation { continuation in
            // Resumed exactly once: the state handler and the timeout race, and
            // whichever arrives first clears the handler so the other cannot
            // resume a continuation that is already spent.
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ text: String) {
                let alreadyResumed = resumed.withLock { was -> Bool in
                    defer { was = true }
                    return was
                }
                guard alreadyResumed == false else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: text)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish("REACHED — the computer accepted a connection on this port")
                case let .waiting(error):
                    // Waiting means the path is not usable yet rather than
                    // refused; on a LAN this is where a blocked route sits.
                    finish("BLOCKED — \(Self.describe(error))")
                case let .failed(error):
                    finish("REFUSED — \(Self.describe(error))")
                case .cancelled:
                    finish("cancelled")
                case .setup, .preparing:
                    break
                @unknown default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))

            Task {
                try? await Task.sleep(for: timeout)
                finish("NO ANSWER — nothing replied within \(timeout). The packets are not"
                    + " completing the trip: this is a network or permission fact between"
                    + " the two devices, not something either end can fix in code.")
            }
        }
        return Result(summary: outcome, milliseconds: elapsed())
    }

    /// Names the common cases plainly; anything else keeps its own text rather
    /// than being folded into a guess.
    private static func describe(_ error: NWError) -> String {
        switch error {
        case let .posix(code):
            switch code {
            case .ECONNREFUSED:
                return "connection refused — the packet ARRIVED and nothing is listening"
                    + " on that port"
            case .EHOSTUNREACH:
                return "no route to that address from this network"
            case .ETIMEDOUT:
                return "timed out — nothing answered"
            case .ENETDOWN, .ENETUNREACH:
                return "this device has no route to that network"
            default:
                return "\(code)"
            }
        case let .dns(code):
            return "name lookup failed (\(code))"
        default:
            return String(describing: error)
        }
    }
}
