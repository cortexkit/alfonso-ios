import Foundation
import Observation
import UIKit

/// Home publishes its adopted fleet here. A missing computer is unknown, not
/// evidence that the agent moved. No permissions read resolves locations.
@MainActor
@Observable
final class PermissionsFleetContext {
    struct Agent {
        let name: String
        let computerID: String?
        let creature: UIImage?
    }
    private(set) var agents: [String: Agent] = [:]

    func publish(_ agents: [String: Agent]) {
        // Cached rasters keep their UIImage identity. Identical polls must not
        // invalidate readers, while a newly prepared image must reach them.
        guard agents.count != self.agents.count || agents.contains(where: { id, agent in
            guard let previous = self.agents[id] else { return true }
            return previous.name != agent.name || previous.computerID != agent.computerID
                || previous.creature !== agent.creature
        }) else { return }
        self.agents = agents
    }
}

/// A paired computer and the client that alone may change its grants.
struct PermissionsComputer: Sendable {
    let id: String
    let name: String
    let client: any ManagementClient

    var isCurrentRuleSource: Bool {
        if let sourceID = client.computerID, sourceID != id { return false }
        guard client is FedManagementClient else { return true }
        return PairedComputerList.load().contains { $0.id == id && $0.isComplete }
    }
}

/// Provider ids are local to a computer. Keep all three parts when displaying
/// or revoking a grant, even when another computer serves an identical row.
struct LocatedPermissionGrant: Equatable, Identifiable {
    struct Key: Hashable {
        let computerID: String
        let grant: PermissionGrantKey
    }

    let computerID: String
    let computerName: String
    let grant: PermissionGrant
    var id: Key { Key(computerID: computerID, grant: grant.key) }
}

struct FleetPermissionSection: Identifiable {
    let holder: PermissionSection.Holder
    let title: String
    let grants: [LocatedPermissionGrant]
    var id: PermissionSection.Holder { holder }

    var directGrants: [LocatedPermissionGrant] {
        grants.filter { PermissionSourceGroupKind.group(for: $0.grant) == nil }
    }

    var sourceGroups: [FleetPermissionSourceGroup] {
        PermissionSourceGroupKind.allCases.compactMap { kind in
            let rows = grants.filter { PermissionSourceGroupKind.group(for: $0.grant) == kind }
            return rows.isEmpty ? nil : FleetPermissionSourceGroup(holder: holder, kind: kind, grants: rows)
        }
    }

    /// Group by identity, not label: two different programs can share a name.
    var programGroups: [FleetPermissionProgramGroup] {
        programGroups(for: directGrants)
    }

    func programGroups(for grants: [LocatedPermissionGrant]) -> [FleetPermissionProgramGroup] {
        guard holder == .modules || holder == .enrolled else { return [] }
        // An installed module's label is only its own claim, so rows that claim
        // different names don't share a heading, and none joins the group of an
        // own module with the same id.
        let grouped = Dictionary(grouping: grants) { [$0.grant.programHolderID ?? "", $0.grant.installedModuleTitle ?? ""] }
        return grouped.map { key, rows in
            let identity = key[0]
            let label = rows.compactMap(\.grant.holderLabel).sorted().first
            let title = rows.first?.grant.installedModuleTitle ?? label
                ?? (holder == .modules ? ModuleNames.name(for: identity) : identity)
            return FleetPermissionProgramGroup(id: identity, title: title, grants: rows)
        }.sorted {
            let left = $0.title.localizedLowercase, right = $1.title.localizedLowercase
            return left == right ? $0.id < $1.id : left < right
        }
    }
}

struct FleetPermissionProgramGroup: Identifiable {
    let id: String
    let title: String
    let grants: [LocatedPermissionGrant]
}

enum PermissionSourceGroupKind: CaseIterable, Hashable {
    case workersAccess

    static func group(for grant: PermissionGrant) -> Self? {
        grant.isThroughWorker ? .workersAccess : nil
    }

    var title: String {
        switch self {
        case .workersAccess: return String(localized: .Permissions.permWorkersAccess)
        }
    }

}

