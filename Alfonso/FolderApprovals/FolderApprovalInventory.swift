import Foundation

/// A served path that is safe to show in full. Its value is never trimmed,
/// normalized, resolved, or treated as a filesystem location.
struct FolderApprovalPath: Sendable, Hashable {
    let value: String

    init?(_ value: String) {
        guard Self.isDisplayable(value), !Self.isBlank(value) else { return nil }
        self.value = value
    }

    static func safeName(_ name: String?) -> String? {
        guard let name, isDisplayable(name), !isBlank(name) else { return nil }
        return name
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(value.utf8))
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isDisplayable(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if scalar.value == 0xFFFD || scalar.properties.isDefaultIgnorableCodePoint { return false }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator,
                 .privateUse, .surrogate, .unassigned:
                return false
            default:
                return true
            }
        }
    }
}

struct FolderApprovalRow: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case unapproved
        case approved
        case unverified
    }

    let kind: FolderApprovalKind
    /// Only display-safe text crosses this presentation boundary.
    let displayName: String?
    let displayPath: String?
    /// A target exists only when its current identity and approval state are valid.
    let target: FolderApprovalTarget?
    let status: Status

    /// Display copy: a title that is the folder path marks the spaces at the
    /// edges of its folder names (see `VisibleCodes.folderPath(_:)`).
    var displayTitle: String {
        if let displayName { return displayName }
        return displayPath.map(VisibleCodes.folderPath) ?? FolderApprovalRow.unverifiedMessage
    }

    var accessibilityDescription: String {
        var parts = [kind == .project ? "Project folder" : "Workspace folder"]
        if let displayName { parts.append(displayName) }
        if let displayPath, displayPath != displayName { parts.append(VisibleCodes.spokenFolderPath(displayPath)) }
        if status == .unverified { parts.append(Self.unverifiedMessage) }
        return parts.joined(separator: ", ")
    }

    var isEligibleForApproval: Bool { status == .unapproved && target != nil }
    var showsApproved: Bool { status == .approved && target != nil }
    var verificationMessage: String? { status == .unverified ? Self.unverifiedMessage : nil }

    static let unverifiedMessage = "Can’t verify this folder."
}

enum FolderApprovalObservedState: Sendable, Equatable {
    case unapproved
    case approved
}

/// What a complete current inventory read proves about one captured target.
/// Unverified evidence is neither absence nor a changed identity.
enum FolderApprovalLookup: Sendable, Equatable {
    case absent
    case changed
    case unchanged(FolderApprovalObservedState)
    case unverified
}

struct FolderApprovalInventory: Sendable {
    enum ReadError: Error, Equatable {
        case unreadableEnvelope
    }

    private struct RootRecord: Sendable {
        let root: String?
        let identity: String?
        let registrationEpoch: String?
        let state: String?
        let decodes: Bool
    }

    private struct Project: Sendable {
        let id: String?
        let name: String?
        let roots: [String]
        let records: [RootRecord]
        let recordIndex: [Data: [RootRecord]]
        let rootsDecode: Bool
        /// The project, roots list and record list have readable container shapes.
        let containerDecodes: Bool
        /// Every root record in this project also has its required typed fields.
        let entryDecodes: Bool
    }

    private struct Workspace: Sendable {
        let id: String?
        let name: String?
        let root: String?
        let fileID: String?
        let state: String?
        let decodes: Bool
    }

    private let projects: [Project]
    private let workspaces: [Workspace]
    private let duplicateProjectRoots: Set<Data>
    private let duplicateProjectIDs: Set<Data>
    private let duplicateWorkspaceRoots: Set<Data>
    private let duplicateWorkspaceIDs: Set<Data>
    private let statusByTarget: [FolderApprovalTarget: FolderApprovalRow.Status]
    private let projectListings: [Data: [FolderApprovalRow]]

    let projectRows: [FolderApprovalRow]
    let workspaceRows: [FolderApprovalRow]

    var rows: [FolderApprovalRow] { workspaceRows + projectRows }

    /// An exact owner and readable roots list establish what to display, not
    /// whether a root has a valid identity or can settle a pending approval.
    func projectFolders(projectID: Data) -> [FolderApprovalRow]? { projectListings[projectID] }

