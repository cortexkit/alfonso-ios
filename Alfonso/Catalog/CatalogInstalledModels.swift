import Foundation

/// Log positions are comparable only within one registry. A standalone
/// computer omits the fleet; a malformed fleet is not a standalone computer.
struct CatalogAutoUpdates: Equatable, Sendable {
    let on: Bool
    let logPosition: Int
    let changedAtMs: Int?
    let changedOn: String?
    let fleet: String?

    init?(_ value: Any?) {
        guard let fields = value as? [String: Any],
              let on = CatalogJSON.bool(fields["on"]),
              let position = CatalogJSON.nonNegativeInt(fields["logPosition"]) else { return nil }
        if position == 0 {
            guard !on, fields["changedAtMs"] == nil, fields["changedOn"] == nil else { return nil }
            changedAtMs = nil
            changedOn = nil
        } else {
            guard let time = CatalogJSON.nonNegativeInt(fields["changedAtMs"]),
                  let computer = Self.identifier(fields["changedOn"]) else { return nil }
            changedAtMs = time
            changedOn = computer
        }
        if let value = fields["fleet"] {
            guard let id = Self.identifier(value) else { return nil }
            fleet = id
        } else {
            fleet = nil
        }
        self.on = on
        logPosition = position
    }

    fileprivate static func identifier(_ value: Any?) -> String? {
        guard let id = value as? String, id.utf8.count == 32,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return id
    }
}

struct CatalogInstalledVersion: Equatable, Sendable, Identifiable {
    struct PackageID: Hashable, Sendable {
        let kind: String
        let name: String

        // Swift String equality folds canonically equivalent spellings; comparing UTF-8 bytes keeps them distinct.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.kind.utf8.elementsEqual(rhs.kind.utf8) && lhs.name.utf8.elementsEqual(rhs.name.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(Data(kind.utf8))
            hasher.combine(Data(name.utf8))
        }
    }

    struct ID: Hashable, Sendable {
        let package: PackageID
        let version: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.package == rhs.package && lhs.version.utf8.elementsEqual(rhs.version.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(package)
            hasher.combine(Data(version.utf8))
        }
    }

    struct Uses: Equatable, Sendable {
        let agents: [String]?
        let projects: [String]?
        let computers: [String]?
    }

    /// Only the computer can describe the exact version it holds. A missing
    /// profile cannot be filled in from a newer release on the public list.
    struct MemoryProfile: Equatable, Sendable {
        let role: String
        let serves: [String]?
        // An omitted list is unknown; an invalid list also makes the profile unusable for a new choice.
        let hasMalformedServes: Bool

        init?(_ value: Any?) {
            guard let object = value as? [String: Any],
                  let role = CatalogJSON.requiredString(object["role"]) else { return nil }
            self.role = role
            serves = CatalogJSON.strings(object["serves"])
            hasMalformedServes = object["serves"] != nil && serves?.allSatisfy(CatalogJSON.isNotBlank) != true
        }
    }

    /// Eligibility is a fact about the offer, not evidence that the switch is on.
    enum UpdatePolicy: Equatable, Sendable {
        case eligible
        case manual(reason: String, afterMs: Int?)
        case unclassified

        init(_ fields: [String: Any]) {
            if fields["automatic"] == nil, fields["manualReason"] == nil {
                self = .unclassified
            } else if CatalogJSON.bool(fields["automatic"]) == true, fields["manualReason"] == nil,
                      fields["automaticAfterMs"] == nil {
                self = .eligible
            } else {
                let reason = CatalogJSON.requiredString(fields["manualReason"]) ?? "unknown"
                self = .manual(reason: reason, afterMs: reason == "too_new" ? CatalogJSON.nonNegativeInt(fields["automaticAfterMs"]) : nil)
            }
        }
    }

    struct AutomaticInstall: Equatable, Sendable {
        let atMs: Int
        let computer: String

        init?(_ value: Any?, version: String) {
            guard let fields = value as? [String: Any], let installed = fields["version"] as? String,
                  installed.utf8.elementsEqual(version.utf8), let time = CatalogJSON.nonNegativeInt(fields["atMs"]),
                  let id = CatalogAutoUpdates.identifier(fields["computer"]) else { return nil }
            atMs = time
            computer = id
        }
    }

    let id: ID
    /// This version's own title, never the latest public release's title.
    let title: String?
    let pinned: Bool?
    let here: String?
    let approvalHere: String?
    let updateVersion: String?
    let updatePolicy: UpdatePolicy?
    let automaticInstall: AutomaticInstall?
    let waitingFor: [String]
    let publisherScope: String?
    let isCertified: Bool
    let uses: Uses
    let memoryProfile: MemoryProfile?

    var kind: String { id.package.kind }
    var name: String { id.package.name }
    var version: String { id.version }
    var displayTitle: String { CatalogPackageLabel.title(title, for: name) }
}

struct CatalogInstalledAnswer: Equatable, Sendable {
    let versions: [CatalogInstalledVersion]
    let autoUpdates: CatalogAutoUpdates?
    private let incompletePackages: Set<CatalogInstalledVersion.PackageID>
    private let hasUnidentifiedRows: Bool

    var isComplete: Bool { !hasUnidentifiedRows && incompletePackages.isEmpty }

    func isComplete(for package: CatalogInstalledVersion.PackageID) -> Bool {
        !hasUnidentifiedRows && !incompletePackages.contains(package)
    }

    static func decode(_ data: Data) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packages = object["packages"] as? [Any]
        else { throw CatalogComputerWire.ReadError.invalidInstalledReply }

