import Foundation

// The words of a settings card, apart from the types that read the card.

extension ConfigPlanCard {
    /// Where a value comes from, in plain words.
    static func sourceWords(_ source: String) -> String? {
        switch source {
        case "default": String(localized: .Elicitations.sourceDefault)
        case "user": String(localized: .Elicitations.sourceYours)
        case "workspace": String(localized: .Elicitations.sourceWorkspace)
        case "project": String(localized: .Elicitations.sourceProject)
        default: nil
        }
    }

    /// When one change takes effect. A setting that could apply at once
    /// (`live`) waits when its module holds it for the module's own transition,
    /// such as a restart the same plan causes. The line then names that
    /// transition, so it agrees with "How it applies" further down.
    static func applyWords(for change: Change, in apply: Apply?, computer: String?) -> String? {
        if change.apply == "live",
           let module = apply?.modules.first(where: { $0.moduleID == change.moduleID }),
           module.deferredLiveFields.contains(change.path) {
            switch module.transition {
            case .moduleRestart: return applyWords("module_restart", computer: computer)
            case .nextStart: return applyWords("next_supervision", computer: computer)
            case .daemonRestart: return applyWords("daemon_restart", computer: computer)
            case .routeRebind: return applyWords("route_rebind", computer: computer)
            case .live: break
            }
        }
        return applyWords(change.apply, computer: computer)
    }

    /// When a change takes effect, in plain words. `computer` is the name
    /// the app shows for the computer that filed the card.
    static func applyWords(_ apply: String, computer: String?) -> String? {
        switch apply {
        case "live": String(localized: .Elicitations.appliesNow)
        case "module_restart": String(localized: .Elicitations.appliesModuleRestart)
        case "daemon_restart": String(localized: .Elicitations.appliesCore(computer: computer))
        case "next_supervision": String(localized: .Elicitations.appliesModuleNextStart)
        case "route_rebind": String(localized: .Elicitations.appliesModuleReconnects)
        // A setting that chats already open keep, and chats started after
        // the change pick up.
        case "new_sessions": String(localized: .Elicitations.appliesNewChats)
        default: nil
        }
    }

    /// A change's project as people know it: its name from the agents'
    /// project information, else the last part of its folder, and the bare
    /// id only when the app knows neither.
    @MainActor static func projectName(_ id: String, directory: AgentCreatureDirectory) -> String {
        // Several agents can carry the same project; it counts once.
        let known = Set(directory.projectsByAgentID.values.filter { $0.id == id })
        guard known.count == 1, let project = known.first else { return id }
        if let name = project.name?.trimmingCharacters(in: .whitespacesAndNewlines), isPlain(name, limit: idLimit) {
            return name
        }
        if let folder = project.roots?.first.flatMap({ ComputerPath($0).parts.last }).map(String.init),
           isPlain(folder, limit: idLimit) { return folder }
        return id
    }

    /// The line above the card, naming the computer it came from.
    static func fromLine(computer: String?) -> String { String(localized: .Elicitations.bellApprovalFrom(computer: computer)) }
    static func heading(computer: String?) -> String { String(localized: .Elicitations.settingsOn(computer: computer)) }

