import Foundation
import SubcFed

struct HarnessMoveSummary: Codable, Equatable, Sendable {
    let switchId: String
    let state: String
    let to: Destination

    struct Destination: Codable, Equatable, Sendable {
        let harness: String
    }
}

struct HarnessMoveTarget: Codable, Equatable, Sendable {
    let harness: String
    let model: Model

    struct Model: Codable, Equatable, Sendable {
        let provider: String
        let model: String
        let variant: String?

        var params: [String: any Sendable] {
            var result: [String: any Sendable] = ["provider": provider, "model": model]
            if let variant { result["variant"] = variant }
            return result
        }
    }
}

struct HarnessMoveRecord: Decodable, Equatable, Sendable {
    let switchId: String
    let agentId: String
    let from: HarnessMoveTarget
    let to: HarnessMoveTarget
    let state: String
    let step: String
    let steps: [Step]
    let cancellable: Bool
    let stopped: Stop?
    let startedAtMs: Int64
    let endedAtMs: Int64?

    var isOpen: Bool { state != "done" && state != "aborted" }

    struct Step: Decodable, Equatable, Sendable {
        let name: String
        let state: String
        let untilMs: Int64?
        let progress: Progress?
        let blockerCode: String?

        private enum CodingKeys: String, CodingKey { case name, state, untilMs, progress, blocker }
        private struct Blocker: Decodable { let code: String }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            state = try fields.decode(String.self, forKey: .state)
            untilMs = try fields.decodeIfPresent(Int64.self, forKey: .untilMs)
            progress = try fields.decodeIfPresent(Progress.self, forKey: .progress)
            if name == "hold", state == "waiting" {
                // An unreadable blocker leaves the move and its progress readable.
                blockerCode = (try? fields.decode(Blocker.self, forKey: .blocker))?.code
            } else {
                blockerCode = nil
            }
        }
    }

    struct Stop: Decodable, Equatable, Sendable {
        let code: String
        /// The module that refused or didn't answer the step.
        let module: String?
        /// Why the move stopped. Nil from an older computer.
        let causes: Trouble.Causes?

        private enum CodingKeys: String, CodingKey { case code, detail }
        private struct Detail: Decodable { let module: String? }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            code = try fields.decode(String.self, forKey: .code)
            // A detail this version can't read leaves the move readable.
            module = (try? fields.decode(Detail.self, forKey: .detail))?.module
            causes = Trouble.Causes(detail: try? FedJSONValue(from: decoder), message: nil)
        }
    }

    struct Progress: Decodable, Equatable, Sendable {
        let state: String?
        let on: String?
        let untilMs: Int64?
        let wrapup: WrapUp?
        /// Messages prepared so far and in all, for the step that prepares the older ones.
        let done: Int?
        let total: Int?

        private enum CodingKeys: String, CodingKey {
            case state, on, untilMs = "until_ms", wrapup, done, total
        }

        struct WrapUp: Decodable, Equatable, Sendable {
            let doneMessages: Int?
            let totalMessages: Int?

            private enum CodingKeys: String, CodingKey {
                case doneMessages = "done_messages", totalMessages = "total_messages"
            }
        }
    }
}

enum HarnessMoveWire {
    struct Started: Decodable, Sendable {
        let switchId: String
    }

    private struct Status: Decodable {
        let move: HarnessMoveRecord?
        private enum CodingKeys: String, CodingKey { case move = "switch" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            move = try fields.decode(HarnessMoveRecord?.self, forKey: .move)
        }
    }

    static func status(_ data: Data) throws -> HarnessMoveRecord? {
        try JSONDecoder().decode(Status.self, from: data).move
    }

    static func watchRequest(agentID: String) -> (method: String, params: [String: any Sendable]) {
        (FedOperation.agentSwitchStatusWatch.rawValue, ["agentId": agentID])
    }

    private struct Options: Decodable {
        let targets: [HarnessMoveOption]
    }

    static func options(_ data: Data) throws -> [HarnessMoveOption] {
        try JSONDecoder().decode(Options.self, from: data).targets
    }
}

/// One harness a Fonso could move to, as `agent.switch_targets` lists it.
/// The harness, its runner module and the refusal code stay plain strings, so
/// a harness or refusal this build doesn't know still lists under the title
/// the computer sends.
struct HarnessMoveOption: Decodable, Equatable, Sendable {
    let harness: String
    let runnerModule: String
    let title: String
    let offered: Bool
    /// The code `agent.switch_harness` would refuse this harness with; nil
    /// when the move is offered. The harness the Fonso runs on answers
    /// `same_harness`.
    let reason: String?
    /// For `move_unavailable`: the modules the refusal's `detail.missing`
    /// names, each once, in the computer's order. Empty when none are known.
    let missingModules: [String]
    /// The older messages stay where they were written and only the messages in
    /// use move. Without this the whole chat is copied.
    let keepsOlderMessages: Bool
    /// What the person must know before the move starts.
    let notice: String?

    private enum CodingKeys: String, CodingKey { case harness, runnerModule, title, offered, reason, detail, history, notice }
    private struct Detail: Decodable {
        struct Missing: Decodable { let module: String? }
        let missing: [Missing]?
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        harness = try container.decode(String.self, forKey: .harness)
        runnerModule = try container.decode(String.self, forKey: .runnerModule)
        title = try container.decode(String.self, forKey: .title)
        notice = try? container.decode(String.self, forKey: .notice)
        // A notice this build can't show must not become a move without one.
        let hasNotice = container.contains(.notice) && (try? container.decodeNil(forKey: .notice)) != true
        offered = try container.decode(Bool.self, forKey: .offered) && (notice != nil || !hasNotice)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        // The detail only adds words to a refusal, so an unreadable one leaves
        // the row readable without them.
        let modules = ((try? container.decodeIfPresent(Detail.self, forKey: .detail))?.missing ?? []).compactMap(\.module)
        var seen = Set<String>()
        missingModules = modules.filter { seen.insert($0).inserted }
        keepsOlderMessages = (try? container.decode(String.self, forKey: .history)) == "sealed"
    }
}

extension ManagementClient {
    /// `noticeShown` says that the person saw exactly the `notice` the computer listed for this harness. Without it
    /// the computer refuses a move that has one.
    func startHarnessMove(agentID: String, to target: HarnessMoveTarget, noticeShown: Bool) async throws -> HarnessMoveWire.Started {
        var params: [String: any Sendable] = ["agentId": agentID, "harness": target.harness, "model": target.model.params]
        if noticeShown { params["noticeShown"] = true }
        let data = try await call(method: FedOperation.agentSwitchHarness.rawValue, params: params)
        return try JSONDecoder().decode(HarnessMoveWire.Started.self, from: data)
    }

    func cancelHarnessMove(switchID: String) async throws -> HarnessMoveRecord? {
        let data = try await call(method: FedOperation.agentSwitchHarnessCancel.rawValue, params: ["switchId": switchID])
        return try HarnessMoveWire.status(data)
    }

    func harnessMoveStatus(agentID: String) async throws -> HarnessMoveRecord? {
        let data = try await call(method: FedOperation.agentSwitchStatus.rawValue, params: ["agentId": agentID])
        return try HarnessMoveWire.status(data)
    }

    /// Every harness the computer knows, in its order. A failed read throws
    /// for the whole list; the computer never fails one entry alone.
    func harnessMoveOptions(agentID: String) async throws -> [HarnessMoveOption] {
        let data = try await call(method: FedOperation.agentSwitchTargets.rawValue, params: ["agentId": agentID])
        return try HarnessMoveWire.options(data)
    }
}
