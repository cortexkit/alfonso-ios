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

    func seats(for spot: Spot?) -> [HiringPlaceList.Offer] {
        switch spot {
        case .project(let id): project(id)?.seats ?? []
        case .head(let id): workspace(id)?.seats ?? []
        case nil: []
        }
    }
}
