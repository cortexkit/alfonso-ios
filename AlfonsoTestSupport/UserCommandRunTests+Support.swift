import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer that serves the recorded details, list and previews, and
/// answers runs from a script, keeping every request it was sent.
actor CommandHost: ManagementClient {
    enum Run: Sendable {
        /// The module's reply body (`RunReply`).
        case reply(String)
        /// A refusal carrying `code`.
        case refuse(String)
        case argumentRefusal(Data)
        /// The reply is lost on the way back; the connection holds the call
        /// under an effect id.
        case lost
        /// The module holds the call open, as while it waits for approval.
        case hang
    }

    enum Settled: Sendable {
        case reply(String)
        case indeterminate
        case notSent
    }

    struct Sent: @unchecked Sendable {
        let method: String
        let params: [String: Any]
        var requestID: String? { params["request_id"] as? String }
        var previewVersion: String? { params["preview_version"] as? String }
    }

    private var runs: [Run]
    private var settled: [Settled]
    private var previews: [Data]
    private let previewRefusals: [Int: Data]
    private let previewDelay: Duration
    private let details: Data
    private let list: Data
    /// The reply to every other read, such as the transcript page.
    private let other: Data?
    private(set) var sent: [Sent] = []
    private(set) var lookups = 0

    init(details: Data? = nil, list: Data? = nil, previews: [Data], runs: [Run] = [], settled: [Settled] = [],
         other: Data? = nil, previewRefusals: [Int: Data] = [:], previewDelay: Duration = .zero) throws {
        self.details = try details ?? PhoneCommandSamples.reply("02-details-opencode2", method: .sessionDetails)
        self.list = try list ?? PhoneCommandSamples.reply("05-list-opencode2", method: .commandsList)
        self.previews = previews
        self.runs = runs
        self.settled = settled
        self.other = other
        self.previewRefusals = previewRefusals
        self.previewDelay = previewDelay
    }

    var runRequests: [Sent] { sent.filter { $0.method == FedOperation.commandsRun.rawValue } }
    var previewRequests: [Sent] { sent.filter { $0.method == FedOperation.commandsPreview.rawValue } }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let object = try JSONSerialization.jsonObject(with: FedJSONObject.snapshot(params).jsonData())
        sent.append(Sent(method: method, params: object as? [String: Any] ?? [:]))
        switch method {
        case FedOperation.sessionDetails.rawValue: return details
        case FedOperation.commandsList.rawValue: return list
        case FedOperation.commandsPreview.rawValue:
            let refusal = previewRefusals[previewRequests.count]
            if previewDelay > .zero { try await Task.sleep(for: previewDelay) }
            if let refusal { return try FedManagementClient.decodeReply(body: refusal, method: method) }
            guard !previews.isEmpty else { throw FedFailure.disconnected }
            return previews.count > 1 ? previews.removeFirst() : previews[0]
        case FedOperation.commandsRun.rawValue:
            guard !runs.isEmpty else { throw FedFailure.disconnected }
            switch runs.removeFirst() {
            case .reply(let body): return Data(body.utf8)
            case .refuse(let code): throw FedFailure.moduleError(code: code)
            case .argumentRefusal(let body): return try FedManagementClient.decodeReply(body: body, method: method)
            case .lost: throw LostReply()
            case .hang:
                try await Task.sleep(for: .seconds(600))
                throw CancellationError()
            }
        default:
            if let other { return other }
            throw FedFailure.catalogTargetUnavailable
        }
    }

    struct LostReply: Error {}

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params), effect: "effect-1")
        } catch is LostReply {
            throw ManagementTrackedCallError(effect: "effect-1", underlying: FedFailure.disconnected)
        } catch {
            throw ManagementTrackedCallError(effect: "effect-1", underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups += 1
        guard !settled.isEmpty else { throw FedSettledOutcomeError.timedOut }
        switch settled.removeFirst() {
        case .reply(let body): return Data(body.utf8)
        case .indeterminate: throw FedFailure.indeterminateMutation
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }
}
