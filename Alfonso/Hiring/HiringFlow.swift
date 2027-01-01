import UIKit
import SubcFed

typealias OpenHiringForm = @MainActor (HiringRoute, UIViewController) -> Void

enum HiringRoute {
    case project(projectID: String, computerID: String)
    case workspace(workspaceID: String, computerID: String, reportsTo: String?)
    case proposal(HiringProposalPrefill, computerID: String)

    var computerID: String {
        switch self {
        case .project(_, let id), .workspace(_, let id, _), .proposal(_, let id): id
        }
    }

    var isProposal: Bool {
        if case .proposal = self { true } else { false }
    }
}

struct HiringProposalPrefill {
    let askID: String
    let decision: HireDecision
}

struct HiringPerson: Sendable {
    let id: String
    let name: String
    var image: UIImage? = nil
}

struct HiringPlace: Sendable {
    enum Kind: Sendable {
        /// Without a head, the new Fonso becomes it.
        case project(id: String, head: HiringPerson?)
        case workspace(id: String, heads: [HiringPerson])
        case new
    }

    let kind: Kind
    let name: String
    let folders: [String]
    /// Whether its folder is approved on that computer, which a hire needs.
    var enabled = true
    /// The workspace a project belongs to.
    var workspaceID: String? = nil

    var isWorkspace: Bool {
        if case .workspace = kind { true } else { false }
    }
    var head: HiringPerson? {
        if case .project(_, let head) = kind { head } else { nil }
    }
    /// The Fonsos that lead it.
    var heads: [HiringPerson] {
        switch kind {
        case .project(_, let head): head.map { [$0] } ?? []
        case .workspace(_, let heads): heads
        case .new: []
        }
    }
    /// A project's first Fonso can do without words about what it's in charge of: it has the whole project.
    var needsPurpose: Bool { head != nil }

    func placement(reportsTo: String?) -> HiringWire.Placement {
        switch kind {
        case .project(let id, let head): .init(projectID: id, hire: head == nil ? nil : true)
        case .workspace(let id, _): .init(role: "workspace_head", workspaceID: id, reportsTo: reportsTo)
        case .new: .init()
        }
    }

    static func assemble(fleet: HiringWire.Fleet?, inventory: HiringWire.Inventory?,
                         people: [String: HiringPerson], projectNames: [String: String]) -> [Self] {
        let members = fleet?.agents ?? []
        let heads = members.filter { $0.project != nil && $0.supervisorAgentId == nil && $0.seat == nil }
        var projects = heads.compactMap { member -> Self? in
            guard let project = member.project, let person = people[member.agentId] else { return nil }
            let listed = inventory?.projects.first { $0.projectId == project.id }
            guard let name = listed?.name ?? projectNames[project.id] else { return nil }
            return Self(kind: .project(id: project.id, head: person), name: name,
                        folders: project.roots ?? project.workingRoot.map { [$0] } ?? [],
                        workspaceID: listed?.workspaceId ?? member.workspace?.id)
        }
        let led = Set(heads.compactMap(\.project?.id))
        projects += (inventory?.projects ?? []).compactMap { project in
            // One that has no folder on this computer, though it isn't one without folders, is another computer's.
            guard !led.contains(project.projectId), let name = project.name, project.rootless == true || !project.folders.isEmpty else { return nil }
            return Self(kind: .project(id: project.projectId, head: nil), name: name, folders: project.folders,
                        enabled: project.isApproved, workspaceID: project.workspaceId)
        }
        let workspaces = (inventory?.workspaces ?? []).compactMap { workspace -> Self? in
            let workspaceHeads = members.filter { $0.seat == "workspace_head" && $0.workspace?.id == workspace.workspaceId }
            guard let name = workspace.name ?? workspaceHeads.compactMap({ $0.workspace?.name }).first else { return nil }
            let heads = workspaceHeads.compactMap { people[$0.agentId] }.sorted { $0.name < $1.name }
            return Self(kind: .workspace(id: workspace.workspaceId, heads: heads), name: name,
                        folders: workspace.root.map { [$0] } ?? [], enabled: workspace.usable)
        }
        return projects.sorted { $0.name < $1.name } + workspaces.sorted { $0.name < $1.name }
    }
}

struct HiringConnection: Sendable {
    let client: any ManagementClient

    func offers(_ operation: FedOperation = .agentHire) async -> Bool {
        if let live = client as? FedManagementClient { return await live.offersProfileOperation(operation.rawValue) }
        return await client.isOperationAvailable(operation.rawValue)
    }

    /// Whether this phone can hire there. Nil when the computer didn't answer.
    func offersHiring() async -> Bool? {
        if client is FedManagementClient { return await client.listsOperation(FedOperation.agentHire.rawValue) }
        return await offers()
    }

    func fleet() async -> HiringWire.Fleet? { await read(.fleetStatus) }
    func inventory() async -> HiringWire.Inventory? { await read(.userScopeInventory) }