    /// The line a card that can't be approved here shows instead of
    /// Approve.
    static let declineOnlyLine = String(localized: .Elicitations.settingsDeclineOnly)
    static func noKeyLine(computer: String?) -> String {
        String(localized: .Elicitations.settingsNotSetUp(computer: computer))
    }
    static let unreadable = String(localized: .Elicitations.settingsUnreadable)
    /// The fixed sentence the system shows in the Face ID or passcode prompt.
    static let faceIDReason = String(localized: .Elicitations.promptSettings)
    static let changed = String(localized: .Elicitations.settingsRequestChanged)
    static let expired = String(localized: .Elicitations.settingsRequestExpired)
    /// The end of a card without an end of its own. It says nothing about the
    /// change, which the computer asks about again.
    static let endedUnanswered = String(localized: .Elicitations.settingsEndedUnanswered)
    static let cancelled = String(localized: .Elicitations.lineNothingApproved)
    static let keyFailed = String(localized: .Elicitations.settingsKeyFailed)
    static let notAccepted = String(localized: .Elicitations.settingsNotAccepted)
    /// A `statement_reused` refusal: the computer had already seen this
    /// signed approval, so nothing was recorded; a new approval signs again.
    static let statementReused = String(localized: .Elicitations.settingsApprovalReused)
    /// Shown in place of an id or path the phone can't show exactly.
    static let hiddenText = String(localized: .Elicitations.settingsTextHidden)
    static let notShownValue = String(localized: .Elicitations.settingsValueUnshown)
    static let approved = String(localized: .Elicitations.settingsApproved)
    static let declined = String(localized: .Elicitations.settingsDeclined)
    static let withdrawn = String(localized: .Elicitations.settingsWithdrawn)
    static let noLongerPending = String(localized: .Elicitations.requestNoLongerPending)

    /// Nothing is set, or the member isn't there. A text with these words is
    /// drawn in quotes, so the two can't be confused.
    static let notSet = Value.shown(String(localized: .Elicitations.settingsNotSet))
    static let hiddenValue = Value.shown(String(localized: .Elicitations.settingsHidden))
    static let sameHiddenValue = Value.shown(String(localized: .Elicitations.settingsHiddenSame))
    static let otherHiddenValue = Value.shown(String(localized: .Elicitations.settingsHiddenOther))

    static func words(_ value: Value) -> String {
        switch value {
        case let .shown(text), let .json(text): text
        case .notShown: notShownValue
        }
    }

    /// How the card stands, when it is no longer waiting for an answer here.
    @MainActor static func status(_ record: ElicitationRecord, store: ElicitationStore) -> String? {
        let current = store.records[record.id] ?? record
        guard current.round == record.round else { return nil }
        if current.state == "expired" { return current.expiresAtMs == nil ? endedUnanswered : expired }
        if current.isPending && store.configPlanExpired(current) { return expired }
        if current.state == "withdrawn" { return withdrawn }
        if current.state == "answered" {
            if current.answeredChoiceID == approveChoice { return approved }
            if current.answeredChoiceID == declineChoice { return declined }
            return noLongerPending
        }
        if store.isSettledElsewhere(record.id) { return noLongerPending }
        return nil
    }

    // MARK: The parts of the card

    /// One part of the card, under a small capital label.
    struct Block: Equatable, Sendable {
        let label: String
        let rows: [Row]
    }

    /// One item in a block: a name, then its lines.
    struct Row: Equatable, Sendable {
        let title: String?
        let lines: [Line]
        var accessibilityText: String? = nil
    }

    struct Line: Equatable, Sendable {
        enum Style: Equatable, Sendable {
            case value, detail, code
            case valuePair(old: Value, new: Value)
        }
        let text: String
        let style: Style
    }

    /// What reaches further than single settings. The card shows it before
    /// them.
    static func leadingBlocks(_ sections: Sections, computer: String?) -> [Block] {
        var blocks: [Block] = []
        if let replaced = sections.replaced {
            let name = moduleName(replaced.moduleID)
            let warning: LocalizedStringResource = name == ModuleNames.coreService
                ? .Elicitations.replacesUnreadableOwn(computer: computer) : .Elicitations.replacesUnreadable(part: name, computer: computer)
            blocks.append(Block(label: String(localized: .Elicitations.settingsUnreadableTitle), rows: [Row(title: nil, lines: [
                Line(text: String(localized: warning), style: .value),
            ] + (replaced.path.map { [Line(text: isPlain($0, limit: folderLimit) ? $0 : hiddenText, style: .code)] } ?? []))]))
        }
        if let level = sections.safetyLevel {
            blocks.append(Block(label: String(localized: .Elicitations.safetyTitle), rows: [Row(title: nil, lines: [
                Line(text: (level.old.map { "\($0.words) → " } ?? "") + level.new.words, style: .value),
            ])]))
        }
        return blocks
    }

