import Foundation

/// One agent's filterable facts, as served on its fleet row.
struct FleetFilterRow: Equatable {
    var agentID: String
    var workspace: String?
    var project: String?
    var harness: String?
    var device: String?
    var labels: [String] = []
}

/// The funnel drawer's state: per-axis multi-selection over the fleet.
///
/// An EMPTY selection means "All" — the drawer's All chip is the absence of
/// any narrower choice, not a member of the set. That representation makes
/// the unfiltered state impossible to distinguish from a freshly cleared one,
/// which is exactly right: Clear All and never-filtered are the same promise.
struct FleetFilter: Equatable, Codable {
    var workspaces: Set<String> = []
    var projects: Set<String> = []
    var harnesses: Set<String> = []
    var devices: Set<String> = []
    var labels: Set<String> = []

    var isEmpty: Bool {
        workspaces.isEmpty && projects.isEmpty && harnesses.isEmpty
            && devices.isEmpty && labels.isEmpty
    }

    mutating func clear() { self = FleetFilter() }

    /// Axes combine with AND; values within one axis combine with OR. A row
    /// missing a fact matches only the axis's All state: an agent with no
    /// project is hidden by ANY project selection, because showing it under a
    /// project it does not belong to would be a fabricated membership.
    func matches(_ row: FleetFilterRow) -> Bool {
        func axis(_ selected: Set<String>, _ value: String?) -> Bool {
            guard !selected.isEmpty else { return true }
            guard let value else { return false }
            return selected.contains(value)
        }
        guard axis(workspaces, row.workspace),
              axis(projects, row.project),
              axis(harnesses, row.harness),
              axis(devices, row.device)
        else { return false }
        guard !labels.isEmpty else { return true }
        // Labels are 0..n per agent: any selected label present keeps the row.
        return !labels.isDisjoint(with: row.labels)
    }

    func apply(to rows: [FleetFilterRow]) -> [FleetFilterRow] {
        rows.filter(matches)
    }

    /// This filter without the values that no agent in `rows` carries. The
    /// drawer offers a chip only for a value some agent carries, so a kept
    /// value whose agents are gone, such as the projects of a computer that
    /// was removed, would narrow the dock with nothing on screen to undo it.
    func keepingValuesCarried(by rows: [FleetFilterRow]) -> FleetFilter {
        let choices = FleetFilterChoices.derive(from: rows)
        var kept = self
        for axis in FleetFilterAxis.allCases {
            axis.setSelected(axis.selected(in: self).intersection(axis.values(in: choices)), in: &kept)
        }
        return kept
    }
}

/// Keeps the dock's filter between launches, so the dock opens narrowed the
/// way the reader left it.
final class FleetFilterStore {
    private static let key = "home.dock-filter"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The kept filter, or no filter when none was kept or the kept one
    /// can't be read.
    func load() -> FleetFilter {
        guard let data = defaults.data(forKey: Self.key),
              let filter = try? JSONDecoder().decode(FleetFilter.self, from: data)
        else { return FleetFilter() }
        return filter
    }

    /// Keeps `filter`; an empty one is kept as nothing at all.
    func save(_ filter: FleetFilter) {
        guard !filter.isEmpty, let data = try? JSONEncoder().encode(filter) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}

/// What the funnel drawer draws: the choice set per axis, derived from the
/// fleet itself so the drawer never offers a value no agent carries.
struct FleetFilterChoices: Equatable {
    var workspaces: [String] = []
    var projects: [String] = []
    var harnesses: [String] = []
    var devices: [String] = []
    var labels: [String] = []

    /// Distinct values per axis in display order. Sorted case-insensitively
    /// rather than by fleet order so the chips do not reshuffle when the
    /// fleet re-arranges by attention.
    static func derive(from rows: [FleetFilterRow]) -> FleetFilterChoices {
        func distinct(_ values: [String]) -> [String] {
            Array(Set(values)).sorted { $0.lowercased() < $1.lowercased() }
        }
        return FleetFilterChoices(
            workspaces: distinct(rows.compactMap(\.workspace)),
            projects: distinct(rows.compactMap(\.project)),
            harnesses: distinct(rows.compactMap(\.harness)),
            devices: distinct(rows.compactMap(\.device)),
            labels: distinct(rows.flatMap(\.labels)))
    }
}

/// One of the facts the filter drawer narrows the fleet by, in the order the
/// drawer lists them. Projects come last: there is about one per agent, so
/// their list is by far the longest and would push the others out of sight.
enum FleetFilterAxis: CaseIterable, Hashable {
    case workspace, harness, label, device, project

    var title: String {
        switch self {
        case .workspace: String(localized: .Home.filterWorkspace)
        case .harness: String(localized: .Home.filterHarness)
        case .label: String(localized: .Home.filterLabel)
        case .device: String(localized: .Home.filterDevice)
        case .project: String(localized: .Home.filterProject)
        }
    }

