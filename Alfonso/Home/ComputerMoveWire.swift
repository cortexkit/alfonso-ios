import Foundation
import SubcFed

/// Moving a Fonso to another of the person's computers: the five operations of Fonsos and Projects (module
/// `entorhinal`) that start, stop and read such a move. Its own recordings of them are in
/// `AlfonsoTests/Fixtures/agent-move-v1`.
///
/// The module refuses a request with members it doesn't know and tells which phone is asking from the connection. So the
/// requests go out without the identity fields this app adds to others (`FedManagementClient.identityFreeOperations`),
/// and the replies are read in the snake_case they are served in (`FedManagementClient.verbatimReplyOperations`).
enum ComputerMoveWire {
    static let moduleID = "entorhinal"
    static let operations: Set<String> = [
        FedOperation.agentMove.rawValue, FedOperation.agentMoveAbort.rawValue, FedOperation.agentMoveStatus.rawValue,
        FedOperation.agentMoves.rawValue, FedOperation.agentArchiveTargets.rawValue,
    ]
    static let moduleOverrides = Dictionary(uniqueKeysWithValues: operations.map { ($0, moduleID) })

    /// The computer answers a start or a stop only after the person has verified it's them, at the latest this long after
    /// the request arrived. Until then a start that got no answer can still begin.
    static let verificationLimit: TimeInterval = 270

    struct Started: Decodable, Equatable, Sendable {
        let cutId: String
        let step: String

        private enum CodingKeys: String, CodingKey { case cutId = "cut_id", step }
    }

    private struct Moves: Decodable {
        struct Entry: Decodable {
            let move: ComputerMoveRecord?
            init(from decoder: any Decoder) { move = try? ComputerMoveRecord(from: decoder) }
        }
        let moves: [Entry]
    }

    private struct Targets: Decodable {
        struct Entry: Decodable {
            let target: ComputerMoveTarget?
            init(from decoder: any Decoder) { target = try? ComputerMoveTarget(from: decoder) }
        }
        let targets: [Entry]
    }

    static func started(_ data: Data) throws -> Started { try read(Started.self, data) }
    static func record(_ data: Data) throws -> ComputerMoveRecord { try read(ComputerMoveRecord.self, data) }

    /// Each move is read on its own, so one this app can't read costs only that one.
    static func moves(_ data: Data) throws -> ComputerMoveList {
        let entries = try read(Moves.self, data).moves
        let moves = entries.compactMap(\.move)
        return ComputerMoveList(moves: moves, unreadable: entries.count - moves.count)
    }

    static func targets(_ data: Data) throws -> [ComputerMoveTarget] {
        try read(Targets.self, data).targets.compactMap(\.target)
    }

    private static func read<Reply: Decodable>(_ type: Reply.Type, _ data: Data) throws -> Reply {
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw ManagementCallError(message: "The computer's answer about the move could not be read.", malformedReply: true)
        }
    }
}

/// One move as one of its two computers holds it. Steps, holds, reasons and codes stay text: a word this app doesn't know
/// is kept as it came and never costs the rest of the record.
struct ComputerMoveRecord: Decodable, Equatable, Sendable {
    let cutId: String
    let agentId: String
    /// `source` on the computer the Fonso leaves, `receiver` on the one it comes to.
    let side: String
    /// The other computer's member id and name.
    let peer: String?
    let peerName: String?
    let step: String
    let status: String?
    let hold: Hold?
    let abortRequested: Bool
    let reason: String?
    let refusalDetail: Detail?
    /// The key the start was sent with. Always there on the source's record.
    let requestKey: String?
    let losses: [Loss]

    /// Why a step waits or holds, and the module that answered, when one did.
    struct Hold: Decodable, Equatable, Sendable {
        let code: String
        let moduleId: String?