    private static func fileRow(_ file: SettingsFile, project: (String) -> String, workspace: (String) -> String?) -> Row {
        let name = isPlain(file.file, limit: pathLimit) ? file.file : hiddenText
        let folder = isPlain(file.folder, limit: folderLimit) ? file.folder : hiddenText
        let place = switch file.scope {
        case .workspace: workspace(file.scopeID).map { String(localized: .Elicitations.settingsWorkspace(workspace: $0)) } ?? String(localized: .Elicitations.scopeWorkspace)
        case .project: String(localized: .Elicitations.settingsProject(
            project: isPlain(file.scopeID, limit: idLimit) ? project(file.scopeID) : hiddenText))
        }
        let text = switch file.operation {
        case .write: String(localized: .Elicitations.settingsFileChanges(file: name, folder: folder))
        case .adopt: String(localized: .Elicitations.settingsFileAccepts(file: name, folder: folder))
        case .removed: String(localized: .Elicitations.settingsFileGone(file: name, folder: folder))
        }
        return Row(title: moduleName(file.moduleID), lines: [Line(text: place, style: .detail), Line(text: text, style: .value)])
    }

    /// The blocks for every other typed section the plan carries, in the order
    /// the card shows them. `computer` names the computer; `project` gives a
    /// project's name from its id, and `workspace` a workspace's when it is
    /// known.
    static func sectionBlocks(_ sections: Sections, computer: String?,
                              project: (String) -> String, workspace: (String) -> String? = { _ in nil }) -> [Block] {
        var blocks: [Block] = []
        if let apply = sections.apply, apply.rollbackTo != nil || !apply.modules.isEmpty || apply.reviewReconciles {
            var rows: [Row] = []
            if let revision = apply.rollbackTo {
                rows.append(Row(title: nil, lines: [Line(text: String(localized: .Elicitations.settingsRollBack(number: revision)), style: .value)]))
            }
            for module in apply.modules {
                var lines = [Line(text: transitionWords(module.transition, computer: computer), style: .value)]
                if module.waitsForNextStart {
                    lines.append(Line(text: String(localized: .Elicitations.moduleWaitsForStart), style: .detail))
                }
                if module.waitsForDaemonRestart {
                    lines.append(Line(text: String(localized: .Elicitations.effectWaitsCore(computer: computer)), style: .detail))
                }
                if module.wholeGeneration {
                    lines.append(Line(text: String(localized: .Elicitations.moduleSettingsTogether), style: .detail))
                }
                if !module.deferredLiveFields.isEmpty {
                    lines.append(Line(text: String(localized: .Elicitations.settingsHeld(
                                          settings: module.deferredLiveFields.map(shownText).joined(separator: ", "))),
                                      style: .detail))
                }
                rows.append(Row(title: moduleName(module.moduleID), lines: lines))
            }
            if apply.reviewReconciles {
                rows.append(Row(title: nil, lines: [Line(
                    text: String(localized: .Elicitations.settingsModulesFollow),
                    style: .detail)]))
            }
            blocks.append(Block(label: String(localized: .Elicitations.settingsHowApplies), rows: rows))
        }
        if let programs = sections.apply?.rollbackPrograms, !programs.isEmpty {
            blocks.append(Block(label: String(localized: .Elicitations.rollbackProgramsTitle), rows: programs.map(rollbackProgramRow)))
        }
        if !sections.affectedProjects.isEmpty {
            let names = sections.affectedProjects.map { isPlain($0, limit: idLimit) ? project($0) : hiddenText }
            blocks.append(Block(label: String(localized: .Elicitations.settingsProjectsAffected),
                                rows: [Row(title: nil, lines: [Line(text: names.joined(separator: ", "), style: .value)])]))
        }
        if !sections.files.isEmpty {
            blocks.append(Block(label: String(localized: .Elicitations.settingsFilesTitle), rows: sections.files.map {
                fileRow($0, project: project, workspace: workspace)
            }))
        }
        if !sections.policyChanges.isEmpty {
            blocks.append(Block(label: String(localized: .Elicitations.settingsPermissionsTitle), rows: sections.policyChanges.map(policyRow)))
        }
        if !sections.launchManifests.isEmpty {
            blocks.append(Block(label: String(localized: .Elicitations.modulesStartTitle), rows: sections.launchManifests.map { manifest in
                var lines = manifest.programs.map { program in
                    Line(text: "\(shownText(program.input)): \(launchWords(program.old)) → \(launchWords(program.new))",
                         style: .code)
                }
                if manifest.programChangedSinceTarget {
                    lines.append(Line(text: String(localized: .Elicitations.startsChangedTarget), style: .value))
                }
                if manifest.programChangedSinceActive {
                    lines.append(Line(text: String(localized: .Elicitations.startsChangedActive), style: .value))
                }
                return Row(title: manifestTitle(manifest), lines: lines)
            }))
        }
        return blocks
    }