        var seen: Set<CatalogInstalledVersion.ID> = []
        var duplicates: Set<CatalogInstalledVersion.ID> = []
        var versions: [CatalogInstalledVersion] = []
        var incomplete: Set<CatalogInstalledVersion.PackageID> = []
        var hasUnidentifiedRows = false
        // An incomplete check can still offer an update for an individual row.
        let updates = object["updates"] as? [String: Any]
        let checkedForUpdates = CatalogJSON.bool(updates?["complete"]) != nil
            && CatalogJSON.nonNegativeInt(updates?["checkedAtMs"]) != nil
        for raw in packages {
            guard let row = raw as? [String: Any],
                  let kind = CatalogJSON.requiredString(row["kind"]),
                  let name = CatalogJSON.requiredString(row["name"])
            else {
                hasUnidentifiedRows = true
                continue
            }
            let package = CatalogInstalledVersion.PackageID(kind: kind, name: name)
            guard let version = CatalogJSON.requiredString(row["version"]) else {
                incomplete.insert(package)
                continue
            }
            let id = CatalogInstalledVersion.ID(package: package, version: version)
            guard seen.insert(id).inserted else {
                duplicates.insert(id)
                incomplete.insert(package)
                continue
            }
            let publisher = row["publisher"] as? [String: Any]
            let uses = row["usedBy"] as? [String: Any]
            let update = checkedForUpdates ? row["update"] as? [String: Any] : nil
            let offer = CatalogJSON.requiredString(update?["version"])
            versions.append(.init(
                id: id, title: CatalogJSON.title(row["title"]),
                pinned: CatalogJSON.bool(row["pinned"]), here: row["here"] as? String,
                approvalHere: row["approvalHere"] as? String,
                updateVersion: offer,
                updatePolicy: offer == nil ? nil : update.map(CatalogInstalledVersion.UpdatePolicy.init),
                automaticInstall: .init(row["updatedAutomatically"], version: version),
                waitingFor: CatalogJSON.strings(row["waitingFor"]) ?? [],
                publisherScope: CatalogJSON.requiredString(publisher?["scope"]),
                isCertified: CatalogJSON.bool(publisher?["firstParty"]) == true,
                uses: .init(agents: CatalogJSON.strings(uses?["agents"]),
                            projects: CatalogJSON.strings(uses?["projects"]),
                            computers: CatalogJSON.strings(uses?["computer"])),
                memoryProfile: kind == "memory-profile" ? .init(row["memoryProfile"]) : nil))
        }
        // Conflicting records for the same exact version cannot establish a pin or seal.
        versions.removeAll { duplicates.contains($0.id) }
        return Self(versions: versions, autoUpdates: .init(object["autoUpdates"]),
                    incompletePackages: incomplete, hasUnidentifiedRows: hasUnidentifiedRows)
    }
}

struct CatalogInstalledSnapshot: Equatable, Sendable {
    enum Freshness: Equatable, Sendable {
        case awaitingRead, current, stale
    }

    enum Selection: Equatable, Sendable {
        case selected, notSelected, notReported

        var label: String {
            switch self {
            case .selected: "Selected"
            case .notSelected: "Not selected"
            case .notReported: "Selection not reported"
            }
        }
    }

    enum Readiness: Equatable, Sendable {
        case ready(removalPending: Bool)
        case needsApproval
        case waiting(services: [String])
        case unavailable
        case unknown

        var label: String {
            switch self {
            case .ready: "Ready to use"
            case .needsApproval: "Needs approval"
            case .waiting: "Not ready yet"
            case .unavailable: "Not available"
            case .unknown: "Status unknown"
            }
        }

        var removalLabel: String? {
            if case .ready(removalPending: true) = self { "Removal pending" }
            else { nil }
        }
    }

    let answer: CatalogInstalledAnswer?
    let freshness: Freshness
    let readStartedAt: ContinuousClock.Instant?

    init(answer: CatalogInstalledAnswer?, freshness: Freshness, readStartedAt: ContinuousClock.Instant? = nil) {
        self.answer = answer
        self.freshness = freshness
        self.readStartedAt = readStartedAt
    }

    var versions: [CatalogInstalledVersion] { answer?.versions ?? [] }

    func selection(for id: CatalogInstalledVersion.ID) -> Selection? {
        guard let row = versions.first(where: { $0.id == id }) else { return nil }
        switch row.pinned {
        case true?: return .selected
        case false?: return .notSelected
        case nil: return .notReported
        }
    }

    func selectedVersions(for package: CatalogInstalledVersion.PackageID) -> [String] {
        versions.filter { $0.id.package == package && $0.pinned == true }.map(\.version)
    }

    func readiness(for id: CatalogInstalledVersion.ID) -> Readiness? {
        guard let row = versions.first(where: { $0.id == id }) else { return nil }
        // An older version may still be active while this computer waits for
        // approval of the selected version, including a dependency.
        if row.pinned == true, let approval = row.approvalHere {
            return approval == "needed" ? .needsApproval : .unknown
        }
        switch row.here {
        case "active":
            let removalPending = freshness == .current && answer?.isComplete(for: id.package) == true
                && versions.filter { $0.id.package == id.package }.allSatisfy { $0.pinned == false }
            return .ready(removalPending: removalPending)
        case "waiting":
            var seen: Set<String> = []
            let services = row.waitingFor.map {
                ModuleNames.knownName(for: $0 == "automations" ? "basal" : $0) ?? "another service"
            }.filter { seen.insert($0).inserted }
            return .waiting(services: services)
        case "skipped":
            return .unavailable
        default:
            return .unknown
        }
    }
}

struct CatalogInstalledBinding: Hashable, Sendable {
    let accountID: String
    let computerKey: String
    let clientID: ObjectIdentifier
}

struct CatalogInstalledCompletion: Sendable {
    let binding: CatalogInstalledBinding
    let startedAt: ContinuousClock.Instant
    let answer: CatalogInstalledAnswer
}