        private enum CodingKeys: String, CodingKey { case code, moduleId = "module_id" }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            code = try fields.decode(String.self, forKey: .code)
            moduleId = (try? fields.decodeIfPresent(String.self, forKey: .moduleId)) ?? nil
        }
    }

    /// The members of `detail` that decide what a stopped move says.
    struct Detail: Decodable, Equatable, Sendable {
        let moduleId: String?
        let code: String?
        let state: String?
        /// The module's own reasons, as they stood in the detail of its refusal. Nil when it gave none, as older modules do.
        let causes: Trouble.Causes?

        private enum CodingKeys: String, CodingKey { case moduleId = "module_id", code, state, detail }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? {
                guard let value = (try? fields.decodeIfPresent(String.self, forKey: key)) ?? nil,
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return value
            }
            moduleId = text(.moduleId)
            code = text(.code)
            state = text(.state)
            causes = Trouble.Causes(detail: (try? fields.decodeIfPresent(FedJSONValue.self, forKey: .detail)) ?? nil, message: nil)
        }
    }

    /// What a module couldn't carry, as it reported it.
    struct Loss: Decodable, Equatable, Sendable {
        let participant: String
        let reason: String
        let count: UInt64
    }

    static let source = "source"
    static let abortStuck = "abort_stuck"
    static let heldAsFork = "held_as_fork"
    static let contractViolation = "contract_violation"
    static let optionalAbsent = "optional_participant_absent"

    /// Whether the move still runs, waits or holds on this computer.
    var isOpen: Bool { !["released", "aborted", "done", "taken_over"].contains(step) }

    /// The hold that stops the move until somebody acts, when it has one.
    var held: String? {
        status.flatMap { [Self.abortStuck, Self.heldAsFork, Self.contractViolation].contains($0) ? $0 : nil }
    }

    private struct Present: Decodable { init(from decoder: any Decoder) {} }

    private struct AnyLoss: Decodable {
        let loss: Loss?
        init(from decoder: any Decoder) { loss = try? Loss(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey {
        case cutId = "cut_id", agentId = "agent_id", side, peer, peerName = "peer_name", step, status, hold
        case abortRequested = "abort_requested", reason, detail, requestKey = "request_key", losses
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func optional<Value: Decodable>(_ type: Value.Type, _ key: CodingKeys) -> Value? {
            (try? fields.decodeIfPresent(type, forKey: key)) ?? nil
        }
        cutId = try fields.decode(String.self, forKey: .cutId)
        agentId = try fields.decode(String.self, forKey: .agentId)
        side = try fields.decode(String.self, forKey: .side)
        step = try fields.decode(String.self, forKey: .step)
        peer = optional(String.self, .peer)
        peerName = optional(String.self, .peerName)
        status = optional(String.self, .status)
        hold = optional(Hold.self, .hold)
        abortRequested = optional(Present.self, .abortRequested) != nil
        reason = optional(String.self, .reason)
        refusalDetail = optional(Detail.self, .detail)
        requestKey = optional(String.self, .requestKey)
        losses = (optional([AnyLoss].self, .losses) ?? []).compactMap(\.loss)
    }
}

/// The moves one computer holds, and how many of its rows this app couldn't read: the move looked for may be one of those.
struct ComputerMoveList: Equatable, Sendable {
    let moves: [ComputerMoveRecord]
    let unreadable: Int

    /// The open move that takes the Fonso away from the computer that answered.
    func leaving(_ agentID: String) -> ComputerMoveRecord? {
        moves.first { $0.agentId == agentID && $0.side == ComputerMoveRecord.source && $0.isOpen }
    }

    enum Search: Equatable { case found(ComputerMoveRecord), none, unclear }

    /// The one move that the start of the Fonso to the computer `target`, sent with `key`, began.
    func started(agentID: String, target: String, key: String) -> Search {
        let found = moves.filter {
            $0.side == ComputerMoveRecord.source && $0.agentId == agentID && $0.requestKey == key && $0.peer == target
        }
        if found.count == 1 { return .found(found[0]) }
        return found.isEmpty && unreadable == 0 ? .none : .unclear
    }
}

/// One computer of the person, and whether its modules can read the Fonso's data. That is advice: the move checks again.
struct ComputerMoveTarget: Decodable, Equatable, Sendable {
    /// The computer's member id, which the move names it by.
    let member: String
    let name: String?
    let canTake: Bool
    let reasons: [Reason]

    struct Reason: Decodable, Equatable, Sendable {
        let kind: String
        let module: String?

        private enum CodingKeys: CodingKey { case kind, module }

        init(from decoder: any Decoder) {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            kind = (try? fields?.decodeIfPresent(String.self, forKey: .kind)) ?? ""
            module = (try? fields?.decodeIfPresent(String.self, forKey: .module)) ?? nil
        }
    }

    private enum CodingKeys: String, CodingKey { case member = "box", name, canTake = "can_take", reasons }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        member = try fields.decode(String.self, forKey: .member)
        canTake = try fields.decode(Bool.self, forKey: .canTake)
        name = (try? fields.decodeIfPresent(String.self, forKey: .name)) ?? nil
        reasons = (try? fields.decodeIfPresent([Reason].self, forKey: .reasons)) ?? []
    }
}

/// The computer's refusal of a call about a move, or no answer (`code` is nil).
struct ComputerMoveFailure: Equatable, Sendable {
    var code: String?
    /// The members of the refusal's detail that are text.
    var detail: [String: String] = [:]
    /// The first thing that keeps the Fonso busy, for `agent_busy`.
    var busy: Busy?

    struct Busy: Equatable, Sendable {
        var participant: String?
        var reasonCode: String?
    }

    static let unanswered = Self()

    init(code: String? = nil, detail: [String: String] = [:], busy: Busy? = nil) {
        self.code = code
        self.detail = detail
        self.busy = busy
    }

    init(_ error: any Error) {
        let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
        code = cause.managementCode
        guard case let .object(members)? = cause.managementDetail else { return }
        func text(_ value: FedJSONValue?) -> String? {
            if case let .string(text)? = value { return text }
            return nil
        }
        for key in ["module_id", "module", "late_import", "peer_name", "project_name", "workspace_name"] { detail[key] = text(members[key]) }
        guard code == "agent_busy", case let .array(refs)? = members["refs"] else { return }
        busy = refs.lazy.compactMap { entry -> Busy? in
            guard case let .object(entry) = entry else { return nil }
            return Busy(participant: text(entry["participant"]), reasonCode: text(entry["reason_code"]))
        }.first
    }
}

extension ManagementClient {
    /// Whether the computer offers this phone everything a move needs. True as well while that can't be told
    /// (`isOperationAvailable`), so ask only a computer that is connected.
    func offersComputerMoves() async -> Bool {
        for operation in ComputerMoveWire.operations.sorted() {
            guard await isOperationAvailable(operation) else { return false }
        }
        return true
    }

    func computerMoveTargets(agentID: String) async throws -> [ComputerMoveTarget] {
        try ComputerMoveWire.targets(try await call(method: FedOperation.agentArchiveTargets.rawValue, params: ["agent_id": agentID]))
    }

    /// Starts the move, or returns the one that the same key already started. The computer answers after the person has
    /// verified it's them, which the transport's own limit for an answer (305 seconds) leaves time for.
    func startComputerMove(agentID: String, to member: String, key: String) async throws -> ManagementTrackedReply {
        try await callTracked(method: FedOperation.agentMove.rawValue,
                              params: ["agent_id": agentID, "to": member, "request_key": key])
    }

    /// Asks the computer the Fonso leaves to stop the move and undo its part.
    func stopComputerMove(cutID: String, key: String) async throws -> ComputerMoveRecord {
        try ComputerMoveWire.record(try await callTracked(method: FedOperation.agentMoveAbort.rawValue,
                                                          params: ["cut_id": cutID, "request_key": key]).body)
    }

    func computerMove(cutID: String) async throws -> ComputerMoveRecord {
        try ComputerMoveWire.record(try await call(method: FedOperation.agentMoveStatus.rawValue, params: ["cut_id": cutID]))
    }

    func computerMoves() async throws -> ComputerMoveList {
        try ComputerMoveWire.moves(try await call(method: FedOperation.agentMoves.rawValue, params: [:]))
    }
}
