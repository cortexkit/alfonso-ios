import Foundation

/// Where a new Fonso can work, joined from what the computers have answered so far.
struct HiringChoices {
    /// One place on each computer that can take it, never none.
    struct Project: Identifiable {
        let id: String
        let name: String
        let workspaceID: String?
        let seats: [HiringPlaceList.Offer]

        var head: HiringPerson? { seats.first?.place.head }
        var isUsable: Bool { seats.contains(where: \.place.enabled) }
    }

    struct Workspace: Identifiable {
        let id: String
        let name: String
        let projects: Int
        /// Its Fonsos' names, or its projects' if it has none yet.
        let knownBy: [String]
        /// Where a head of it can work.
        let seats: [HiringPlaceList.Offer]

        var takesHead: Bool { seats.contains(where: \.place.enabled) }
    }

    /// What the person has picked.
    enum Spot: Equatable {
        case project(String)
        case head(workspace: String)
        case new(NewProject)
    }

    enum NewProject: Equatable {
        case named(String)
        case likeTheFonso

        func name(fonso: String) -> String {
            switch self {
            case .named(let name): name
            case .likeTheFonso: fonso
            }
        }
    }

    enum WorkspacePick: Hashable {
        case there(String)
        case named(String)
        case unassigned

        var id: String? {
            if case .there(let id) = self { id } else { nil }
        }
    }

    private(set) var projects: [Project] = []
    private(set) var workspaces: [Workspace] = []

    init(_ offers: [HiringPlaceList.Offer] = [], holders: [String: Int] = [:], computerName: (Int) -> String = { _ in "" }) {
        var projectSeats: [(id: String, seats: [HiringPlaceList.Offer])] = [], workspaceSeats = projectSeats
        func add(_ offer: HiringPlaceList.Offer, _ id: String, to list: inout [(id: String, seats: [HiringPlaceList.Offer])]) {
            if let index = list.firstIndex(where: { $0.id == id }) { list[index].seats.append(offer) } else { list.append((id, [offer])) }
        }
        for offer in HiringPlaceList.listed(offers, holders: holders, computerName: computerName) {
            switch offer.place.kind {
            case .project(let id, _): add(offer, id, to: &projectSeats)
            case .workspace(let id, _): add(offer, id, to: &workspaceSeats)
            case .new: break
            }
        }
        projects = projectSeats.compactMap { entry in
            entry.seats.first.map { Project(id: entry.id, name: $0.place.name, workspaceID: $0.place.workspaceID, seats: entry.seats) }
        }.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
        workspaces = workspaceSeats.compactMap { entry in
            entry.seats.first.map { offer in
                let own = projects.filter { $0.workspaceID == entry.id }
                let fonsos = (offer.place.heads + own.compactMap(\.head)).map(\.name)
                return Workspace(id: entry.id, name: offer.place.name, projects: own.count, knownBy: fonsos.isEmpty ? own.map(\.name) : fonsos,
                                 seats: entry.seats)
            }
        }.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    func project(_ id: String) -> Project? { projects.first { $0.id == id } }
    func workspace(_ id: String?) -> Workspace? { workspaces.first { $0.id == id } }

    func initialWorkspace(keeping picked: WorkspacePick?, isReading: Bool) -> WorkspacePick? {
        if let picked { return picked }
        guard !isReading, workspaces.count == 1, let workspace = workspaces.first else { return nil }
        return .there(workspace.id)
    }

    /// Keep a newly registered place visible until the computer lists it.
    mutating func record(_ place: HiringPlaceList.Offer) {
        switch place.place.kind {
        case .project(let id, _):
            guard project(id) == nil else { return }
            projects.append(.init(id: id, name: place.place.name, workspaceID: place.place.workspaceID, seats: [place]))
            projects.sort { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
        case .workspace(let id, _):
            guard workspace(id) == nil else { return }
            let own = projects.filter { $0.workspaceID == id }
            workspaces.append(.init(id: id, name: place.place.name, projects: own.count, knownBy: own.map(\.name), seats: [place]))
            workspaces.sort { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
        case .new: break
        }
    }

    func seats(for spot: Spot?) -> [HiringPlaceList.Offer] {
        switch spot {
        case .project(let id): project(id)?.seats ?? []
        case .head(let id): workspace(id)?.seats ?? []
        case .new, nil: []
        }
    }
}