    /// What VoiceOver reads for the button that takes back this axis's choices.
    var clearLabel: String {
        switch self {
        case .workspace: String(localized: .Home.filterClearWorkspace)
        case .harness: String(localized: .Home.filterClearHarness)
        case .label: String(localized: .Home.filterClearLabel)
        case .device: String(localized: .Home.filterClearDevice)
        case .project: String(localized: .Home.filterClearProject)
        }
    }

    /// A value as the person reads it. Harnesses come as codes, and one that this build doesn't know keeps its own.
    func name(of value: String) -> String {
        self == .harness ? HarnessMoveWords.Harness(rawValue: value)?.title ?? value : value
    }

    func values(in choices: FleetFilterChoices) -> [String] {
        switch self {
        case .workspace: choices.workspaces
        case .harness: choices.harnesses
        case .label: choices.labels
        case .device: choices.devices
        case .project: choices.projects
        }
    }

    func selected(in filter: FleetFilter) -> Set<String> {
        switch self {
        case .workspace: filter.workspaces
        case .harness: filter.harnesses
        case .label: filter.labels
        case .device: filter.devices
        case .project: filter.projects
        }
    }

    func setSelected(_ values: Set<String>, in filter: inout FleetFilter) {
        switch self {
        case .workspace: filter.workspaces = values
        case .harness: filter.harnesses = values
        case .label: filter.labels = values
        case .device: filter.devices = values
        case .project: filter.projects = values
        }
    }

    func carries(_ value: String, _ row: FleetFilterRow) -> Bool {
        switch self {
        case .workspace: row.workspace == value
        case .harness: row.harness == value
        case .label: row.labels.contains(value)
        case .device: row.device == value
        case .project: row.project == value
        }
    }
}

/// What the filter drawer draws, worked out from the fleet and the filter.
enum FilterDrawerPresentation {
    struct Chip: Equatable, Identifiable {
        var value: String
        /// The value as the person reads it.
        var name: String
        /// How many agents carry the value. Nil in a section where no value
        /// is shared, as with projects, which mostly have one agent each:
        /// there a count would only repeat "1".
        var count: Int?
        var isSelected: Bool
        var id: String { value }
    }

    struct Section: Equatable, Identifiable {
        var axis: FleetFilterAxis
        var chips: [Chip]
        /// How many values the folded section leaves out; 0 when it shows
        /// them all.
        var hiddenCount: Int
        var selectedCount: Int
        var id: FleetFilterAxis { axis }
    }

    /// How many values a folded section shows.
    static let foldedLimit = 12
    /// A section folds only when folding hides at least this many values:
    /// "Show all" that reveals one or two more is a tap for nothing.
    static let minimumHidden = 4

    /// The drawer's sections, one per filter axis. An axis no agent has a
    /// value for gets no section: a section with nothing to choose reads as
    /// broken. A section with many values shows its first ones and any chosen
    /// ones until `unfolded` includes its axis.
    static func sections(
        filter: FleetFilter, rows: [FleetFilterRow], unfolded: Set<FleetFilterAxis>
    ) -> [Section] {
        let choices = FleetFilterChoices.derive(from: rows)
        return FleetFilterAxis.allCases.compactMap { axis in
            let values = axis.values(in: choices)
            guard !values.isEmpty else { return nil }
            let selected = axis.selected(in: filter)
            let counts = values.map { value in rows.filter { axis.carries(value, $0) }.count }
            let shared = counts.contains { $0 > 1 }
            let folds = !unfolded.contains(axis) && values.count - foldedLimit >= minimumHidden
            var chips: [Chip] = []
            for (index, value) in values.enumerated() {
                let isSelected = selected.contains(value)
                // A chosen value always shows, so a folded section never
                // hides why the dock is narrowed.
                guard !folds || index < foldedLimit || isSelected else { continue }
                chips.append(Chip(value: value, name: axis.name(of: value), count: shared ? counts[index] : nil, isSelected: isSelected))
            }
            return Section(
                axis: axis, chips: chips, hiddenCount: values.count - chips.count,
                selectedCount: selected.intersection(values).count)
        }
    }

    /// What VoiceOver reads for a chip: its name, and how many agents have
    /// it where the chip shows a count.
    static func spokenLabel(_ chip: Chip) -> String {
        guard let count = chip.count else { return chip.name }
        return String(localized: .Home.filterChipSpoken(name: chip.name, count: count))
    }

    /// The line above the faces of the agents the filter keeps: how many it
    /// keeps out of all of them, or the total when nothing is filtered.
    static func summary(filter: FleetFilter, rows: [FleetFilterRow]) -> String {
        let total = rows.count
        guard !filter.isEmpty else { return String(localized: .Home.filterAll(total: total)) }
        let shown = filter.apply(to: rows).count
        if shown == 0 { return String(localized: .Home.filterNone) }
        return String(localized: .Home.filterSome(shown: shown, total: total))
    }
}
