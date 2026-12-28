import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Fleet filter")
struct FleetFilterTests {

    private let rows = [
        FleetFilterRow(
            agentID: "a", workspace: "cortexkit", project: "alfonso-ios",
            harness: "opencode", device: "mac", labels: ["Work"]),
        FleetFilterRow(
            agentID: "b", workspace: "cortexkit", project: "prefrontal",
            harness: "broca", device: "vps", labels: ["Work", "Infra"]),
        FleetFilterRow(
            agentID: "c", workspace: nil, project: nil,
            harness: "opencode", device: "mac", labels: []),
    ]

    @Test func emptyFilterMatchesEveryone() {
        #expect(FleetFilter().apply(to: rows).map(\.agentID) == ["a", "b", "c"])
    }

    @Test func axesCombineWithAndValuesWithOr() {
        var filter = FleetFilter()
        filter.harnesses = ["opencode"]
        #expect(filter.apply(to: rows).map(\.agentID) == ["a", "c"])
        filter.devices = ["vps", "mac"]
        #expect(filter.apply(to: rows).map(\.agentID) == ["a", "c"])
        filter.projects = ["alfonso-ios"]
        #expect(filter.apply(to: rows).map(\.agentID) == ["a"])
    }

    @Test func aMissingFactIsHiddenByAnySelectionOnItsAxis() {
        var filter = FleetFilter()
        filter.projects = ["alfonso-ios", "prefrontal"]
        // Agent c has no project: any project selection hides it rather than
        // fabricating a membership.
        #expect(filter.apply(to: rows).map(\.agentID) == ["a", "b"])
    }

    @Test func labelSelectionKeepsRowsCarryingAnySelectedLabel() {
        var filter = FleetFilter()
        filter.labels = ["Infra", "Travel"]
        #expect(filter.apply(to: rows).map(\.agentID) == ["b"])
    }

    @Test func clearRestoresTheNeverFilteredState() {
        var filter = FleetFilter()
        filter.workspaces = ["cortexkit"]
        filter.labels = ["Work"]
        filter.clear()
        #expect(filter == FleetFilter())
        #expect(filter.isEmpty)
    }

    @Test func choicesDeriveDistinctSortedValuesAndNeverInventThem() {
        let choices = FleetFilterChoices.derive(from: rows)
        #expect(choices.workspaces == ["cortexkit"])
        #expect(choices.projects == ["alfonso-ios", "prefrontal"])
        #expect(choices.harnesses == ["broca", "opencode"])
        #expect(choices.devices == ["mac", "vps"])
        #expect(choices.labels == ["Infra", "Work"])
    }
}

/// The filter drawer's sections, chips and summary line, worked out without a
/// screen.
@Suite("Filter drawer")
@MainActor
struct FilterDrawerPresentationTests {
    /// A fleet like the real one: one project per agent, most on one harness,
    /// and no agent naming its device.
    private static func fleet(projects: Int) -> [FleetFilterRow] {
        (0..<projects).map { index in
            FleetFilterRow(
                agentID: "agent-\(index)", workspace: index < 3 ? "oh-my-pi" : "cortexkit",
                project: String(format: "project-%02d", index),
                harness: index.isMultiple(of: 5) ? "pi" : "opencode", device: nil)
        }
    }

    /// A fact no agent carries gets no section: one with nothing to choose
    /// would read as broken.
    @Test func aFactNoAgentCarriesHasNoSection() {
        let sections = FilterDrawerPresentation.sections(
            filter: FleetFilter(), rows: Self.fleet(projects: 6), unfolded: [])
        #expect(sections.map(\.axis) == [.workspace, .harness, .project])
    }

    /// Everywhere else the app says "Model Runner" and "OpenCode 2", so the filter does, too. It still narrows by the code.
    @Test func harnessesHaveTheNamesThatPeopleRead() throws {
        let rows = ["broca", "claude-code", "opencode2", "somebody-elses"].enumerated().map { index, harness in
            FleetFilterRow(agentID: "\(index)", workspace: nil, project: nil, harness: harness, device: nil, labels: [])
        }
        let harness = try #require(FilterDrawerPresentation.sections(filter: FleetFilter(), rows: rows, unfolded: []).first)
        #expect(harness.chips.map(\.name) == ["Model Runner", "Claude Code", "OpenCode 2", "somebody-elses"])
        #expect(harness.chips.map(\.value) == ["broca", "claude-code", "opencode2", "somebody-elses"])
        #expect(FilterDrawerPresentation.spokenLabel(harness.chips[0]) == "Model Runner")
    }

