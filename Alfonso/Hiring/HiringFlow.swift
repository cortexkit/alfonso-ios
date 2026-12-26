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
        case project(id: String, head: HiringPerson)
        case workspace(id: String, heads: [HiringPerson])
    }

    let kind: Kind
    let name: String
    let folders: [String]
    var enabled = true

    var isWorkspace: Bool {
        if case .workspace = kind { true } else { false }
    }
    var title: String {
        switch kind {
        case .project(_, let head): "Into \(name) · reports to \(head.name)"
        case .workspace: "A workspace head for the \(name) workspace"
        }
    }
    var subtitle: String { isWorkspace ? "On the \(name) workspace" : title }
    var folderNote: String {
        switch kind {
        case .project(_, let head): "The project’s folders. It changes code through workers, as \(head.name) does."
        case .workspace: "The workspace's folder. It can start and read this workspace's project heads and message anyone here. It starts no workers."
        }
    }

    func placement(reportsTo: String?) -> HiringWire.Placement {
        switch kind {
        case .project(let id, _): .init(projectID: id, hire: true)
        case .workspace(let id, _): .init(role: "workspace_head", workspaceID: id, reportsTo: reportsTo)
        }
    }

    static func assemble(fleet: HiringWire.Fleet?, inventory: HiringWire.Inventory?,
                         people: [String: HiringPerson], projectNames: [String: String]) -> [Self] {
        let members = fleet?.agents ?? []
        let projects = members.compactMap { member -> Self? in
            guard let project = member.project, member.supervisorAgentId == nil, member.seat == nil,
                  let person = people[member.agentId],
                  let name = inventory?.projects.first(where: { $0.projectId == project.id })?.name
                    ?? projectNames[project.id] else { return nil }
            return Self(kind: .project(id: project.id, head: person), name: name,
                        folders: project.roots ?? project.workingRoot.map { [$0] } ?? [])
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
        } catch {
            guard let code = error.managementCode else { return .lostReply }
            let detail: String? = if case .string(let text)? = error.managementDetail { text } else { nil }
            return .refused(code: code, detail: detail, recorded: false)
        }
    }
}

@MainActor
final class HiringProgress {
    enum State: Equatable {
        case pending, started, lostReply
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
            state = await send(request)
            running = false
            switch state {
            case .started: refreshFleet()
            case .failed(let reply):
                mayHaveHired = true
                if reply.agentId != nil { refreshFleet() }
            case .lostReply, .unknown: mayHaveHired = true
            case .pending, .refused, .abandoned: break
            }
            onChange?()
        }
    }
}
