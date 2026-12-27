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
            return String(localized: .Catalog.catPersonalUnknown)
        }
        return String(localized: .Catalog.catPersonalOn(computer: name))
    }

    func computerName(_ key: String) -> String {
        displayNames.label(for: key) ?? String(localized: .Catalog.catComputerByKey(key: String(key.prefix(8))))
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
        var counts: [String] = []
        if !agents.isEmpty { counts.append(String(localized: .Catalog.catUsedFonsos(count: agents.count))) }
        if !projects.isEmpty { counts.append(String(localized: .Catalog.catUsedProjects(count: projects.count))) }
        return counts.isEmpty ? nil : String(localized: .Catalog.catUsedBy(counts: counts.joined(separator: " and ")))
    }

    func people(names: CatalogUseNames) -> [Person] {
        agents.map { .init(kind: .agent, id: $0, label: names.agents[$0] ?? String(localized: .Catalog.aFonsoFirst)) }
            + projects.map { .init(kind: .project, id: $0, label: names.projects[$0] ?? String(localized: .Catalog.catAProject)) }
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
            default: String(localized: .Catalog.catPlatformOther)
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
            String(localized: .Catalog.catPublisherWarning(publisher: scope))
        } else { nil }

        var facts: [CatalogFact] = []
        if listing.firstParty == true { facts.append(.init(String(localized: .Catalog.pkgAspectPublisher), "CortexKit")) }
        else if let scope = id.scope { facts.append(.init(String(localized: .Catalog.pkgAspectPublisher), scope)) }
        let published = listing.publishedAt.flatMap(Self.date).map { date in
            let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
            let shown = date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year())
            return String(localized: .Catalog.catVersionPublished(version: listing.latestVersion, date: shown))
        }
        facts.append(.init(String(localized: .Catalog.catLatestVersion), published ?? latestVersion))
        if let role = listing.memory?.role { facts.append(.init(String(localized: .Catalog.catRole), role)) }
        if let platforms = listing.ability?.platforms, !platforms.isEmpty {
            facts.append(.init(String(localized: .Catalog.catWorksOn), CatalogFact.platforms(platforms)))
        }
        self.facts = facts

        toolFacts = Self.tools(listing)
        toolNote = listing.plugin?.toolsFromServer == true ? String(localized: .Catalog.catToolsLater) : nil
    }

    static func tools(_ listing: CatalogPublicPackage) -> [CatalogFact] {
        var tools: [CatalogFact] = []
        if let reads = listing.ability?.reads { tools.append(.init(String(localized: .Catalog.catReadTools), String(reads))) }
        if let acts = listing.ability?.acts { tools.append(.init(String(localized: .Catalog.catActionTools), String(acts))) }
        if let reads = listing.plugin?.reads { tools.append(.init(String(localized: .Catalog.catReadsLabel), String(reads))) }
        if let writes = listing.plugin?.writes { tools.append(.init(String(localized: .Catalog.catChangesLabel), String(writes))) }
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
        case .eligible: return String(localized: .Catalog.catHowByItself)
        case let .manual(reason, afterMs):
            switch reason {
            case "major": return String(localized: .Catalog.catReasonMajor)
            case "too_new":
                guard let afterMs, let date = Self.date(afterMs) else { return String(localized: .Catalog.catReasonPerson) }
                return String(localized: .Catalog.catReasonTooNew(date: date.formatted(date: .abbreviated, time: .shortened)))
            case "publisher": return String(localized: .Catalog.catReasonPublisher)
            case "asks": return String(localized: .Catalog.catReasonReviewsAccess)
            case "picks": return String(localized: .Catalog.catReasonChoices)
            case "needs": return String(localized: .Catalog.catReasonConnection)
            case "removes": return String(localized: .Catalog.catReasonRemoves)
            case "tried": return String(localized: .Catalog.catReasonTried)
            case "review_incomplete": return String(localized: .Catalog.catReasonIncomplete)
            default: return String(localized: .Catalog.catReasonPerson)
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
            automaticHistory = String(localized: .Catalog.catCameByItself(date: date.formatted(date: .abbreviated, time: .omitted)))
        } else { automaticHistory = nil }
        if version.pinned == true, installation.offeredVersion?.id == version.id, let next = version.updateVersion {
            updateLine = String(localized: .Catalog.catUpdateVersion(version: next))
            updateReason = version.updatePolicy?.explanation
        } else {
            updateLine = nil
            updateReason = nil
        }
        let selection = snapshot.selection(for: version.id) ?? .notReported
        selectionMatters = selection == .notSelected || installation.versions.count > 1
        let selected = installation.versions.filter { $0.pinned == true }.map(\.version)
        selectionLine = selection == .notSelected && !selected.isEmpty
            ? String(localized: .Catalog.catSelectedVersions(versions: selected.joined(separator: ", "))) : selection.label
        let complete = snapshot.freshness == .current && snapshot.answer?.isComplete(for: version.id.package) == true
        let uses = CatalogUses(versions: [version])
        if snapshot.freshness == .stale { evidenceLine = String(localized: .Catalog.catEarlierResults) }
        else if !complete || !uses.isComplete { evidenceLine = String(localized: .Catalog.catComputerPartial) }
        else { evidenceLine = nil }
        people = uses.people(names: names)
        useLine = if people.isEmpty {
            complete && uses.isComplete ? String(localized: .Catalog.catNotInUse) : String(localized: .Catalog.catUseUnknown)
        } else { uses.countLine }
    }
}

extension CatalogDirectoryEntry {
    static let reviewWarning = String(localized: .Catalog.catDirectoryWarning)

    var signIn: String {
        switch authMethod {
        case "oauth": String(localized: .Catalog.catSignInBrowser)
        case "none": String(localized: .Catalog.answerNone)
        default: String(localized: .Catalog.catSignInUnknown)
        }
    }

    var facts: [CatalogFact] {
        (category.map { [CatalogFact(String(localized: .Catalog.catCategory), $0)] } ?? []) + factsBesideCategory
    }

    /// Without the category, for a line that begins with it.
    var factsBesideCategory: [CatalogFact] {
        var result: [CatalogFact] = []
        if let platforms, !platforms.isEmpty { result.append(.init(String(localized: .Catalog.catWorksOn), CatalogFact.platforms(platforms))) }
        result.append(.init(String(localized: .Catalog.catSignIn), signIn))
        return result
    }
}