    var projectsDecodeCompletely: Bool { projects.allSatisfy(\.entryDecodes) }
    var workspacesDecodeCompletely: Bool { workspaces.allSatisfy(\.decodes) }
    var canProveNoFolders: Bool {
        rows.isEmpty && projectsDecodeCompletely && workspacesDecodeCompletely
            && duplicateProjectRoots.isEmpty && duplicateProjectIDs.isEmpty
            && duplicateWorkspaceRoots.isEmpty && duplicateWorkspaceIDs.isEmpty
    }

    /// Decodes the unwrapped, camelized result returned by ManagementClient.
    /// Entry failures are retained as incomplete evidence instead of turning a
    /// malformed list into an empty one or discarding unrelated valid rows.
    static func decode(_ body: Data) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: body),
              let fields = object as? [String: Any],
              let projectValues = fields["projects"] as? [Any],
              let workspaceValues = fields["workspaces"] as? [Any]
        else { throw ReadError.unreadableEnvelope }
        return Self(projects: projectValues.map(project), workspaces: workspaceValues.map(workspace))
    }

    private static func project(_ value: Any) -> Project {
        guard let fields = value as? [String: Any] else {
            return Project(id: nil, name: nil, roots: [], records: [], recordIndex: [:],
                           rootsDecode: false, containerDecodes: false, entryDecodes: false)
        }
        let id = fields["projectId"] as? String
        var roots: [String] = []
        var rootsDecode = true
        if let values = fields["roots"] as? [Any] {
            for value in values {
                if let root = value as? String { roots.append(root) } else { rootsDecode = false }
            }
        } else {
            rootsDecode = false
        }
        var records: [RootRecord] = []
        var recordsContainerDecodes = true
        if let values = fields["rootRecords"] as? [Any] {
            records = values.map(rootRecord)
        } else {
            recordsContainerDecodes = false
        }
        let containerDecodes = id != nil && rootsDecode && recordsContainerDecodes
        let recordIndex = index(records: records)
        let listedRoots = Set(roots.map { Data($0.utf8) })
        let joinsDecode = roots.allSatisfy { recordIndex[Data($0.utf8)]?.count == 1 }
            && records.allSatisfy { record in
                record.root.map { listedRoots.contains(Data($0.utf8)) } == true
            }
        let entryDecodes = containerDecodes && nonblank(id ?? "") && joinsDecode
            && records.allSatisfy(\.decodes)
        return Project(
            id: id,
            name: fields["name"] as? String,
            roots: roots,
            records: records,
            recordIndex: recordIndex,
            rootsDecode: rootsDecode,
            containerDecodes: containerDecodes,
            entryDecodes: entryDecodes
        )
    }

    private static func rootRecord(_ value: Any) -> RootRecord {
        guard let fields = value as? [String: Any] else {
            return RootRecord(root: nil, identity: nil, registrationEpoch: nil, state: nil, decodes: false)
        }
        let root = fields["root"] as? String
        let identity = fields["identity"] as? String
        let epoch = fields["registrationEpoch"] as? String
        let approval = fields["approval"] as? [String: Any]
        let state = approval?["state"] as? String
        return RootRecord(
            root: root,
            identity: identity,
            registrationEpoch: epoch,
            state: state,
            decodes: root != nil && identity == "bound"
                && epoch.map(validRegistrationEpoch) == true && state != nil
        )
    }

    private static func index(records: [RootRecord]) -> [Data: [RootRecord]] {
        var result: [Data: [RootRecord]] = [:]
        for record in records {
            guard let root = record.root else { continue }
            result[Data(root.utf8), default: []].append(record)
        }
        return result
    }

    private static func workspace(_ value: Any) -> Workspace {
        guard let fields = value as? [String: Any] else {
            return Workspace(id: nil, name: nil, root: nil, fileID: nil, state: nil, decodes: false)
        }
        let id = fields["workspaceId"] as? String
        let rootValue = fields["root"]
        let rootless = rootValue is NSNull
        let root = rootValue as? String
        let fileID = fields["fileId"] as? String
        let approval = fields["approval"] as? [String: Any]
        let state = approval?["state"] as? String
        let rootDecodes = rootless || root != nil
        return Workspace(
            id: id,
            name: fields["name"] as? String,
            root: root,
            fileID: fileID,
            state: state,
            decodes: id.map(nonblank) == true && rootValue != nil && rootDecodes
                && (rootless || (fileID.map(nonblank) == true && state != nil))
        )
    }

    private init(projects: [Project], workspaces: [Workspace]) {
        self.projects = projects
        self.workspaces = workspaces

        let duplicates = Self.findDuplicates(projects: projects, workspaces: workspaces)
        duplicateProjectRoots = duplicates.projectRoots
        duplicateProjectIDs = duplicates.projectIDs
        duplicateWorkspaceRoots = duplicates.workspaceRoots
        duplicateWorkspaceIDs = duplicates.workspaceIDs

        let groups = projects.map { project in
            Self.makeProjectRows(project: project, duplicateRoots: duplicates.projectRoots, duplicateIDs: duplicates.projectIDs)
        }
        projectRows = groups.flatMap { $0 }
        var listings: [Data: [FolderApprovalRow]] = [:]
        // An unreadable owner could hide a second copy of the selected project.
        if projects.allSatisfy({ $0.id.map(Self.nonblank) == true }) {
            for (project, rows) in zip(projects, groups) where project.rootsDecode {
                guard let id = project.id.map({ Data($0.utf8) }), !duplicates.projectIDs.contains(id) else { continue }
                // An empty roots array cannot overrule missing or contradictory records.
                guard !rows.isEmpty || project.entryDecodes else { continue }
                listings[id] = rows
            }
        }
        projectListings = listings
        workspaceRows = Self.makeWorkspaceRows(
            workspaces: workspaces,
            duplicateRoots: duplicates.workspaceRoots,
            duplicateIDs: duplicates.workspaceIDs
        )
        var statuses: [FolderApprovalTarget: FolderApprovalRow.Status] = [:]
        for row in projectRows + workspaceRows {
            guard let target = row.target else { continue }
            // Repeated exact targets are ambiguous too. Never trap on untrusted
            // input, and never let a later row overwrite the first one's status.
            statuses[target] = statuses[target] == nil ? row.status : .unverified
        }
        statusByTarget = statuses
    }

    private struct RootOccurrence {
        enum Source { case roots, records }
        let owner: Int
        let root: String
        let source: Source
        var bytes: Data { Data(root.utf8) }
    }

    private static func findDuplicates(
        projects: [Project], workspaces: [Workspace]
    ) -> (projectRoots: Set<Data>, projectIDs: Set<Data>, workspaceRoots: Set<Data>, workspaceIDs: Set<Data>) {
        var projectOccurrences: [RootOccurrence] = []
        for (index, project) in projects.enumerated() {
            projectOccurrences.append(contentsOf: project.roots.map {
                RootOccurrence(owner: index, root: $0, source: .roots)
            })
            projectOccurrences.append(contentsOf: project.records.compactMap { record in
                record.root.map { RootOccurrence(owner: index, root: $0, source: .records) }
            })
        }

        var duplicateProjectRoots: Set<Data> = []
        let projectBytes = Dictionary(grouping: projectOccurrences, by: \.bytes)
        for (bytes, occurrences) in projectBytes {
            let rootCount = occurrences.count { $0.source == .roots }
            let recordCount = occurrences.count { $0.source == .records }
            if rootCount > 1 || recordCount > 1 || Set(occurrences.map(\.owner)).count > 1 {
                duplicateProjectRoots.insert(bytes)
            }
        }
        // Swift string equality is canonical. Distinct served UTF-8 strings that
        // compare equal are still ambiguous roots, even when their bytes differ.
        let projectStrings = Dictionary(grouping: projectOccurrences, by: \.root)
        for occurrences in projectStrings.values {
            let distinct = Set(occurrences.map(\.bytes))
            if distinct.count > 1 { duplicateProjectRoots.formUnion(distinct) }
        }

        var duplicateProjectIDs: Set<Data> = []
        let projectIDs = Dictionary(grouping: projects.compactMap(\.id), by: { Data($0.utf8) })
        for (id, values) in projectIDs where nonblank(String(decoding: id, as: UTF8.self)) && values.count > 1 {
            duplicateProjectIDs.insert(id)
        }

        let workspaceRoots = workspaces.compactMap(\.root)
        var duplicateWorkspaceRoots: Set<Data> = []
        let workspaceBytes = Dictionary(grouping: workspaceRoots, by: { Data($0.utf8) })
        for (bytes, roots) in workspaceBytes where roots.count > 1 {
            duplicateWorkspaceRoots.insert(bytes)
        }
        let workspaceStrings = Dictionary(grouping: workspaceRoots, by: { $0 })
        for roots in workspaceStrings.values {
            let distinct = Set(roots.map { Data($0.utf8) })
            if distinct.count > 1 { duplicateWorkspaceRoots.formUnion(distinct) }
        }

        var duplicateWorkspaceIDs: Set<Data> = []
        let workspaceIDs = Dictionary(grouping: workspaces.compactMap(\.id), by: { Data($0.utf8) })
        for (id, values) in workspaceIDs where nonblank(String(decoding: id, as: UTF8.self)) && values.count > 1 {
            duplicateWorkspaceIDs.insert(id)
        }
        return (duplicateProjectRoots, duplicateProjectIDs, duplicateWorkspaceRoots, duplicateWorkspaceIDs)
    }

    private static func makeProjectRows(
        project: Project, duplicateRoots: Set<Data>, duplicateIDs: Set<Data>
    ) -> [FolderApprovalRow] {
        project.roots.map { root in
            let path = FolderApprovalPath(root)
            let rootBytes = Data(root.utf8)
            let idBytes = project.id.map { Data($0.utf8) }
            let matches = project.recordIndex[rootBytes] ?? []
            var target: FolderApprovalTarget?
            var status = FolderApprovalRow.Status.unverified
            if let id = project.id, nonblank(id), project.containerDecodes,
               let idBytes, !duplicateIDs.contains(idBytes),
               path != nil, !duplicateRoots.contains(rootBytes),
               matches.count == 1, let record = matches.first, record.decodes,
               record.identity == "bound", let epoch = record.registrationEpoch,
               validRegistrationEpoch(epoch), let state = record.state {
                let candidate = FolderApprovalTarget.project(
                    projectID: id, root: root, registrationEpoch: epoch
                )
                switch state {
                case "unapproved":
                    target = candidate
                    status = .unapproved
                case "approved":
                    target = candidate
                    status = .approved
                default:
                    break
                }
            }
            return FolderApprovalRow(
                kind: .project,
                displayName: FolderApprovalPath.safeName(project.name),
                displayPath: path?.value,
                target: target,
                status: status
            )
        }
    }

    private static func makeWorkspaceRows(
        workspaces: [Workspace], duplicateRoots: Set<Data>, duplicateIDs: Set<Data>
    ) -> [FolderApprovalRow] {
        workspaces.compactMap { workspace in
            // A null root is an intentionally rootless workspace, not a row with
            // a missing folder. Its ID still participates in duplicate detection.
            guard let root = workspace.root else { return nil }
            let path = FolderApprovalPath(root)
            var target: FolderApprovalTarget?
            var status = FolderApprovalRow.Status.unverified
            if let id = workspace.id, nonblank(id), workspace.decodes,
               let fileID = workspace.fileID, nonblank(fileID),
               path != nil, !duplicateRoots.contains(Data(root.utf8)),
               !duplicateIDs.contains(Data(id.utf8)), let state = workspace.state {
                let candidate = FolderApprovalTarget.workspace(workspaceID: id, fileID: fileID, root: root)
                switch state {
                case "unapproved":
                    target = candidate
                    status = .unapproved
                case "approved":
                    target = candidate
                    status = .approved
                default:
                    break
                }
            }
            return FolderApprovalRow(
                kind: .workspace,
                displayName: FolderApprovalPath.safeName(workspace.name),
                displayPath: path?.value,
                target: target,
                status: status
            )
        }
    }

    /// Whether this inventory can prove the target absent, approved, or changed.
    /// Other valid rows can remain visible when this returns false.
    func isCompleteRead(for target: FolderApprovalTarget) -> Bool {
        switch target {
        case let .project(projectID, root, _):
            return projectsDecodeCompletely
                && !duplicateProjectRoots.contains(Data(root.utf8))
                && !duplicateProjectIDs.contains(Data(projectID.utf8))
        case let .workspace(workspaceID, _, root):
            return workspacesDecodeCompletely
                && !duplicateWorkspaceRoots.contains(Data(root.utf8))
                && !duplicateWorkspaceIDs.contains(Data(workspaceID.utf8))
        }
    }

    func currentStatus(for target: FolderApprovalTarget) -> FolderApprovalRow.Status? {
        statusByTarget[target]
    }

    /// Keep readable rows visible, but require the same unambiguous owner on
    /// both pages before offering a request or allowing it to leave the phone.
    func canSelect(_ target: FolderApprovalTarget) -> Bool {
        guard currentStatus(for: target) == .unapproved else { return false }
        switch target {
        case .project(let id, _, _): return projectListings[Data(id.utf8)] != nil
        case .workspace: return workspaces.allSatisfy { $0.id.map(Self.nonblank) == true }
        }
    }

    /// Looks up the captured identity without using nil to mean both absence and
    /// unreadable evidence. Absence and change require a complete read for the target.
    /// Its approval doesn't: that stands on the target's own row, whatever happened to
    /// the person's other folders, of which one may be missing or replaced.
    func lookup(_ target: FolderApprovalTarget) -> FolderApprovalLookup {
        if currentStatus(for: target) == .approved { return .unchanged(.approved) }
        guard isCompleteRead(for: target) else { return .unverified }
        switch target {
        case let .project(projectID, root, registrationEpoch):
            return lookupProject(projectID: projectID, root: root, registrationEpoch: registrationEpoch)
        case let .workspace(workspaceID, fileID, root):
            return lookupWorkspace(workspaceID: workspaceID, fileID: fileID, root: root)
        }
    }

    private func lookupProject(
        projectID: String, root: String, registrationEpoch: String
    ) -> FolderApprovalLookup {
        guard Self.nonblank(projectID), FolderApprovalPath(root) != nil else { return .unverified }
        guard let owner = projects.first(where: { project in
            project.roots.contains { $0.utf8.elementsEqual(root.utf8) }
        }) else { return .absent }
        guard let currentID = owner.id,
              !duplicateProjectIDs.contains(Data(currentID.utf8)),
              let records = owner.recordIndex[Data(root.utf8)], records.count == 1,
              let currentEpoch = records[0].registrationEpoch
        else { return .unverified }
        let observed: FolderApprovalObservedState
        switch records[0].state {
        case "unapproved": observed = .unapproved
        case "approved": observed = .approved
        default: return .unverified
        }
        if !currentID.utf8.elementsEqual(projectID.utf8) { return .changed }
        if !currentEpoch.utf8.elementsEqual(registrationEpoch.utf8) { return .changed }
        return .unchanged(observed)
    }

    private func lookupWorkspace(
        workspaceID: String, fileID: String, root: String
    ) -> FolderApprovalLookup {
        guard Self.nonblank(workspaceID), Self.nonblank(fileID), FolderApprovalPath(root) != nil else { return .unverified }
        if let current = workspaces.first(where: { $0.id?.utf8.elementsEqual(workspaceID.utf8) == true }) {
            // A workspace that still exists but lost or changed its root is a
            // changed target, not proof that the captured write never landed.
            guard let currentRoot = current.root else { return .changed }
            guard let currentFile = current.fileID else { return .unverified }
            let observed: FolderApprovalObservedState
            switch workspaceStatus(current, root: currentRoot) {
            case .unapproved: observed = .unapproved
            case .approved: observed = .approved
            default: return .unverified
            }
            if !currentRoot.utf8.elementsEqual(root.utf8) { return .changed }
            if !currentFile.utf8.elementsEqual(fileID.utf8) { return .changed }
            return .unchanged(observed)
        }
        if let replacement = workspaces.first(where: { $0.root?.utf8.elementsEqual(root.utf8) == true }) {
            return workspaceStatus(replacement, root: root) == nil ? .unverified : .changed
        }
        return .absent
    }

    private func workspaceStatus(_ workspace: Workspace, root: String) -> FolderApprovalRow.Status? {
        guard let id = workspace.id, let fileID = workspace.fileID else { return nil }
        return currentStatus(for: .workspace(workspaceID: id, fileID: fileID, root: root))
    }

    private static func validRegistrationEpoch(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count == 32 && bytes.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    private static func nonblank(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