struct FleetPermissionSourceGroup: Identifiable {
    struct Key: Hashable {
        let holder: PermissionSection.Holder
        let kind: PermissionSourceGroupKind
    }

    let holder: PermissionSection.Holder
    let kind: PermissionSourceGroupKind
    let grants: [LocatedPermissionGrant]
    var id: Key { Key(holder: holder, kind: kind) }
}

/// Combines independent inventories without moving their versions or revoke
/// requests between computers. Each inventory retains its last list on failure.
@MainActor
@Observable
final class PermissionsFleetViewModel {
    private struct Inventory: Sendable {
        let computer: PermissionsComputer
        let model: PermissionsViewModel
    }

    private let inventories: [Inventory]
    private let machineIDs: () -> [String: String]
    let fleet: PermissionsFleetContext
    /// The key that signs "Confirm…" and "Allow again…". Without it the page asks for no row that needs one.
    let signingKeys: PermissionSigningKeys?
    /// Presses that are open, or whose signed records may not have arrived. They stay until that's known.
    @ObservationIgnored var signings: [PermissionSigning] = []
    var sentRecords: [SentRecord.Key: SentRecord] = [:]
    private(set) var hasLoaded = false
    private var hasRestored: Bool
    struct ConnectionNames: Equatable, Sendable {
        let connections: [ConnectionsWire.Connection]
        let complete: Bool

        func label(for id: String) -> EmailConnectionLabel {
            func shown(_ name: String) -> String? {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let control = trimmed.unicodeScalars.contains {
                    [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
                }
                return trimmed.isEmpty || control ? nil : trimmed
            }
            let matches = complete ? connections.filter { $0.id.utf8.elementsEqual(id.utf8) } : []
            let name = matches.count == 1 ? shown(matches[0].name) : nil
            let unique = name.map { name in
                !connections.contains {
                    !$0.id.utf8.elementsEqual(id.utf8) && $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased() == name.lowercased()
                }
            } ?? false
            return EmailConnectionLabel(id: id, name: name, unique: unique)
        }
    }
    /// The last connection list each computer returned, read only while it holds
    /// Gmail rules. A failed read keeps the previous list.
    private(set) var connectionNames: [String: ConnectionNames] = [:]
    var isWaitingForInventory: Bool { !hasLoaded && !inventories.contains { $0.model.modules != nil } }
    var shouldShowSpinner: Bool { hasRestored && isWaitingForInventory }
    var checkedAt: Date? { inventories.compactMap { $0.model.checkedAt }.max() }
    init(
        computers: [PermissionsComputer],
        resolveAgentNames: @escaping PermissionsAgentNameResolver,
        fleet: PermissionsFleetContext = PermissionsFleetContext(),
        cache: PermissionsCache? = nil,
        signingKeys: PermissionSigningKeys? = nil,
        now: @escaping () -> Date = Date.init,
        ruleRemoval: PermissionRuleRemovalCoordinator = PermissionRuleRemovalCoordinator(),
        machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() }
    ) {
        self.machineIDs = machineIDs
        inventories = computers.map { computer in
            Inventory(computer: computer, model: PermissionsViewModel(
                client: computer.client, computerName: computer.name, includeComputerName: computers.count > 1,
                computerID: computer.id, cache: cache, canSign: signingKeys?.canSign == true, now: now, ruleRemoval: ruleRemoval,
                resolveAgentNames: resolveAgentNames))
        }
        self.fleet = fleet
        self.signingKeys = signingKeys
        hasRestored = cache == nil
    }

    var showsComputerNames: Bool { inventories.count > 1 }
    var computerDisplayNames: ComputerDisplayNames {
        ComputerDisplayNames(names: Dictionary(inventories.map { ($0.computer.id, $0.computer.name) },
                                               uniquingKeysWith: { first, _ in first }), machineIDs: machineIDs())
    }
    var computers: [PermissionsComputer] { inventories.map(\.computer) }

