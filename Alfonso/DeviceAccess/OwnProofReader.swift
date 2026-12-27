import Foundation
import Observation
import SubcFed
import UIKit

/// What `callosum.own_proof_read` answers: `state` as sent and, from a Callosum
/// that reports session proof, whether this session's signature was proven.
struct OwnProofAnswer: Equatable, Sendable {
    let state: String
    let sessionProven: Bool?

    init(state: String, sessionProven: Bool? = nil) {
        self.state = state
        self.sessionProven = sessionProven
    }

    /// Only `none` and `accepted` tell this phone something it acts on. `waiting`,
    /// `refused` and `withdrawn` belong to Android proofs, and any future state
    /// is unknown too: each shows nothing and never marks a session to redial.
    enum Reading: Equatable, Sendable {
        case noProof
        case accepted(sessionProven: Bool?)
        case unknown
    }

    var reading: Reading {
        switch state {
        case "none": return .noProof
        case "accepted": return .accepted(sessionProven: sessionProven)
        default: return .unknown
        }
    }
}

extension OwnProofAnswer.Reading {
    /// Whether the computer hasn't confirmed that this phone runs the genuine
    /// Alfonso app: it has no proof of it, or this session began without a valid
    /// signature. It then offers the phone none of the operations its modules
    /// declare. A computer that doesn't say whether the session was proven is
    /// older, and nothing follows from its answer.
    var leavesAppUnconfirmed: Bool {
        switch self {
        case .noProof, .accepted(sessionProven: .some(false)): true
        case .accepted, .unknown: false
        }
    }
}

extension ManagementClient {
    /// Whether a call failed because the computer hasn't confirmed this app: it
    /// doesn't offer the operation, and said that the phone's proof is missing.
    /// It answers, so it is neither silent nor worth trying again.
    func hasNotConfirmedApp(after error: any Error) -> Bool {
        guard ownProofReading?.leavesAppUnconfirmed == true else { return false }
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure { return true }
        return false
    }
}

/// What the app says about a computer that hasn't confirmed this app. A
/// computer without a name is "The computer".
enum UnconfirmedAppWords {
    /// In place of the computer's connection state.
    static let state = String(localized: .DeviceAccess.appUnconfirmedState)

    static func title(_ computer: String?) -> String {
        String(localized: .DeviceAccess.computerUnconfirmed(computer: computer))
    }

    static func sentence(_ computer: String?) -> String {
        String(localized: .DeviceAccess.computerUnconfirmedSentence(computer: computer))
    }

    /// The same about one or several computers.
    static func title(_ computers: [String?]) -> String {
        computers.count == 1 ? title(computers[0]) : String(localized: .DeviceAccess.computersUnconfirmed(count: computers.count))
    }

    /// The person's Fonsos show by themselves once the computers have confirmed the app.
    static func fonsosComeLater(from computers: [String?]) -> String {
        String(localized: .DeviceAccess.fonsosComeLater(count: computers.count))
    }
}

extension OwnProofAnswer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case state
        case sessionProven = "session_proven"
        case camelSessionProven = "sessionProven"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(String.self, forKey: .state)
        // `verbatimReplyOperations` keeps Callosum's `session_proven`; bytes a
        // caller already camelized spell it `sessionProven`. A present but
        // non-Boolean value throws, so an unreadable reply stays unknown.
        if container.contains(.sessionProven) {
            sessionProven = try container.decodeIfPresent(Bool.self, forKey: .sessionProven)
        } else {
            sessionProven = try container.decodeIfPresent(Bool.self, forKey: .camelSessionProven)
        }
    }
}

enum OwnProofReader {
    nonisolated static func decode(_ body: Data) throws -> OwnProofAnswer {
        try JSONDecoder().decode(OwnProofAnswer.self, from: body)
    }

    /// Reads `own_proof_read` once when the computer offers it, with `{}` as its
    /// parameters. An operation that isn't offered, a refusal, or a reply that
    /// doesn't decode all return nil ("unknown"): the call's own log row says
    /// whether a reply arrived, and an unreadable body also gets `.unreadable`.
    nonisolated static func read(client: any ManagementClient, log: ConnectionLog = .app) async -> OwnProofAnswer? {
        let method = FedOperation.ownProofRead.rawValue
        guard await client.offersCatalogOperation(method) else {
            if let live = client as? FedManagementClient { await live.logNotOffered(.ownProofRead) }
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let body: Data
        do {
            body = try await client.call(method: method, params: [:])
        } catch {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        do {
            return try decode(body)
        } catch {
            if let failure = error as? DecodingError {
                log.record(.unreadable(operation: method, failure: ConnectionLog.unreadableFailure(failure)))
            }
            return nil
        }
    }
}

/// One page visit's answer to `callosum.own_proof_read`. Read when the page
/// appears (including its return above a dismissed scanner) and when the app
/// comes back to the front with the page open — never as a poll. Only an answer
/// this phone understands is kept; anything else leaves `answer` nil.
@MainActor @Observable
final class OwnProofVisit: Hashable {
    let computerName: String
    private(set) var answer: OwnProofAnswer?

    private let client: (any ManagementClient)?
    private let log: ConnectionLog
    @ObservationIgnored private var visible: Set<ObjectIdentifier> = []
    @ObservationIgnored private var readsOwed = 0
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundTask: Task<Void, Never>?

    init(computerName: String, client: (any ManagementClient)?, log: ConnectionLog = .app,
         answer: OwnProofAnswer? = nil) {
        self.computerName = computerName
        self.client = client
        self.log = log
        self.answer = Self.known(answer)
    }

    deinit {
        readTask?.cancel()
        foregroundTask?.cancel()
    }

    nonisolated static func == (lhs: OwnProofVisit, rhs: OwnProofVisit) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    func appear(_ page: AnyObject) {
        let wasHidden = visible.isEmpty
        visible.insert(ObjectIdentifier(page))
        guard wasHidden else { return }
        requestRead()
        foregroundTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                guard !Task.isCancelled, let self else { return }
                self.requestRead()
            }
        }
    }

    func disappear(_ page: AnyObject) {
        visible.remove(ObjectIdentifier(page))
        guard visible.isEmpty else { return }
        readTask?.cancel()
        foregroundTask?.cancel()
        readTask = nil
        foregroundTask = nil
        readsOwed = 0
    }

    private static func known(_ answer: OwnProofAnswer?) -> OwnProofAnswer? {
        guard let answer, answer.reading != .unknown else { return nil }
        return answer
    }

    private func requestRead() {
        guard !visible.isEmpty, !Task.isCancelled, let client else { return }
        readsOwed += 1
        guard readTask == nil else { return }
        readTask = Task { [weak self] in
            while !Task.isCancelled, self?.takeRead() == true {
                guard let self else { return }
                let result = await OwnProofReader.read(client: client, log: log)
                guard !Task.isCancelled, !visible.isEmpty else { return }
                answer = Self.known(result)
            }
            if !Task.isCancelled { self?.readTask = nil }
        }
    }

    private func takeRead() -> Bool {
        guard readsOwed > 0 else { return false }
        readsOwed -= 1
        return true
    }
}
