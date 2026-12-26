import Foundation

/// How one Athena consult or spec campaign ran, as prefrontal's `work.graph`
/// serves it: one root (the run itself) and the steps it took, each naming
/// the steps it followed from. A run is not one transcript: it starts from
/// one step, fans out into parallel steps (readers, panel seats, slices,
/// masons) and gathers again.
///
/// Decoded strictly where prefrontal's contract fixes a field (a required field
/// that is missing or of the wrong type fails the read) and tolerantly
/// everywhere else: kinds, states and fields this build doesn't know are
/// kept or ignored, never refused.
struct WorkGraph: Equatable, Sendable {
    /// The consult or campaign id the graph was asked for (`ct_…`).
    let id: String
    /// `consult` or `campaign`; kept as served so a later kind still reads.
    let kind: String
    let title: String
    let state: WorkGraphState
    /// Opaque. Changes whenever any step, the title or the root state
    /// changes, including steps a truncated reply leaves out.
    let version: String
    /// In prefrontal's start order, with each id held once (see `deduplicated`).
    let nodes: [WorkGraphNode]
    /// Whether prefrontal left out steps past its 1000-step limit.
    let truncated: Bool
    /// How many steps the run has in all, when prefrontal says (only on a
    /// truncated reply).
    let total: Int?

    init(id: String, kind: String, title: String, state: WorkGraphState, version: String,
         nodes: [WorkGraphNode], truncated: Bool = false, total: Int? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.version = version
        self.nodes = Self.deduplicated(nodes)
        self.truncated = truncated
        self.total = total
    }

    /// Each id once, the later occurrence winning, in the order the kept
    /// occurrences appear. Prefrontal never repeats an id; if a reply ever did, the
    /// chart still needs one box per id, so the step prefrontal wrote last stands.
    static func deduplicated(_ nodes: [WorkGraphNode]) -> [WorkGraphNode] {
        var lastIndex: [String: Int] = [:]
        for (index, node) in nodes.enumerated() { lastIndex[node.id] = index }
        guard lastIndex.count != nodes.count else { return nodes }
        return nodes.enumerated().compactMap { index, node in
            lastIndex[node.id] == index ? node : nil
        }
    }
}

extension WorkGraph: Decodable {
    private enum Keys: String, CodingKey {
        case id, kind, title, state, version, nodes, truncated, total
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            kind: try c.decode(String.self, forKey: .kind),
            title: try c.decode(String.self, forKey: .title),
            state: WorkGraphState(raw: try c.decode(String.self, forKey: .state)),
            version: try c.decode(String.self, forKey: .version),
            nodes: try c.decode([WorkGraphNode].self, forKey: .nodes),
            truncated: try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false,
            total: try c.decodeIfPresent(Int.self, forKey: .total))
    }
}

/// The state of the run or of one step. New states keep their spelling as
/// `unknown`, never read as a state this build knows.
enum WorkGraphState: Equatable, Hashable, Sendable {
    case pending
    case running
    case paused
    /// A slice or verifier whose latest run finished and now waits for its
    /// owner to review and settle it.
    case delivered
    case done
    case failed
    case cancelled
    /// The step never ran because its run ended first.
    case skipped
    case unknown(String)

    init(raw: String) {
        switch raw {
        case "pending": self = .pending
        case "running": self = .running
        case "paused": self = .paused
        case "delivered": self = .delivered
        case "done": self = .done
        case "failed": self = .failed
        case "cancelled": self = .cancelled
        case "skipped": self = .skipped
        default: self = .unknown(raw)
        }
    }

    /// Whether the run may still change: only then is it worth reading again.
    /// A delivered step still changes when its owner settles it.
    var isLive: Bool { self == .pending || self == .running || self == .paused || self == .delivered }

    /// Whether something in it is executing now, so its clock runs to now.
    var isExecuting: Bool { self == .pending || self == .running }
}

/// A chart step and a Work card name the same registered chat.
typealias WorkGraphSessionRef = AgentWorkEntry.Session

/// The stored reason an attempt was replaced. Codes and causes are open sets;
/// log messages are deliberately not part of the graph's presentation model.
struct WorkGraphReplacement: Decodable, Equatable, Sendable {
    let code: String
    let cause: String?
}

/// One step of a run.
struct WorkGraphNode: Equatable, Identifiable, Sendable {
    /// Opaque and stable across polls.
    let id: String
    /// `classify`, `gather`, `seat`, `reader`, `synthesis`, `partition`,
    /// `round`, `mint`, `slice`, `execution`, … or a kind this build doesn't
    /// know, kept as served.
    let kind: String
    /// Human-readable, at most 59 characters. A retry of a step ends
    /// `· attempt N` and has the same parents as the step it retries.
    let label: String
    let state: WorkGraphState
    /// Absent means unknown or not yet; prefrontal never sends zero.
    let startedAtMs: Int64?
    let endedAtMs: Int64?
    let pausedAtMs: Int64?
    let pausedReason: String?
    let runState: WorkerRunState?
    let pausedTotalMs: Int64?
    /// `provider/model`, when stored.
    let model: String?
    /// The requested effort, such as `high`, when stored.
    let variant: String?
    /// Nil when the step ran in no model session, or prefrontal holds no
    /// registration for the one it ran in.
    let session: WorkGraphSessionRef?
    /// The steps this one followed from. On a truncated reply some may name
    /// steps the reply left out.
    let parents: [String]
    /// The round or slice containing this step, independent of dependency edges.
    let group: String?
    /// One short plain line, such as `2 of 2 seats` or `relaunched`.
    let detail: String?