    func projectComputers() async -> HiringWire.ProjectComputers? {
        guard await offers(.projectComputers) else { return nil }
        return await read(.projectComputers)
    }

    func personas() async -> [HiringWire.Personas.Choice] {
        guard await offers(.agentPersonaChoices) else { return [] }
        let reply: HiringWire.Personas? = await read(.agentPersonaChoices)
        return reply?.ordered ?? []
    }

    private func read<Value: Decodable>(_ operation: FedOperation) async -> Value? {
        guard let data = try? await client.call(method: operation.rawValue, params: [:]) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func hire(_ request: HiringWire.Request) async -> HiringProgress.State {
        do {
            let data = try await client.call(method: FedOperation.agentHire.rawValue, params: request.params())
            return HiringProgress.State(reply: try JSONDecoder().decode(HiringWire.Reply.self, from: data))
        } catch { return .init(CallEnd(error)) }
    }

    func register(_ request: HiringWire.Register, while gate: HiringRegistration.Gate) async -> HiringWire.Register.End {
        do { return request.end(try await change(.projectRegister, params: request.params, gate: gate)) }
        catch { return request.end(CallEnd(error)) }
    }

    func hire(_ request: HiringWire.Request, while gate: HiringRegistration.Gate) async -> HiringProgress.State {
        do {
            let body = try await change(.agentHire, params: request.params(), gate: gate)
            return HiringProgress.State(reply: try JSONDecoder().decode(HiringWire.Reply.self, from: body))
        } catch { return .init(CallEnd(error)) }
    }

    private func change(_ operation: FedOperation, params: [String: any Sendable], gate: HiringRegistration.Gate) async throws -> Data {
        if let live = client as? FedManagementClient {
            return try await live.callHiringMutation(operation, params: params) { gate.isOpen }
        }
        guard gate.isOpen else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        return try await client.call(method: operation.rawValue, params: params)
    }
}

@MainActor
final class HiringProgress {
    enum State: Equatable {
        case pending, started, lostReply
        /// It surely never left the phone.
        case notSent
        case failed(HiringWire.Reply)
        /// `recorded` means that the computer answered with the refusal, which it
        /// may keep under the request's key.
        case refused(code: String?, detail: String?, recorded: Bool)
        case abandoned(code: String?)
        case unknown(HiringWire.Reply)

        init(reply: HiringWire.Reply) {
            switch reply.state {
            case "started": self = .started
            case "failed": self = .failed(reply)
            case "refused": self = .refused(code: reply.code, detail: reply.detailText, recorded: true)
            case "abandoned": self = .abandoned(code: reply.code)
            default: self = .unknown(reply)
            }
        }

        /// A call that brought no answer of the hire itself.
        init(_ end: CallEnd) {
            switch end {
            case .refused(let code, let detail, _):
                let sentence: String? = if case .string(let text)? = detail { text } else { nil }
                self = .refused(code: code, detail: sentence, recorded: false)
            case .didNotRun(.notOffered): self = .refused(code: "caller_not_admitted", detail: nil, recorded: false)
            case .didNotRun: self = .notSent
            case .unknown, .leftOut, .answered: self = .lostReply
            }
        }
    }

    private let send: @MainActor (HiringWire.Request) async -> State
    private let refreshFleet: @MainActor () -> Void
    let request: HiringWire.Request
    private(set) var state: State = .pending
    private var running = false
    /// An attempt under this key ended without a clear no, so a Fonso may exist.
    private var mayHaveHired = false
    var onChange: (() -> Void)?

    init(request: HiringWire.Request, send: @escaping @MainActor (HiringWire.Request) async -> State,
         refreshFleet: @escaping @MainActor () -> Void) {
        self.request = request
        self.send = send
        self.refreshFleet = refreshFleet
    }

    /// The computer repeats a refusal for as long as it gets the same key, even
    /// after its cause is gone. Pressing Hire again then needs a new key, unless
    /// an earlier attempt under this one may have hired.
    var needsNewKey: Bool {
        guard case .refused(_, _, recorded: true) = state else { return false }
        return !mayHaveHired
    }

    func attempt() {
        guard !running else { return }
        running = true
        state = .pending
        onChange?()
        // The task keeps the attempt alive even if its sheet is closed. Every
        // retry uses the original body and key, not the current form fields.
        Task {
            let end = await send(request)
            // An earlier try may have hired, and nothing of this one says otherwise.
            state = end == .notSent && mayHaveHired ? .lostReply : end
            running = false
            switch state {
            case .started: refreshFleet()
            case .failed(let reply):
                mayHaveHired = true
                if reply.agentId != nil { refreshFleet() }
            case .lostReply, .unknown: mayHaveHired = true
            case .pending, .notSent, .refused, .abandoned: break
            }
            onChange?()
        }
    }
}