    func reload() async {
        if !hasRestored {
            await withTaskGroup(of: Void.self) { group in
                for inventory in inventories { group.addTask { await inventory.model.restore() } }
            }
            hasRestored = true
        }
        await withTaskGroup(of: Void.self) { group in
            for inventory in inventories {
                group.addTask { await inventory.model.reload() }
            }
        }
        await withTaskGroup(of: (String, ConnectionNames?).self) { group in
            for inventory in inventories where inventory.model.sections.contains(where: { section in
                section.grants.contains { $0.module == "plexus" && $0.emailScope?.connectionID != nil }
            }) {
                let id = inventory.computer.id, client = inventory.computer.client
                group.addTask { (id, await Self.readConnectionNames(client)) }
            }
            for await (id, names) in group { if let names { connectionNames[id] = names } }
        }
        hasLoaded = true
    }

    nonisolated static func readConnectionNames(_ client: any ManagementClient) async -> ConnectionNames? {
        let read: ConnectionRead<ConnectionsWire.Overview> = await ConnectionsWire.read(.overview, on: client)
        return read.value.map { ConnectionNames(connections: $0.connections, complete: !$0.hasUnreadableRows) }
    }

    var sections: [FleetPermissionSection] {
        var rows: [PermissionSection.Holder: [LocatedPermissionGrant]] = [:]
        var titles: [PermissionSection.Holder: String] = [:]
        var names: [String: String] = [:]
        for inventory in inventories {
            names.merge(inventory.model.agentNames) { first, _ in first }
            for section in inventory.model.sections {
                if let id = section.holder.fonsoID, let agent = fleet.agents[id] {
                    titles[section.holder] = section.holder.fonsoTitle(agent.name)
                    names[id] = agent.name
                } else {
                    titles[section.holder] = section.title
                }
                rows[section.holder, default: []] += section.grants.map {
                    LocatedPermissionGrant(computerID: inventory.computer.id,
                                           computerName: inventory.computer.name, grant: $0)
                }
            }
        }
        return rows.map { holder, grants in
            let title: String
            if let id = holder.fonsoID { title = holder.fonsoTitle(names[id]) }
            else { title = titles[holder] ?? holder.listTitle }
            return FleetPermissionSection(holder: holder, title: title, grants: grants.sorted {
                let lhs = $0.grant, rhs = $1.grant
                if lhs.isBroad != rhs.isBroad { return lhs.isBroad }
                let left = lhs.subjectLabel.localizedLowercase, right = rhs.subjectLabel.localizedLowercase
                if left != right { return left < right }
                if lhs.module != rhs.module { return lhs.module < rhs.module }
                if lhs.id != rhs.id { return lhs.id < rhs.id }
                return $0.computerID < $1.computerID
            })
        }.sorted {
            PermissionsViewModel.sortKey(PermissionSection(holder: $0.holder, title: $0.title, grants: []), names: names)
                < PermissionsViewModel.sortKey(PermissionSection(holder: $1.holder, title: $1.title, grants: []), names: names)
        }
    }

    /// Names the Fonso alone, even for a grant it shares with its workers: the
    /// Fonso is what moved to another computer.
    func leftoverLine(for row: LocatedPermissionGrant) -> String? {
        guard !row.grant.isHeldByFlow, row.grant.holderKind != "operator",
              let agent = row.grant.owningAgentID, let fonso = fleet.agents[agent],
              let current = fonso.computerID, current != row.computerID,
              let computer = inventories.first(where: { $0.computer.id == current })?.computer else { return nil }
        return String(localized: .Permissions.permLeft(computer: row.computerName, name: fonso.name, other: computer.name))
    }