    /// Present only on an attempt that was replaced by a later attempt.
    let replaced: WorkGraphReplacement?

    init(id: String, kind: String, label: String, state: WorkGraphState,
         startedAtMs: Int64? = nil, endedAtMs: Int64? = nil,
         pausedAtMs: Int64? = nil, pausedReason: String? = nil, model: String? = nil,
         variant: String? = nil, session: WorkGraphSessionRef? = nil, parents: [String] = [],
         detail: String? = nil, replaced: WorkGraphReplacement? = nil, group: String? = nil,
         runState: WorkerRunState? = nil, pausedTotalMs: Int64? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.state = state
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.pausedAtMs = pausedAtMs
        self.pausedReason = pausedReason
        self.runState = runState
        self.pausedTotalMs = pausedTotalMs
        self.model = model
        self.variant = variant
        self.session = session
        self.parents = parents
        self.group = group
        self.detail = detail
        self.replaced = replaced
    }
}

extension WorkGraphNode: Decodable {
    private enum Keys: String, CodingKey {
        case id, kind, label, state, startedAtMs, endedAtMs, model, variant, session, parents, detail, replaced, group
        case pausedAtMs, pausedReason, runState, pausedTotalMs
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            kind: try c.decode(String.self, forKey: .kind),
            label: try c.decode(String.self, forKey: .label),
            state: WorkGraphState(raw: try c.decode(String.self, forKey: .state)),
            startedAtMs: try c.decodeIfPresent(Int64.self, forKey: .startedAtMs),
            endedAtMs: try c.decodeIfPresent(Int64.self, forKey: .endedAtMs),
            pausedAtMs: try c.decodeIfPresent(Int64.self, forKey: .pausedAtMs),
            pausedReason: try c.decodeIfPresent(String.self, forKey: .pausedReason),
            model: try c.decodeIfPresent(String.self, forKey: .model),
            variant: try c.decodeIfPresent(String.self, forKey: .variant),
            // Prefrontal always sends the key, as null when there is no session; an
            // absent key reads the same rather than failing the whole graph.
            session: try c.decodeIfPresent(WorkGraphSessionRef.self, forKey: .session),
            parents: try c.decode([String].self, forKey: .parents),
            detail: try c.decodeIfPresent(String.self, forKey: .detail),
            replaced: try c.decodeIfPresent(WorkGraphReplacement.self, forKey: .replaced),
            group: try c.decodeIfPresent(String.self, forKey: .group),
            runState: try c.decodeIfPresent(WorkerRunState.self, forKey: .runState),
            pausedTotalMs: try c.decodeIfPresent(Int64.self, forKey: .pausedTotalMs))
    }
}

/// Why prefrontal would not serve a run's graph, for the codes its contract names.
/// Each reads as a plain sentence; none names a code or a kind of computer.
enum WorkGraphRefusal: String, Equatable, Sendable {
    /// Prefrontal serves the graph only to the paired phone's attested route.
    case operatorCarrierRequired = "operator_carrier_required"
    /// No consult or campaign has that id.
    case workNotFound = "work_not_found"
    /// The request was malformed: an empty id or a field prefrontal doesn't take.
    case invalidRequest = "invalid_request"

    init?(code: String?) {
        guard let code, let refusal = Self(rawValue: code) else { return nil }
        self = refusal
    }

    var sentence: String {
        sentence(computerName: nil)
    }

    func sentence(computerName: String?) -> String {
        switch self {
        case .operatorCarrierRequired:
            "\(computerName ?? "The computer") shows how this ran only to a phone it has paired with, and it didn't recognise this connection as one."
        case .workNotFound:
            "\(computerName ?? "The computer") has no record of this run any more."
        case .invalidRequest:
            "\(computerName ?? "The computer") couldn't understand the request for this run. Updating the app may help."
        }
    }
}

extension ManagementClient {
    /// Reads how one consult or campaign ran. Prefrontal takes exactly `{id}` and
    /// refuses any other field, so nothing else is sent (see
    /// `FedManagementClient.identityFreeOperations`). There is no watch:
    /// callers poll and compare `version`.
    func workGraph(id: String) async throws -> WorkGraph {
        let data = try await call(method: FedOperation.workGraph.rawValue, params: ["id": id])
        return try JSONDecoder().decode(WorkGraph.self, from: data)
    }
}
