import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

@MainActor
enum DeviceApprovalNoticeStoreTestsHelpers {
    /// The service's side of a control socket: frames the test pushes are
    /// what the client receives, and every frame the client sends is kept.
    actor ScriptedControlSocket: FedWebSocketStream {
        private var inbound: [FedWebSocketMessage] = []
        private var waiting: CheckedContinuation<FedWebSocketMessage?, Never>?
        private(set) var sent: [String] = []
        private(set) var closed = false

        func push(_ text: String) {
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: .text(text))
            } else {
                inbound.append(.text(text))
            }
        }

        func send(_ message: FedWebSocketMessage) async throws {
            if case let .text(text) = message { sent.append(text) }
        }

        func receive() async throws -> FedWebSocketMessage? {
            if !inbound.isEmpty { return inbound.removeFirst() }
            if closed { return nil }
            return await withCheckedContinuation { waiting = $0 }
        }

        func close() async {
            closed = true
            waiting?.resume(returning: nil)
            waiting = nil
        }

        var acks: [String] { sent.filter { $0.contains("_ack\"") } }
    }
}