    /// Two Gmail connections can use the same account, so their rules can look
    /// identical. Name the rule's connection from that computer's connection
    /// list, and add its ID when the name is unknown or another connection there
    /// has the same name. As on Desktop, names are trimmed and compared without
    /// case. A list with unreadable rows names no connection; an ID the list
    /// repeats, or a name holding a control character, names only that
    /// connection Unknown connection, and the others keep their names.
    func emailDetails(for row: LocatedPermissionGrant) -> [String]? {
        guard var lines = row.grant.emailDetails else { return nil }
        guard row.grant.module == "plexus", let connection = row.grant.emailScope?.connectionID else { return lines }
        let label = connectionNames[row.computerID]?.label(for: connection) ?? EmailConnectionLabel(id: connection)
        lines.insert(contentsOf: [String(localized: .Permissions.permMailConnection(name: label.title))] + [label.identifier].compactMap { $0 }, at: 1)
        return lines
    }

    /// A grant with a revoke already pending offers no second one. Nor does an email rule whose earlier removal is
    /// still being settled: the transport's record of that request is looked up again instead.
    func canRevoke(_ row: LocatedPermissionGrant) -> Bool {
        guard !row.grant.keptRemoval.isKept, let model = inventory(for: row)?.model else { return false }
        if row.grant.isPlexusRule { return model.canRemoveRule(row.grant) }
        guard model.canRevokeGrant(row.grant) else { return false }
        return !(row.grant.isEmailRule && model.isRuleRemovalPending(row.grant))
    }
    func notCheckedSince(_ row: LocatedPermissionGrant) -> Date? {
        guard let model = inventory(for: row)?.model else { return nil }
        // Rows of a module that is off are as old as its last read, however fresh the list is.
        return model.lastReadAt(row.grant.module) ?? (model.isShowingStaleList ? model.checkedAt : nil)
    }

    /// Why some rows are old: one note per module that is off, for the whole fleet or for the rows shown.
    var lastReadNotes: [TroubleNote] { inventories.flatMap { $0.model.lastReadNotes() } }
    func lastReadNotes(for rows: [LocatedPermissionGrant]) -> [TroubleNote] {
        inventories.flatMap { inventory in
            let shown = Set(rows.filter { $0.computerID == inventory.computer.id }.map(\.grant.module))
            return shown.isEmpty ? [] : inventory.model.lastReadNotes(for: shown)
        }
    }
    func isRevoking(_ row: LocatedPermissionGrant) -> Bool {
        guard let model = inventory(for: row)?.model else { return false }
        return model.revoking.contains(row.grant.key) || (row.grant.isEmailRule && model.isRuleRemovalPending(row.grant))
    }
    func isRuleRemovalPending(_ row: LocatedPermissionGrant) -> Bool {
        row.grant.isPlexusRule && (row.grant.revokePending || inventory(for: row)?.model.isRuleRemovalPending(row.grant) == true)
    }
    func ruleRemovalStatusLine(for row: LocatedPermissionGrant) -> TroubleNote? {
        inventory(for: row)?.model.ruleRemovalStatusLine(for: row.grant)
    }
    /// Who will have to ask again: "<Fonso> and its workers" for a grant the
    /// Fonso shares with its workers.
    func holderPhrase(for row: LocatedPermissionGrant) -> String { asking(for: row).title }

    private func asking(for row: LocatedPermissionGrant) -> PermissionAskingHolder {
        if let agent = row.grant.owningAgentID, let name = fleet.agents[agent]?.name {
            return row.grant.isForFonsoAndWorkers ? .withWorkers(name) : .named(name)
        }
        return inventory(for: row)?.model.askingHolder(for: row.grant) ?? .unknown
    }

    func revoke(_ row: LocatedPermissionGrant) async {
        await inventory(for: row)?.model.revoke(row.grant)
    }

    func revokeConfirmationMessage(for row: LocatedPermissionGrant) -> String {
        if row.grant.isPlexusRule { return PermissionRuleRemovalCopy.message(for: row.grant, computerName: row.computerName) }
        if let details = emailDetails(for: row) {
            let consequence = row.grant.effect == "deny"
                ? String(localized: .Permissions.permMailRefusalText)
                : String(localized: .Permissions.permMailRuleText)
            return ([holderPhrase(for: row), row.computerName] + details + [consequence]).joined(separator: "\n")
        }
        let holder = asking(for: row)
        if row.grant.effect == "deny" {
            // An earlier yes that this refusal held back is valid again at once, so nothing here may promise a question.
            return [String(localized: .Permissions.permRefusalRemoveOn(computer: row.computerName)), holder.canAgain].joined(separator: " ")
        }
        let note = recordText(for: row)?.text(at: "removal_note", filed: row.grant.removalNote)?.text ?? row.grant.removalNote
        return [String(localized: .Permissions.permRevokeOn(computer: row.computerName)), holder.willAskAgain, note].compactMap(\.self).joined(separator: " ")
    }