    /// Counts show where a value is shared, and not on projects, where each
    /// would read "1".
    @Test func countsShowOnlyWhereAValueIsShared() throws {
        let sections = FilterDrawerPresentation.sections(
            filter: FleetFilter(), rows: Self.fleet(projects: 10), unfolded: [])
        let harness = try #require(sections.first { $0.axis == .harness })
        #expect(harness.chips.map(\.count) == [8, 2])
        let project = try #require(sections.first { $0.axis == .project })
        #expect(project.chips.allSatisfy { $0.count == nil })
    }

    /// A long section shows its first values until unfolded, and always
    /// shows a chosen value, even one past the fold.
    @Test func aLongSectionFoldsButNeverHidesAChosenValue() throws {
        let rows = Self.fleet(projects: 40)
        var filter = FleetFilter()
        filter.projects = ["project-30"]

        let folded = try #require(FilterDrawerPresentation.sections(
            filter: filter, rows: rows, unfolded: []).first { $0.axis == .project })
        #expect(folded.chips.count == FilterDrawerPresentation.foldedLimit + 1)
        #expect(folded.chips.last?.value == "project-30")
        #expect(folded.chips.last?.isSelected == true)
        #expect(folded.hiddenCount == 40 - folded.chips.count)
        #expect(folded.selectedCount == 1)

        let unfolded = try #require(FilterDrawerPresentation.sections(
            filter: filter, rows: rows, unfolded: [.project]).first { $0.axis == .project })
        #expect(unfolded.chips.count == 40)
        #expect(unfolded.hiddenCount == 0)
    }

    /// Folding that would hide only a few values doesn't fold.
    @Test func aSectionJustPastTheLimitShowsEverything() throws {
        let rows = Self.fleet(projects: FilterDrawerPresentation.foldedLimit + 3)
        let project = try #require(FilterDrawerPresentation.sections(
            filter: FleetFilter(), rows: rows, unfolded: []).first { $0.axis == .project })
        #expect(project.hiddenCount == 0)
        #expect(project.chips.count == rows.count)
    }

    @Test func aChipSaysHowManyAgentsHaveItsValue() {
        typealias Chip = FilterDrawerPresentation.Chip
        #expect(FilterDrawerPresentation.spokenLabel(Chip(value: "pi", name: "pi", count: 1, isSelected: false))
            == "pi, 1 Fonso")
        #expect(FilterDrawerPresentation.spokenLabel(Chip(value: "opencode", name: "opencode", count: 30, isSelected: true))
            == "opencode, 30 Fonsos")
        #expect(FilterDrawerPresentation.spokenLabel(Chip(value: "aft", name: "aft", count: nil, isSelected: false))
            == "aft")
    }

    @Test func theSummarySaysHowManyTheFilterKeeps() {
        let rows = Self.fleet(projects: 10)
        #expect(FilterDrawerPresentation.summary(filter: FleetFilter(), rows: rows) == "All 10 Fonsos")
        var filter = FleetFilter()
        filter.harnesses = ["pi"]
        #expect(FilterDrawerPresentation.summary(filter: filter, rows: rows) == "2 of 10 Fonsos")
        filter.workspaces = ["nowhere"]
        #expect(FilterDrawerPresentation.summary(filter: filter, rows: rows) == "No Fonso matches")
    }

    /// Every tap reports the new filter, so the dock follows at once.
    @Test func everyTapReportsTheNewFilter() {
        let model = FilterDrawerModel(filter: FleetFilter(), rows: Self.fleet(projects: 10), faces: [:])
        var reported: [FleetFilter] = []
        model.onChange = { reported.append($0) }

        model.toggle("pi", on: .harness)
        model.toggle("cortexkit", on: .workspace)
        model.toggle("pi", on: .harness)
        model.clear(.workspace)
        model.toggle("project-03", on: .project)
        model.clearAll()

        #expect(reported.map(\.harnesses) == [["pi"], ["pi"], [], [], [], []])
        #expect(reported.map(\.workspaces) == [[], ["cortexkit"], ["cortexkit"], [], [], []])
        #expect(reported.map(\.projects) == [[], [], [], [], ["project-03"], []])
        #expect(model.filter.isEmpty)
    }
}
