import Foundation

/// Asks every computer where a new Fonso can work. What one has answered stands on the page at once, so a computer that is off keeps
/// nobody waiting.
@MainActor
final class HiringPlacesReading {
    enum Answer {
        case places([HiringPlace])
        /// The computer doesn't let this phone hire.
        case notOffered
        case none
    }

    private(set) var answers: [Int: Answer] = [:]
    /// On which computers each project is, from the computers that say so.
    private(set) var facts: [Int: HiringWire.ProjectComputers] = [:]
    let connections: [HiringConnection]
    private let onChange: (HiringPlacesReading) -> Void
    private var tasks: [Task<Void, Never>] = []

    /// `places` is nil when the computer didn't answer.
    init(connections: [HiringConnection], places: @escaping (HiringConnection) async -> [HiringPlace]?,
         onChange: @escaping (HiringPlacesReading) -> Void) {
        self.connections = connections
        self.onChange = onChange
        tasks = connections.enumerated().map { index, connection in
            Task { [weak self] in
                let answer: Answer = switch await connection.offersHiring() {
                case true?: await places(connection).map(Answer.places) ?? .none
                case false?: .notOffered
                case nil: .none
                }
                guard !Task.isCancelled else { return }
                self?.heard(answer, from: index)
                guard case .places = answer, let reply = await connection.projectComputers(), !Task.isCancelled else { return }
                self?.learned(reply, from: index)
            }
        }
    }

    deinit { tasks.forEach { $0.cancel() } }

    func stop() { tasks.forEach { $0.cancel() } }

    var offers: [HiringPlaceList.Offer] {
        connections.indices.flatMap { index -> [HiringPlaceList.Offer] in
            guard case let .places(places)? = answers[index] else { return [] }
            return places.map { .init(place: $0, computer: index) }
        }
    }

    /// Below the places: who is still being asked, and what is missing.
    func notes(name: (Int) -> String) -> [String] {
        let asking = connections.indices.filter { answers[$0] == nil }
        var notes = connections.indices.compactMap { index -> String? in
            switch answers[index] {
            case .none?: String(localized: .Hiring.hirePlacesSilent(computer: name(index)))
            case .notOffered?: String(localized: .Hiring.hirePlacesNotOffered(computer: name(index)))
            case .places?, nil: nil
            }
        }
        if !asking.isEmpty {
            let names = asking.map(name).formatted(.list(type: .and).locale(SentenceValues().locale))
            notes.insert(String(localized: .Hiring.hirePlacesAsking(computers: names)), at: 0)
        } else if notes.isEmpty, offers.isEmpty {
            notes = [String(localized: .Hiring.hirePlacesNone)]
        }
        return notes
    }

    private func heard(_ answer: Answer, from index: Int) {
        answers[index] = answer
        onChange(self)
    }

    private func learned(_ reply: HiringWire.ProjectComputers, from index: Int) {
        facts[index] = reply
        onChange(self)
    }
}