    func revokeConfirmationTitle(for row: LocatedPermissionGrant) -> String {
        if row.grant.isEmailRule {
            let method = row.grant.module == "plexus" ? "Gmail" : "Apple Mail"
            return row.grant.effect == "deny" ? String(localized: .Permissions.permMailRefusalTitle(service: method)) : String(localized: .Permissions.permMailRuleTitle(service: method))
        }
        let subject = recordText(for: row)?.text(at: "subject_label", filed: row.grant.subjectLabel)?.text
        return PermissionRuleRemovalCopy.title(for: row.grant, subject: subject)
    }

    func revokeConfirmButtonTitle(for row: LocatedPermissionGrant) -> String {
        PermissionRuleRemovalCopy.button(for: row.grant)
    }

    /// Inventories that could not be read at all. Older saved rows carry their own check time.
    var computerNotices: [TroubleNote] {
        inventories.compactMap { inventory in
            let model = inventory.model, name = inventory.computer.name
            guard model.modules == nil else { return nil }
            if let failure = model.loadFailure {
                let text = switch failure {
                case String(localized: .Permissions.permViewNotAllowedNoComputer):
                    String(localized: .Permissions.permViewNotAllowed(computer: name))
                case String(localized: .Permissions.permServiceUnreachablePullNoComputer):
                    String(localized: .Permissions.permServiceUnreachablePull(computer: name))
                default: String(localized: .Permissions.permComputerSilent(computer: name))
                }
                return PermissionNotes.note(text, model.loadCauses, after: PermissionNotes.lead(showsComputerNames ? name : nil), on: name)
            }
            if model.availability == .listUnavailable {
                return TroubleNote(String(localized: .Permissions.permNotViewable(computer: name)))
            }
            return nil
        }
    }

    /// A computer whose permissions are from an older day.
    struct WentBack: Equatable, Identifiable {
        let id: String
        let line: String
        let end: PermissionsViewModel.WentBackEnd?
    }

    func wentBack(now: Date) -> [WentBack] {
        let names = computerDisplayNames
        return inventories.compactMap { inventory in
            guard let note = inventory.model.wentBack else { return nil }
            let id = inventory.computer.id
            return WentBack(id: id, line: note.line(on: names.label(for: id) ?? inventory.computer.name, now: now), end: inventory.model.wentBackEnd)
        }
    }

    func dismissWentBack(on computerID: String) async {
        await inventories.first { $0.computer.id == computerID }?.model.dismissWentBack()
    }

    var revokeNotices: [TroubleNote] {
        inventories.flatMap { $0.model.revokeNotices }
    }

    var unreadableModules: [TroubleNote] {
        inventories.flatMap { $0.model.unreadableModules.map(\.note) }
    }

    var coverageLines: [String] {
        inventories.compactMap { $0.model.coverageLine }
    }

    var emptyLines: [String] {
        guard sections.isEmpty else { return [] }
        return inventories.compactMap { $0.model.emptyLine }
    }

    func list(of row: LocatedPermissionGrant) -> PermissionsViewModel? { inventory(for: row)?.model }

    private func inventory(for row: LocatedPermissionGrant) -> Inventory? {
        inventories.first { $0.computer.id == row.computerID }
    }
}

struct EmailConnectionLabel {
    let id: String
    var name: String? = nil
    var unique = false

    var title: String { name ?? String(localized: .Permissions.permMailConnectionUnknown) }
    var identifier: String? { unique ? nil : String(localized: .Permissions.permMailConnectionId(id: DisplayLiteral.text(id))) }
}
