import Foundation

struct CatalogUseNames {
    var agents: [String: String] = [:]
    var projects: [String: String] = [:]
    var computers: [String: String] = [:]
    var machineIDs: [String: String] = [:]

    init(agents: [String: String] = [:], projects: [String: String] = [:],
         computers: [String: String] = [:], machineIDs: [String: String] = [:]) {
        self.agents = agents
        self.projects = projects
        self.computers = computers
        self.machineIDs = machineIDs
    }

    init(fleet: [AgentFleetRow], computers: [String: String], machineIDs: [String: String]) {
        self.init(computers: computers, machineIDs: machineIDs)
        for row in fleet {
            if let name = CatalogJSON.requiredString(row.displayName) { agents[row.agentId] = name }
            if let project = row.project, let name = CatalogJSON.requiredString(project.name) { projects[project.id] = name }
        }
    }

    func personalUse(machineID: String) -> String {
        let labels = displayNames
        guard case let .paired(key) = labels.match(machineID: machineID), let name = labels.label(for: key),
              CatalogJSON.requiredString(computers[key]) != nil || HexEncoding.decode(key)?.count == 32 else {
            // Fixtures can stand in for a computer without providing a real pairing key.
            return "Personal use on a computer"
        }
        return "Personal use on \(name)"
    }

    func computerName(_ key: String) -> String {
        displayNames.label(for: key) ?? "Computer · Key \(key.prefix(8))"
    }

    private var displayNames: ComputerDisplayNames {
        .init(names: computers, machineIDs: machineIDs)
    }
}

struct CatalogUses {
    struct Person: Equatable {
        enum Kind { case agent, project, computer }

        let kind: Kind
        let id: String
        let label: String
    }

    let agents: [String]
    let projects: [String]
    let computers: [String]
    let isComplete: Bool

    init(versions: [CatalogInstalledVersion]) {
        let uses = versions.map(\.uses)
        func unique(_ ids: [String]) -> [String] {
            var seen: Set<Data> = []
            return ids.filter { !CatalogJSON.isNotBlank($0) || seen.insert(Data($0.utf8)).inserted }
        }
        agents = unique(uses.flatMap { $0.agents ?? [] })
        projects = unique(uses.flatMap { $0.projects ?? [] })
        computers = unique(uses.flatMap { $0.computers ?? [] })
        isComplete = uses.allSatisfy { $0.agents != nil && $0.projects != nil && $0.computers != nil }
    }

    var countLine: String? {
        let counts = [(agents.count, "Fonso", "Fonsos"), (projects.count, "project", "projects")].compactMap {
            count, one, many in count > 0 ? "\(count) \(count == 1 ? one : many)" : nil
        }
        return counts.isEmpty ? nil : "Used by " + counts.joined(separator: " and ")
    }

    func people(names: CatalogUseNames) -> [Person] {
        agents.map { .init(kind: .agent, id: $0, label: names.agents[$0] ?? "A Fonso") }
            + projects.map { .init(kind: .project, id: $0, label: names.projects[$0] ?? "A project") }
            + computers.map { .init(kind: .computer, id: $0, label: names.personalUse(machineID: $0)) }
    }
}

struct CatalogFact: Equatable {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    static func platforms(_ identifiers: [String]) -> String {
        identifiers.map {
            switch $0 {
            case "macos": "macOS"
            case "windows": "Windows"
            case "linux": "Linux"
            default: "Other"
            }
        }.joined(separator: ", ")
    }
}

struct CatalogPublishedContent {
    let latestVersion: String
    let facts: [CatalogFact]
    let toolFacts: [CatalogFact]
    let toolNote: String?
    let publisherWarning: String?

    init(listing: CatalogPublicPackage, id: CatalogPackageID) {
        latestVersion = listing.latestVersion
        publisherWarning = if listing.firstParty == false, let scope = id.scope {
            "Not from CortexKit. \(scope) published this package and wrote what it says about itself. CortexKit hasn't reviewed it."
        } else { nil }

        var facts: [CatalogFact] = []
        if listing.firstParty == true { facts.append(.init("Publisher", "CortexKit")) }
        else if let scope = id.scope { facts.append(.init("Publisher", scope)) }
        let published = listing.publishedAt.flatMap(Self.date).map { date in
            let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
            return ", published \(date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year()))"
        }
        facts.append(.init("Latest version", latestVersion + (published ?? "")))
        if let role = listing.memory?.role { facts.append(.init("Role", role)) }
        if let platforms = listing.ability?.platforms, !platforms.isEmpty {
            facts.append(.init("Works on", CatalogFact.platforms(platforms)))
        }
        self.facts = facts

        toolFacts = Self.tools(listing)
        toolNote = listing.plugin?.toolsFromServer == true ? "Actions are listed when you connect." : nil
    }

