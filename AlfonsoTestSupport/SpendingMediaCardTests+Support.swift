import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Replays served consent bytes through the production reply decoder and
/// records every call, so a test can prove what was (or wasn't) sent.
actor SpendingMediaConsentClient: ManagementClient {
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }
    private var replies: [String: [Data]] = [:]
    private(set) var calls: [Call] = []
    private var holdsAnswers = false
    private var held: CheckedContinuation<Void, Never>?
    /// Answers refused by the store's own dispatch check before they left.
    private(set) var vetoes = 0
    var isHoldingAnswer: Bool { held != nil }

    /// Holds every answer just before the store's dispatch check runs, until
    /// `release()`, so a test can change the card while a write waits to leave.
    func holdAnswers() { holdsAnswers = true }

    func release() {
        holdsAnswers = false
        held?.resume()
        held = nil
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if method == FedOperation.consentAnswer.rawValue, holdsAnswers {
            await withCheckedContinuation { held = $0 }
        }
        guard dispatchAllowed?() != false else {
            vetoes += 1
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: nil)
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    func enqueue(_ operation: FedOperation, _ body: Data) {
        replies[operation.rawValue, default: []].append(body)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        guard replies[method]?.isEmpty == false, let body = replies[method]?.removeFirst() else {
            throw FedFailure.moduleError(code: "unscripted", message: "Not scripted")
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }

    var answers: [Call] { calls.filter { $0.method == FedOperation.consentAnswer.rawValue } }
}