    /// The module, with where the way it starts comes from.
    private static func manifestTitle(_ manifest: LaunchManifest) -> String {
        let module = moduleName(manifest.moduleID)
        return switch manifest.origin {
        case "default": String(localized: .Elicitations.moduleStartDefault(module: module))
        case "user": String(localized: .Elicitations.moduleStartYours(module: module))
        case "workspace": String(localized: .Elicitations.moduleStartWorkspace(module: module))
        case "project": String(localized: .Elicitations.moduleStartProject(module: module))
        default: module
        }
    }

    static func transitionWords(_ transition: Transition, computer: String?) -> String {
        switch transition {
        case .live: String(localized: .Elicitations.appliesNow)
        case .moduleRestart: String(localized: .Elicitations.moduleRestarts)
        case .nextStart: String(localized: .Elicitations.appliesModuleNextStart)
        case .daemonRestart: String(localized: .Elicitations.effectCore(computer: computer))
        case .routeRebind: String(localized: .Elicitations.moduleReconnects)
        }
    }

    private static func rollbackProgramRow(_ row: RollbackProgram) -> Row {
        let title = "\(moduleName(row.moduleID)): \(shownText(row.input))"
        func approved(fullHash: Bool) -> String {
            String(localized: .Elicitations.rollbackApprovedThen(program: rollbackProgramWords(row.approvedThen, fullHash: fullHash)))
        }
        func current(fullHash: Bool) -> String {
            String(localized: .Elicitations.rollbackOnDisk(program: rollbackProgramWords(row.onDiskNow, fullHash: fullHash)))
        }
        var lines = [Line(text: approved(fullHash: false), style: .code), Line(text: current(fullHash: false), style: .code)]
        if case let .file(_, oldHash) = row.approvedThen, case let .file(_, newHash) = row.onDiskNow {
            lines.append(Line(text: oldHash == newHash
                              ? String(localized: .Elicitations.rollbackSameFile)
                              : String(localized: .Elicitations.rollbackOtherFile), style: .detail))
        }
        let spoken = [title, approved(fullHash: true), current(fullHash: true)] + lines.dropFirst(2).map(\.text)
        return Row(title: title, lines: lines, accessibilityText: spoken.joined(separator: "\n"))
    }

    private static func rollbackProgramWords(_ value: RollbackProgramValue, fullHash: Bool) -> String {
        switch value {
        case .absent: words(notSet)
        case .notShown: hiddenText
        case let .file(program, hash): "\(program) · \(fullHash ? hash : String(hash.prefix(12)))"
        }
    }