    static func tools(_ listing: CatalogPublicPackage) -> [CatalogFact] {
        var tools: [CatalogFact] = []
        if let reads = listing.ability?.reads { tools.append(.init("Read tools", String(reads))) }
        if let acts = listing.ability?.acts { tools.append(.init("Action tools", String(acts))) }
        if let reads = listing.plugin?.reads { tools.append(.init("Reads", String(reads))) }
        if let writes = listing.plugin?.writes { tools.append(.init("Changes", String(writes))) }
        return tools
    }

    private static func date(_ report: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(report))
            ?? (try? Date.ISO8601FormatStyle().parse(report))
    }
}

extension CatalogInstalledVersion.UpdatePolicy {
    var explanation: String? {
        switch self {
        case .unclassified: return nil
        case .eligible: return "Eligible for automatic updates"
        case let .manual(reason, afterMs):
            switch reason {
            case "major": return "Major version change"
            case "too_new":
                guard let afterMs, let date = Self.date(afterMs) else { return "Needs a person" }
                return "Eligible after \(date.formatted(date: .abbreviated, time: .shortened))"
            case "publisher": return "Publisher approval required"
            case "asks": return "Review access"
            case "picks": return "Choices required"
            case "needs": return "New connection required"
            case "removes": return "Removes a package"
            case "tried": return "Already tried"
            case "review_incomplete": return "Review incomplete"
            default: return "Needs a person"
            }
        }
    }

    fileprivate static func date(_ milliseconds: Int) -> Date? {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return milliseconds > 0 && date < .distantFuture ? date : nil
    }
}

extension CatalogPackageRow.Installation {
    // Only the pinned version can make an offer. Another version can still be
    // running while this computer waits for approval of the selected one.
    var offeredVersion: CatalogInstalledVersion? {
        guard snapshot.freshness == .current, let pin = versions.first(where: { $0.pinned == true }),
              snapshot.answer?.isComplete(for: pin.id.package) == true,
              versions.allSatisfy({ $0.id == pin.id || $0.pinned == false }),
              let update = pin.updateVersion, let next = CatalogOfferVersion(update),
              let installed = CatalogOfferVersion(pin.version), next > installed else { return nil }
        return pin
    }
}

struct CatalogVersionContent {
    let version: CatalogInstalledVersion
    let readiness: CatalogInstalledSnapshot.Readiness
    let approvalID: CatalogInstalledVersion.ID?
    let selectionLine: String
    /// Whether the line about the selection says anything. The only version on a computer is the selected one.
    let selectionMatters: Bool
    let automaticHistory: String?
    let updateLine: String?
    let updateReason: String?
    let evidenceLine: String?
    let useLine: String?
    let people: [CatalogUses.Person]

    init(version: CatalogInstalledVersion, installation: CatalogPackageRow.Installation, names: CatalogUseNames) {
        self.version = version
        let snapshot = installation.snapshot
        readiness = snapshot.readiness(for: version.id) ?? .unknown
        approvalID = readiness == .needsApproval && snapshot.freshness == .current ? version.id : nil
        if let receipt = version.automaticInstall, let date = CatalogInstalledVersion.UpdatePolicy.date(receipt.atMs) {
            automaticHistory = "Updated automatically on \(date.formatted(date: .abbreviated, time: .omitted))"
        } else { automaticHistory = nil }
        if version.pinned == true, installation.offeredVersion?.id == version.id, let next = version.updateVersion {
            updateLine = "Update available · \(next)"
            updateReason = version.updatePolicy?.explanation
        } else {
            updateLine = nil
            updateReason = nil
        }
        let selection = snapshot.selection(for: version.id) ?? .notReported
        selectionMatters = selection == .notSelected || installation.versions.count > 1
        let selected = installation.versions.filter { $0.pinned == true }.map(\.version)
        selectionLine = selection == .notSelected && !selected.isEmpty
            ? "Selected: \(selected.joined(separator: ", "))" : selection.label
        let complete = snapshot.freshness == .current && snapshot.answer?.isComplete(for: version.id.package) == true
        let uses = CatalogUses(versions: [version])
        if snapshot.freshness == .stale { evidenceLine = "Showing earlier computer results." }
        else if !complete || !uses.isComplete { evidenceLine = "Computer results are partial." }
        else { evidenceLine = nil }
        people = uses.people(names: names)
        useLine = if people.isEmpty {
            complete && uses.isComplete ? "Installed · Not in use" : "Use unknown"
        } else { uses.countLine }
    }
}

extension CatalogDirectoryEntry {
    static let reviewWarning = "Not reviewed by CortexKit. Its listing comes from the open MCP directory. A Fonso must ask you before each action."

    var signIn: String {
        switch authMethod {
        case "oauth": "Browser"
        case "none": "None"
        default: "Not reported"
        }
    }

    var facts: [CatalogFact] {
        var result: [CatalogFact] = []
        if let category { result.append(.init("Category", category)) }
        if let platforms, !platforms.isEmpty { result.append(.init("Works on", CatalogFact.platforms(platforms))) }
        result.append(.init("Sign-in", signIn))
        return result
    }
}
