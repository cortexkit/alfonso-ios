import Foundation

enum HiringPlaceList {
    struct Offer {
        let place: HiringPlace
        let computer: Int
    }

    private enum Key: Hashable {
        case project(String)
        case workspace(String)
        case new

        init(_ place: HiringPlace) {
            switch place.kind {
            case .project(let id, _): self = .project(id)
            case .workspace(let id, _): self = .workspace(id)
            case .new: self = .new
            }
        }
    }

    static func listed(_ offers: [Offer], holders: [String: Int], computerName: (Int) -> String) -> [Offer] {
        var order: [Key] = []
        var groups: [Key: [Offer]] = [:]
        for offer in offers {
            let key = Key(offer.place)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(offer)
        }
        return order.flatMap { key -> [(offer: Offer, sortName: String)] in
            guard let group = groups[key] else { return [] }
            // Who joins a head works where the head is. A computer that knows of no head can be one that hasn't heard of it.
            let led = group.filter { $0.place.head != nil }
            if !led.isEmpty {
                return led.first { offer in offer.place.head.map { holders[$0.id] } == offer.computer }.map { [($0, "")] } ?? []
            }
            let approved = group.filter(\.place.enabled)
            if approved.isEmpty { return group.first.map { [($0, "")] } ?? [] }
            return approved.map { ($0, approved.count > 1 ? computerName($0.computer) : "") }
        }.sorted { first, second in
            if first.offer.place.isWorkspace != second.offer.place.isWorkspace { return !first.offer.place.isWorkspace }
            return (first.offer.place.name, first.sortName, first.offer.computer)
                < (second.offer.place.name, second.sortName, second.offer.computer)
        }.map(\.offer)
    }

    struct Paired {
        let id: String?
        let name: String?
    }

    struct Locations {
        private let paired: [Paired]
        private let machineForPaired: [Int: String]
        private var facts: [Key: [String: String]] = [:]

        init(paired: [Paired], machineIDs: [String: String], replies: [Int: HiringWire.ProjectComputers]) {
            self.paired = paired
            var machineForPaired: [Int: String] = [:]
            var matches: [String: [Int]] = [:]
            for (index, computer) in paired.enumerated() {
                guard let id = computer.id, let machine = machineIDs[id], !machine.isEmpty else { continue }
                machineForPaired[index] = machine
                matches[machine, default: []].append(index)
            }
            self.machineForPaired = machineForPaired
            func record(_ computers: [HiringWire.ProjectComputers.Computer], at key: Key) {
                for computer in computers {
                    let machine = computer.machine
                    guard !machine.isEmpty, (matches[machine]?.count ?? 0) <= 1 else { continue }
                    if let existing = facts[key]?[machine], !existing.isEmpty { continue }
                    facts[key, default: [:]][machine] = computer.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
            }
            // Generation belongs to one registry. Use paired order for a stable
            // display name if two registries give different names for a machine.
            for index in replies.keys.sorted() {
                guard let reply = replies[index] else { continue }
                for project in reply.projects { record(project.computers, at: .project(project.projectId)) }
                for workspace in reply.workspaces { record(workspace.computers, at: .workspace(workspace.workspaceId)) }
            }
        }

        func name(of computer: Int, at place: HiringPlace) -> String {
            if let name = paired[computer].name { return name }
            if let machine = machineForPaired[computer], let name = facts[Key(place)]?[machine], !name.isEmpty { return name }
            return HiringWords.unnamedComputer
        }
    }
}