    private static func policyRow(_ change: PolicyChange) -> Row {
        switch change {
        case let .declaration(module, entries):
            return Row(title: String(localized: .Elicitations.modulePermissions(module: moduleName(module))), lines: entries.isEmpty
                ? [Line(text: String(localized: .Elicitations.modulePermissionsSame), style: .value)]
                : entries.map { entryLine($0, keyLimit: shortTextLimit) })
        case let .reviewedProgram(module, old, new):
            return Row(title: String(localized: .Elicitations.moduleApprovedProgram(module: moduleName(module))), lines: [
                Line(text: [old, new].map { $0.map(shownText) ?? String(localized: .Elicitations.moduleProgramNone) }.joined(separator: " → "), style: .code),
            ])
        case let .layerFile(module, layer, old, new):
            let layerName = isPlain(layer, limit: shortTextLimit) ? layer : hiddenText
            return Row(title: String(localized: .Elicitations.moduleSettingsFile(module: moduleName(module), layer: layerName)), lines: [
                Line(text: "\(fileWords(old, isNew: false)) → \(fileWords(new, isNew: true))", style: .value),
                Line(text: String(localized: .Elicitations.policySame), style: .detail),
            ])
        case let .ownSettings(entries):
            let title = String(localized: .Elicitations.policyOwn)
            guard let entries else {
                return Row(title: title, lines: [
                    Line(text: String(localized: .Elicitations.policyHidden), style: .value),
                ])
            }
            guard !entries.isEmpty else {
                return Row(title: title, lines: [Line(text: String(localized: .Elicitations.policyOnlyComments), style: .value)])
            }
            return Row(title: title, lines: entries.map(ownSettingLine)
                + [Line(text: String(localized: .Elicitations.policyRestSame), style: .detail)])
        }
    }

    private static func ownSettingLine(_ entry: Entry) -> Line {
        let key = isPlain(entry.key, limit: pathLimit) ? entry.key : hiddenText
        /// Nil for a value that the computer hides, which has a sentence of its own.
        func shown(_ value: Value) -> String? { value == hiddenValue ? nil : words(value) }
        if case .shown = entry.new, entry.old == notSet {
            return Line(text: String(localized: .Elicitations.memberAdded(name: key, value: shown(entry.new))), style: .value)
        }
        if case .shown = entry.old, entry.new == notSet {
            return Line(text: String(localized: .Elicitations.memberRemoved(name: key, value: shown(entry.old))), style: .value)
        }
        return entryLine(entry, keyLimit: pathLimit)
    }

    private static func entryLine(_ entry: Entry, keyLimit: Int) -> Line {
        let key = isPlain(entry.key, limit: keyLimit) ? entry.key : hiddenText
        if entry.old.isBoxed || entry.new.isBoxed {
            return Line(text: key, style: .valuePair(old: entry.old, new: entry.new))
        }
        return Line(text: "\(key): \(words(entry.old)) → \(words(entry.new))", style: .value)
    }

    private static func fileWords(_ state: FileState, isNew: Bool) -> String {
        switch state {
        case .absent: String(localized: isNew ? .Elicitations.moduleFileRemoved : .Elicitations.moduleFileAbsent)
        case let .file(bytes, sha256):
            String(localized: .Elicitations.moduleFileSize(size: String(bytes), code: String(sha256.prefix(8)), count: Int(clamping: bytes)))
        }
    }

    private static func launchWords(_ launch: Launch?) -> String {
        guard let launch else { return words(notSet) }
        guard isToken(launch.program), launch.arguments.allSatisfy(isToken) else { return hiddenText }
        return ([launch.program] + launch.arguments).joined(separator: " ")
    }

    /// A module's name as the app shows it, or the line for an id that
    /// isn't plain.
    static func moduleName(_ id: String) -> String {
        isPlain(id, limit: idLimit) ? ModuleNames.name(for: id) : hiddenText
    }

    /// Text shown as it is when plain, else the hidden line.
    private static func shownText(_ text: String) -> String {
        isPlain(text, limit: pathLimit) ? text : hiddenText
    }
}

extension ConfigPlanCard.SafetyLevel {
    var words: String {
        switch self {
        case .open: String(localized: .Elicitations.safetyLevelOpen)
        case .balanced: String(localized: .Elicitations.safetyLevelBalanced)
        case .careful: String(localized: .Elicitations.safetyLevelCareful)
        case .locked: String(localized: .Elicitations.safetyLevelLocked)
        case .custom: String(localized: .Elicitations.safetyLevelCustom)
        }
    }
}

extension ConfigPlanTexts {
    static let loosens = String(localized: .Elicitations.settingsLoosensProtection)
    static let exactValues = String(localized: .Elicitations.settingsExactValues)
}
