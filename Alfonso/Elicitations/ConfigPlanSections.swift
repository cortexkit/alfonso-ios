import Foundation

/// The typed sections of a `config_plan` card besides its setting changes
/// (Cingulate's typed config-plan samples): when and how the change applies,
/// the projects it touches, permission and program changes, and how modules
/// start.
///
/// Each section is read strictly, with the exact members and the list caps
/// Cingulate files them with. A section that is present but can't be read
/// that way is dropped and marks the plan unreadable (`sectionsUnreadable`),
/// which leaves the card Decline-only: the phone never approves a change it
/// can't show.
extension ConfigPlanCard {
    /// The most rows in any section list, and in a module's held fields.
    static let listCap = 64
    /// The most programs in one module's launch manifest.
    static let programCap = 16
    /// The most arguments shown for one program.
    static let argumentCap = 16
    /// The longest folder or file path shown, in Unicode scalars.
    static let folderLimit = 1_024
    /// The most keys shown for one permission declaration.
    static let declarationKeyCap = 32

    /// When and how the change takes effect. Nil on a plan from before this
    /// summary existed, which can only be declined.
    struct Apply: Equatable, Sendable {
        /// The revision a rollback returns to; nil for an ordinary change.
        let rollbackTo: String?
        let modules: [ModuleApply]
        /// Whether the computer applies the new module entries to its
        /// supervisors afterwards, so modules may start, stop or restart.
        let reviewReconciles: Bool
        var rollbackPrograms: [RollbackProgram] = []
    }

    enum Transition: String, Equatable, Sendable {
        case live
        case moduleRestart = "module_restart"
        case nextStart = "next_start"
        case daemonRestart = "daemon_restart"
        case routeRebind = "route_rebind"
    }

    struct ModuleApply: Equatable, Sendable {
        let moduleID: String
        let transition: Transition
        let wholeGeneration: Bool
        let waitsForNextStart: Bool
        let waitsForDaemonRestart: Bool
        /// Setting paths that would apply at once but wait for the
        /// transition.
        let deferredLiveFields: [String]
    }

    enum PolicyChange: Equatable, Sendable {
        /// A module's declared permissions, key by key.
        case declaration(moduleID: String, entries: [Entry])
        /// The program a module was reviewed to run; nil is none.
        case reviewedProgram(moduleID: String, old: String?, new: String?)
        /// A settings file that changed without changing any setting.
        case layerFile(moduleID: String, layer: String, old: FileState, new: FileState)
        /// The core service's own settings file, as the members that differ.
        /// Nil when the computer hides the contents: the phone can't show the
        /// change then, so a card carrying it is Decline-only.
        case ownSettings([Entry]?)
    }

    /// The level that sets how much modules may do without asking. It changes
    /// many modules at once. `custom` describes settings that match no level,
    /// so a plan can leave it but never choose it.
    enum SafetyLevel: String, Equatable, Sendable {
        case open, balanced, careful, locked, custom
        var words: String { rawValue.capitalized }
    }

    struct SafetyLevelChange: Equatable, Sendable {
        /// Nil when the computer doesn't say which level it had.
        let old: SafetyLevel?
        let new: SafetyLevel
    }

    /// A workspace's or project's settings file that approving accepts.
    struct SettingsFile: Equatable, Sendable {
        /// The computer writes the change itself, or accepts what somebody
        /// did to the file by hand: changed it, or deleted it.
        enum Operation: String, Equatable, Sendable { case write, adopt, removed }
        enum Scope: String, Equatable, Sendable { case workspace, project }
        let moduleID: String
        let operation: Operation
        let scope: Scope
        let scopeID: String
        let folder: String
        let file: String
    }

    /// A module's settings file that couldn't be read and that approving
    /// replaces completely. The service's own reason isn't kept, because the
    /// card never shows a service's text.
    struct ReplacedSettings: Equatable, Sendable {
        let moduleID: String
        let path: String?
    }

    /// One permission key's old and new value.
    struct Entry: Equatable, Sendable {
        let key: String
        let old: Value
        let new: Value
    }

    enum FileState: Equatable, Sendable {
        case absent
        case file(bytes: UInt64, sha256: String)
    }

    struct LaunchManifest: Equatable, Sendable {
        let moduleID: String
        let origin: String?
        let programs: [ProgramChange]
        var programChangedSinceTarget = false
        var programChangedSinceActive = false
    }

    struct RollbackProgram: Equatable, Sendable {
        let moduleID: String
        let input: String
        let approvedThen: RollbackProgramValue
        let onDiskNow: RollbackProgramValue
    }

    /// Keep the full digest for comparison and VoiceOver, even though the
    /// visible row uses a short digest to stay readable.
    enum RollbackProgramValue: Equatable, Sendable {
        case absent
        case file(program: String, sha256: String)
        case notShown
    }

    struct ProgramChange: Equatable, Sendable {
        let input: String
        let old: Launch?
        let new: Launch?
    }

    /// A program and its arguments.
    struct Launch: Equatable, Sendable {
        let program: String
        let arguments: [String]
    }

    /// The typed sections as read from a plan body.
    struct Sections: Equatable, Sendable {
        var apply: Apply?
        var affectedProjects: [String] = []
        var policyChanges: [PolicyChange] = []
        var launchManifests: [LaunchManifest] = []
        var files: [SettingsFile] = []
        var safetyLevel: SafetyLevelChange?
        var replaced: ReplacedSettings?
        /// Whether a section was present but couldn't be read strictly.
        var unreadable = false
    }

    static func sections(of body: [String: Any]) -> Sections {
        var sections = Sections()
        if let raw = body["apply"] {
            sections.apply = apply(raw)
            if sections.apply == nil { sections.unreadable = true }
        }
        if let raw = body["affected_projects"] {
            if let projects = strings(raw, cap: listCap), Set(projects).count == projects.count {
                sections.affectedProjects = projects
            } else {
                sections.unreadable = true
            }
        }
        if let raw = body["policy_changes"] {
            if let rows = list(raw, cap: listCap)?.map(policyChange), rows.allSatisfy({ $0 != nil }) {
                sections.policyChanges = rows.compactMap { $0 }
            } else {
                sections.unreadable = true
            }
        }
        if let raw = body["launch_manifests"] {
            if let rows = list(raw, cap: listCap)?.map(launchManifest), rows.allSatisfy({ $0 != nil }),
               Set(rows.compactMap { $0?.moduleID }).count == rows.count {
                sections.launchManifests = rows.compactMap { $0 }
            } else {
                sections.unreadable = true
            }
        }
        if let raw = body["files"] {
            if let rows = list(raw, cap: listCap)?.map(settingsFile), rows.allSatisfy({ $0 != nil }) {
                sections.files = rows.compactMap { $0 }
            } else {
                sections.unreadable = true
            }
        }
        if let raw = body["safety_level"] {
            sections.safetyLevel = safetyLevel(raw)
            if sections.safetyLevel == nil { sections.unreadable = true }
        }
        if let raw = body["replaces_unreadable_settings"] {
            sections.replaced = replacedSettings(raw)
            if sections.replaced == nil { sections.unreadable = true }
        }
        return sections
    }

    private static func settingsFile(_ raw: Any) -> SettingsFile? {
        guard let row = raw as? [String: Any],
              Set(row.keys) == ["module_id", "operation", "scope", "scope_id", "folder", "file"],
              let module = row["module_id"] as? String, !module.isEmpty,
              let operation = (row["operation"] as? String).flatMap(SettingsFile.Operation.init(rawValue:)),
              let scope = (row["scope"] as? String).flatMap(SettingsFile.Scope.init(rawValue:)),
              let id = row["scope_id"] as? String, !id.isEmpty,
              let folder = row["folder"] as? String, !folder.isEmpty,
              let file = row["file"] as? String, !file.isEmpty else { return nil }
        return SettingsFile(moduleID: module, operation: operation, scope: scope, scopeID: id, folder: folder, file: file)
    }

    private static func safetyLevel(_ raw: Any) -> SafetyLevelChange? {
        guard let levels = raw as? [String: Any], Set(levels.keys) == ["old", "new"],
              let new = (levels["new"] as? String).flatMap(SafetyLevel.init(rawValue:)), new != .custom else { return nil }
        if levels["old"] is NSNull { return SafetyLevelChange(old: nil, new: new) }
        guard let old = (levels["old"] as? String).flatMap(SafetyLevel.init(rawValue:)) else { return nil }
        return SafetyLevelChange(old: old, new: new)
    }

    private static func replacedSettings(_ raw: Any) -> ReplacedSettings? {
        guard let row = raw as? [String: Any], Set(row.keys).isSubset(of: ["module_id", "message", "path"]),
              let module = row["module_id"] as? String, !module.isEmpty, row["message"] is String,
              row["path"] == nil || (row["path"] as? String).map({ !$0.isEmpty }) == true else { return nil }
        return ReplacedSettings(moduleID: module, path: row["path"] as? String)
    }

    private static func apply(_ raw: Any) -> Apply? {
        guard let body = raw as? [String: Any],
              Set(body.keys).isSubset(of: ["operation", "rollback_to", "modules", "review", "rollback_programs"]),
              let operation = body["operation"] as? String,
              let rows = list(body["modules"], cap: listCap) else { return nil }
        let rollbackTo: String?
        switch (operation, body["rollback_to"]) {
        case ("change", is NSNull): rollbackTo = nil
        case let ("rollback", revision as String) where isDecimal(revision): rollbackTo = revision
        default: return nil
        }
        let reconciles: Bool
        switch body["review"] {
        case is NSNull: reconciles = false
        case let review as [String: Any]:
            guard Set(review.keys) == ["supervisor_reconcile"], flag(review["supervisor_reconcile"]) == true
            else { return nil }
            reconciles = true
        default: return nil
        }
        var modules: [ModuleApply] = []
        for row in rows {
            guard let module = row as? [String: Any],
                  Set(module.keys) == ["module_id", "transition", "whole_generation", "waits_for_next_start",
                                       "waits_for_daemon_restart", "deferred_live_fields", "explanation"],
                  let id = module["module_id"] as? String, !id.isEmpty,
                  let transition = (module["transition"] as? String).flatMap(Transition.init(rawValue:)),
                  let whole = flag(module["whole_generation"]),
                  let nextStart = flag(module["waits_for_next_start"]),
                  let daemon = flag(module["waits_for_daemon_restart"]),
                  let deferred = strings(module["deferred_live_fields"], cap: listCap),
                  // Server prose, never shown; read only to keep the members exact.
                  module["explanation"] is String,
                  !modules.contains(where: { $0.moduleID == id }) else { return nil }
            modules.append(ModuleApply(moduleID: id, transition: transition, wholeGeneration: whole,
                                       waitsForNextStart: nextStart, waitsForDaemonRestart: daemon,
                                       deferredLiveFields: deferred))
        }
        var rollbackPrograms: [RollbackProgram] = []
        if let raw = body["rollback_programs"] {
            guard rollbackTo != nil, let rows = list(raw, cap: listCap) else { return nil }
            for raw in rows {
                guard let row = raw as? [String: Any],
                      Set(row.keys) == ["module_id", "input", "approved_then", "on_disk_now"],
                      let module = row["module_id"] as? String, !module.isEmpty,
                      let input = row["input"] as? String, !input.isEmpty,
                      let approved = rollbackProgramValue(row["approved_then"]),
                      let current = rollbackProgramValue(row["on_disk_now"]) else { return nil }
                rollbackPrograms.append(RollbackProgram(moduleID: module, input: input,
                                                        approvedThen: approved, onDiskNow: current))
            }
        }
        return Apply(rollbackTo: rollbackTo, modules: modules, reviewReconciles: reconciles,
                     rollbackPrograms: rollbackPrograms)
    }

    /// Rollback values are arbitrary bounded JSON on the wire. Only a null
    /// or an exact program/file identity can be shown without hiding meaning.
    private static func rollbackProgramValue(_ raw: Any?) -> RollbackProgramValue? {
        guard let raw, let data = try? JSONSerialization.data(withJSONObject: raw,
              options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]), data.count <= 4_096 else { return nil }
        if raw is NSNull { return .absent }
        guard let object = raw as? [String: Any], Set(object.keys) == ["program", "sha256"],
              let program = object["program"] as? String, isToken(program),
              let hash = object["sha256"] as? String, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return .notShown }
        return .file(program: program, sha256: hash)
    }

    private static func policyChange(_ raw: Any) -> PolicyChange? {
        guard let row = raw as? [String: Any],
              Set(row.keys).isSubset(of: ["kind", "module_id", "layer", "old", "new", "reason"]),
              row.keys.contains("old"), row.keys.contains("new"),
              let kind = row["kind"] as? String,
              row["reason"] == nil || row["reason"] is String else { return nil }
        let module = row["module_id"] as? String
        guard row["module_id"] == nil || (module.map { !$0.isEmpty } ?? false) else { return nil }
        guard kind == "layer_file" || row["layer"] == nil else { return nil }
        switch kind {
        case "declaration":
            guard let module, let entries = declaration(old: row["old"], new: row["new"]),
                  // Without entries, only two empty objects say that no value differs.
                  !entries.isEmpty || row["old"] is NSDictionary && row["new"] is NSDictionary else { return nil }
            return .declaration(moduleID: module, entries: entries)
        case "reviewed_program":
            guard let module, let old = optionalText(row["old"]), let new = optionalText(row["new"]) else { return nil }
            return .reviewedProgram(moduleID: module, old: old, new: new)
        case "layer_file":
            guard let module, let layer = row["layer"] as? String, !layer.isEmpty, row["reason"] == nil,
                  let old = fileState(row["old"]), let new = fileState(row["new"]) else { return nil }
            return .layerFile(moduleID: module, layer: layer, old: old, new: new)
        case "subc_jsonc":
            guard row["module_id"] == nil else { return nil }
            return .ownSettings(ownSettings(old: row["old"], new: row["new"]))
        default:
            return nil
        }
    }

    /// A declaration's keys, from old and new values that are each null or an
    /// object. A value the phone can't show reads as `.notShown`.
    private static func declaration(old: Any?, new: Any?) -> [Entry]? {
        func object(_ raw: Any?) -> [[UInt16]: Any]? {
            if raw is NSNull { return [:] }
            guard let object = raw as? NSDictionary, object.count <= declarationKeyCap,
                  let entries = objectEntries(object) else { return nil }
            return declarationValues(entries)
        }
        guard let before = object(old), let after = object(new) else { return nil }
        let keys = Set(before.keys).union(after.keys)
        guard keys.count <= declarationKeyCap else { return nil }
        var spellings: Set<String> = []
        var ambiguous: Set<String> = []
        let named = keys.map { ($0, String(decoding: $0, as: UTF16.self)) }
        for (_, spelling) in named where !spellings.insert(spelling).inserted { ambiguous.insert(spelling) }
        return named.sorted { $0.0.lexicographicallyPrecedes($1.0) }.map { rawKey, key in
            let indistinguishable = ambiguous.contains(key)
            let shown = values(old: before[rawKey], new: after[rawKey]) { raw in
                raw.map { indistinguishable ? .notShown : entryValue($0) } ?? absent
            }
            return Entry(key: key, old: shown.old, new: shown.new)
        }
    }

    /// A member's value. Unlike a setting, a member can be there and be null.
    private static func entryValue(_ raw: Any) -> Value { raw is NSNull ? .shown("null") : value(raw) }

    /// What differs between two versions of the core service's settings file,
    /// each member named by its path, such as `modules.example.program`. Nil
    /// when the computer hides part of it without saying whether that part
    /// changed, or when the card can't list or name everything that differs.
    private static func ownSettings(old: Any?, new: Any?) -> [Entry]? {
        guard let old = old as? NSDictionary, let new = new as? NSDictionary,
              old["redacted"] == nil, new["redacted"] == nil, !hidesContent(old), !hidesContent(new) else { return nil }
        // Equal as written. Foundation's own comparison takes `true` and `1`
        // for the same number and would leave such a change off the card.
        func written(_ raw: Any?) -> Data? {
            raw.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys]) }
        }
        var found: [Entry] = []
        // False when the two objects have a member that no path can name.
        func compare(_ old: NSDictionary, _ new: NSDictionary, under path: String) -> Bool {
            guard let left = objectEntries(old), let right = objectEntries(new),
                  (left + right).allSatisfy({ !$0.key.contains(".") && isPlain($0.key, limit: shortTextLimit) }),
                  let before = declarationValues(left), let after = declarationValues(right) else { return false }
            for key in Set(before.keys).union(after.keys).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                let (old, new) = (before[key], after[key])
                guard written(old) != written(new) else { continue }
                let name = path + String(decoding: key, as: UTF16.self)
                if let old = old as? NSDictionary, let new = new as? NSDictionary, old["redacted"] == nil, new["redacted"] == nil,
                   compare(old, new, under: name + ".") { continue }
                let shown = values(old: old, new: new) { raw in raw.map(entryValue) ?? absent }
                found.append(Entry(key: name, old: shown.old, new: shown.new))
            }
            return true
        }
        guard compare(old, new, under: ""), found.count <= listCap else { return nil }
        return found
    }

    static func declarationValues(_ entries: [(key: String, value: Any)]) -> [[UInt16]: Any]? {
        var values: [[UInt16]: Any] = [:]
        for (key, value) in entries {
            guard values.updateValue(value, forKey: Array(key.utf16)) == nil else { return nil }
        }
        return values
    }

    private static func fileState(_ raw: Any?) -> FileState? {
        guard let object = raw as? [String: Any] else { return nil }
        if Set(object.keys) == ["absent"], flag(object["absent"]) == true { return .absent }
        guard Set(object.keys) == ["sha256", "bytes"],
              let hash = object["sha256"] as? String, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }),
              let bytes = object["bytes"] as? NSNumber, CFGetTypeID(bytes) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(bytes), bytes.int64Value >= 0 else { return nil }
        return .file(bytes: bytes.uint64Value, sha256: hash)
    }

    private static func launchManifest(_ raw: Any) -> LaunchManifest? {
        guard let row = raw as? [String: Any],
              Set(row.keys).isSubset(of: ["module_id", "origin", "programs", "program_changed_since_target", "program_changed_since_active"]),
              let module = row["module_id"] as? String, !module.isEmpty,
              row["origin"] == nil || (row["origin"] as? String).map({ !$0.isEmpty }) == true,
              let programs = list(row["programs"], cap: programCap),
              row["program_changed_since_target"] == nil || flag(row["program_changed_since_target"]) == true,
              row["program_changed_since_active"] == nil || flag(row["program_changed_since_active"]) == true else { return nil }
        let target = row["program_changed_since_target"] != nil
        let active = row["program_changed_since_active"] != nil
        guard !programs.isEmpty || target || active else { return nil }
        var changes: [ProgramChange] = []
        for raw in programs {
            guard let program = raw as? [String: Any], Set(program.keys) == ["input", "old", "new"],
                  let input = program["input"] as? String, !input.isEmpty,
                  let old = launch(program["old"]), let new = launch(program["new"]) else { return nil }
            changes.append(ProgramChange(input: input, old: old, new: new))
        }
        return LaunchManifest(moduleID: module, origin: row["origin"] as? String, programs: changes,
                              programChangedSinceTarget: target, programChangedSinceActive: active)
    }

    /// A launch value: null, or exactly `{program, args}`. The outer optional
    /// is nil when the value can't be read; the inner one is nil for null.
    private static func launch(_ raw: Any?) -> Launch?? {
        if raw is NSNull { return .some(nil) }
        guard let object = raw as? [String: Any], Set(object.keys) == ["program", "args"],
              let program = object["program"] as? String, !program.isEmpty,
              let arguments = strings(object["args"], cap: argumentCap) else { return nil }
        return .some(Launch(program: program, arguments: arguments))
    }

    // MARK: Reading helpers

    private static func list(_ raw: Any?, cap: Int) -> [Any]? {
        guard let rows = raw as? [Any], rows.count <= cap else { return nil }
        return rows
    }

    private static func strings(_ raw: Any?, cap: Int) -> [String]? {
        guard let rows = list(raw, cap: cap) else { return nil }
        let texts = rows.compactMap { $0 as? String }
        guard texts.count == rows.count, texts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return texts
    }

    /// Null or non-empty text. The outer optional is nil when the value
    /// can't be read; the inner one is nil for null.
    private static func optionalText(_ raw: Any?) -> String?? {
        if raw is NSNull { return .some(nil) }
        guard let text = raw as? String, !text.isEmpty else { return nil }
        return .some(text)
    }

    /// A JSON boolean, and never a number that reads as one.
    private static func flag(_ raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func isDecimal(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }

    // MARK: Whether every section can be shown

    /// Whether the sections can all be shown in plain words. A missing apply
    /// summary, an unreadable section, a hidden settings file, or any text
    /// that isn't plain leaves the card Decline-only.
    static func isFullyShown(_ sections: Sections) -> Bool {
        guard let apply = sections.apply, !sections.unreadable else { return false }
        let modulesShown = apply.modules.allSatisfy { module in
            isPlain(module.moduleID, limit: idLimit)
                && module.deferredLiveFields.allSatisfy { isPlain($0, limit: pathLimit) }
        }
        let projectsShown = sections.affectedProjects.allSatisfy { isPlain($0, limit: idLimit) }
        let policyShown = sections.policyChanges.allSatisfy { change in
            switch change {
            case let .declaration(module, entries):
                return isPlain(module, limit: idLimit) && entries.allSatisfy {
                    isPlain($0.key, limit: shortTextLimit) && $0.old != .notShown && $0.new != .notShown
                }
            case let .reviewedProgram(module, old, new):
                return isPlain(module, limit: idLimit) && [old, new].allSatisfy { $0.map(isToken) ?? true }
            case let .layerFile(module, layer, _, _):
                return isPlain(module, limit: idLimit) && isPlain(layer, limit: shortTextLimit)
            case let .ownSettings(entries):
                return entries?.allSatisfy {
                    isPlain($0.key, limit: pathLimit) && $0.old != .notShown && $0.new != .notShown
                } ?? false
            }
        }
        let launchShown = sections.launchManifests.allSatisfy { manifest in
            isPlain(manifest.moduleID, limit: idLimit) && (manifest.origin.map { sourceWords($0) != nil } ?? true)
                && manifest.programs.allSatisfy { program in
                    isToken(program.input) && [program.old, program.new].allSatisfy { launch in
                        launch.map { isToken($0.program) && $0.arguments.allSatisfy(isToken) } ?? true
                    }
                }
        }
        let rollbackShown = apply.rollbackPrograms.allSatisfy {
            isPlain($0.moduleID, limit: idLimit) && isToken($0.input)
                && $0.approvedThen != .notShown && $0.onDiskNow != .notShown
        }
        let filesShown = sections.files.allSatisfy {
            isPlain($0.moduleID, limit: idLimit) && isPlain($0.scopeID, limit: idLimit)
                && isPlain($0.folder, limit: folderLimit) && isPlain($0.file, limit: pathLimit)
        }
        let replacedShown = sections.replaced.map {
            isPlain($0.moduleID, limit: idLimit) && ($0.path.map { isPlain($0, limit: folderLimit) } ?? true)
        } ?? true
        return modulesShown && projectsShown && policyShown && launchShown && rollbackShown && filesShown && replacedShown
    }

    /// Whether a program path or argument can be shown in a command line
    /// without being misread: plain, and with no spaces, since the parts are
    /// shown joined by spaces.
    static func isToken(_ text: String) -> Bool {
        isPlain(text, limit: pathLimit) && !text.unicodeScalars.contains { $0.properties.isWhitespace }
    }

    /// Whether the plan changes anything at all: a setting, a permission or
    /// program, or a module's launch.
    static func hasRows(_ plan: Plan) -> Bool {
        !plan.changes.isEmpty || !plan.sections.policyChanges.isEmpty
            || !plan.sections.launchManifests.isEmpty || !plan.sections.files.isEmpty
            || plan.sections.safetyLevel != nil || plan.sections.replaced != nil
    }
}

// MARK: Words

extension ConfigPlanCard {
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
    static func leadingBlocks(_ sections: Sections, computer: String) -> [Block] {
        var blocks: [Block] = []
        if let replaced = sections.replaced {
            let name = moduleName(replaced.moduleID)
            let settings = name == ModuleNames.coreService ? "CortexKit's own settings" : "The settings of \(name)"
            blocks.append(Block(label: "Settings that can't be read", rows: [Row(title: nil, lines: [
                Line(text: "\(settings) on \(computer) can't be read. Approving replaces them completely.", style: .value),
            ] + (replaced.path.map { [Line(text: isPlain($0, limit: folderLimit) ? $0 : hiddenText, style: .code)] } ?? []))]))
        }
        if let level = sections.safetyLevel {
            blocks.append(Block(label: "Safety level", rows: [Row(title: nil, lines: [
                Line(text: (level.old.map { "\($0.words) → " } ?? "") + level.new.words, style: .value),
            ])]))
        }
        return blocks
    }

    private static func fileRow(_ file: SettingsFile, project: (String) -> String, workspace: (String) -> String?) -> Row {
        let name = isPlain(file.file, limit: pathLimit) ? file.file : hiddenText
        let folder = isPlain(file.folder, limit: folderLimit) ? file.folder : hiddenText
        let place = switch file.scope {
        case .workspace: workspace(file.scopeID).map { "Workspace: \($0)" } ?? "Workspace"
        case .project: "Project: \(isPlain(file.scopeID, limit: idLimit) ? project(file.scopeID) : hiddenText)"
        }
        let text = switch file.operation {
        case .write: "Changes \(name) in \(folder)"
        case .adopt: "Accepts \(name) in \(folder) as it was changed by hand"
        case .removed: "Accepts that \(name) is gone from \(folder)"
        }
        return Row(title: moduleName(file.moduleID), lines: [Line(text: place, style: .detail), Line(text: text, style: .value)])
    }

    /// The blocks for every other typed section the plan carries, in the order
    /// the card shows them. `computer` names the computer; `project` gives a
    /// project's name from its id, and `workspace` a workspace's when it is
    /// known.
    static func sectionBlocks(_ sections: Sections, computer: String,
                              project: (String) -> String, workspace: (String) -> String? = { _ in nil }) -> [Block] {
        var blocks: [Block] = []
        if let apply = sections.apply, apply.rollbackTo != nil || !apply.modules.isEmpty || apply.reviewReconciles {
            var rows: [Row] = []
            if let revision = apply.rollbackTo {
                rows.append(Row(title: nil, lines: [Line(text: "Rolls the settings back to revision \(revision).", style: .value)]))
            }
            for module in apply.modules {
                var lines = [Line(text: transitionWords(module.transition, computer: computer), style: .value)]
                if module.waitsForNextStart {
                    lines.append(Line(text: "The module isn't running, so this waits until it starts.", style: .detail))
                }
                if module.waitsForDaemonRestart {
                    lines.append(Line(text: "Waits until CortexKit restarts on \(computer).", style: .detail))
                }
                if module.wholeGeneration {
                    lines.append(Line(text: "All of the module's new settings take effect together.", style: .detail))
                }
                if !module.deferredLiveFields.isEmpty {
                    lines.append(Line(text: "Held until then: \(module.deferredLiveFields.map(shownText).joined(separator: ", "))",
                                      style: .detail))
                }
                rows.append(Row(title: moduleName(module.moduleID), lines: lines))
            }
            if apply.reviewReconciles {
                rows.append(Row(title: nil, lines: [Line(
                    text: "Afterwards, the computer applies the new module settings. Modules may start, stop or restart to match them.",
                    style: .detail)]))
            }
            blocks.append(Block(label: "How it applies", rows: rows))
        }
        if let programs = sections.apply?.rollbackPrograms, !programs.isEmpty {
            blocks.append(Block(label: "Programs on rollback", rows: programs.map(rollbackProgramRow)))
        }
        if !sections.affectedProjects.isEmpty {
            let names = sections.affectedProjects.map { isPlain($0, limit: idLimit) ? project($0) : hiddenText }
            blocks.append(Block(label: "Projects affected",
                                rows: [Row(title: nil, lines: [Line(text: names.joined(separator: ", "), style: .value)])]))
        }
        if !sections.files.isEmpty {
            blocks.append(Block(label: "Settings files", rows: sections.files.map {
                fileRow($0, project: project, workspace: workspace)
            }))
        }
        if !sections.policyChanges.isEmpty {
            blocks.append(Block(label: "Permissions and programs", rows: sections.policyChanges.map(policyRow)))
        }
        if !sections.launchManifests.isEmpty {
            blocks.append(Block(label: "How modules start", rows: sections.launchManifests.map { manifest in
                let origin = manifest.origin.flatMap(sourceWords).map { ", from \($0)" } ?? ""
                var lines = manifest.programs.map { program in
                    Line(text: "\(shownText(program.input)): \(launchWords(program.old)) → \(launchWords(program.new))",
                         style: .code)
                }
                if manifest.programChangedSinceTarget {
                    lines.append(Line(text: "Its program changed since that version. It restarts on the program now on disk.", style: .value))
                }
                if manifest.programChangedSinceActive {
                    lines.append(Line(text: "It is running an older program. It restarts on this plan's program.", style: .value))
                }
                return Row(title: moduleName(manifest.moduleID) + origin, lines: lines)
            }))
        }
        return blocks
    }

    static func transitionWords(_ transition: Transition, computer: String) -> String {
        switch transition {
        case .live: "Applies right away"
        case .moduleRestart: "Restarts the module"
        case .nextStart: "Applies the next time the module starts"
        case .daemonRestart: "Restarts CortexKit on \(computer)"
        case .routeRebind: "This module's open connections close and reopen under the new settings."
        }
    }

    private static func rollbackProgramRow(_ row: RollbackProgram) -> Row {
        let title = "\(moduleName(row.moduleID)): \(shownText(row.input))"
        let approved = "Approved then: "
        let current = "On disk now: "
        var lines = [Line(text: approved + rollbackProgramWords(row.approvedThen), style: .code),
                     Line(text: current + rollbackProgramWords(row.onDiskNow), style: .code)]
        if case let .file(_, oldHash) = row.approvedThen, case let .file(_, newHash) = row.onDiskNow {
            lines.append(Line(text: oldHash == newHash
                              ? "The file on disk is the one approved then."
                              : "The file on disk differs from the one approved then.", style: .detail))
        }
        let spoken = [title, approved + rollbackProgramWords(row.approvedThen, fullHash: true),
                      current + rollbackProgramWords(row.onDiskNow, fullHash: true)]
            + lines.dropFirst(2).map(\.text)
        return Row(title: title, lines: lines, accessibilityText: spoken.joined(separator: "\n"))
    }

    private static func rollbackProgramWords(_ value: RollbackProgramValue, fullHash: Bool = false) -> String {
        switch value {
        case .absent: "not set"
        case .notShown: hiddenText
        case let .file(program, hash): "\(program) · \(fullHash ? hash : String(hash.prefix(12)))"
        }
    }

    private static func policyRow(_ change: PolicyChange) -> Row {
        switch change {
        case let .declaration(module, entries):
            return Row(title: "\(moduleName(module)) permissions", lines: entries.isEmpty
                ? [Line(text: "No value in it changes.", style: .value)]
                : entries.map { entryLine($0, keyLimit: shortTextLimit) })
        case let .reviewedProgram(module, old, new):
            return Row(title: "\(moduleName(module)) approved program", lines: [
                Line(text: "\(old.map(shownText) ?? "none") → \(new.map(shownText) ?? "none")", style: .code),
            ])
        case let .layerFile(module, layer, old, new):
            let layerName = isPlain(layer, limit: shortTextLimit) ? layer : hiddenText
            return Row(title: "\(moduleName(module)) \(layerName) settings file", lines: [
                Line(text: "\(fileWords(old, isNew: false)) → \(fileWords(new, isNew: true))", style: .value),
                Line(text: "No setting changes.", style: .detail),
            ])
        case let .ownSettings(entries):
            let title = "CortexKit's own settings"
            guard let entries else {
                return Row(title: title, lines: [
                    Line(text: "Changes. Its contents are hidden, so they can't be shown here.", style: .value),
                ])
            }
            guard !entries.isEmpty else {
                return Row(title: title, lines: [Line(text: "Only comments changed.", style: .value)])
            }
            return Row(title: title, lines: entries.map(ownSettingLine)
                + [Line(text: "Everything else in this file stays the same.", style: .detail)])
        }
    }

    private static func ownSettingLine(_ entry: Entry) -> Line {
        let key = isPlain(entry.key, limit: pathLimit) ? entry.key : hiddenText
        if case .shown = entry.new, entry.old == absent { return Line(text: "\(key): added, \(words(entry.new))", style: .value) }
        if case .shown = entry.old, entry.new == absent { return Line(text: "\(key): removed, was \(words(entry.old))", style: .value) }
        return entryLine(entry, keyLimit: pathLimit)
    }

    /// The side of an entry that doesn't have the member. A text with these
    /// words is drawn in quotes, so the two can't be confused.
    private static let absent = Value.shown("not set")

    private static func entryLine(_ entry: Entry, keyLimit: Int) -> Line {
        let key = isPlain(entry.key, limit: keyLimit) ? entry.key : hiddenText
        if entry.old.isBoxed || entry.new.isBoxed {
            return Line(text: key, style: .valuePair(old: entry.old, new: entry.new))
        }
        return Line(text: "\(key): \(words(entry.old)) → \(words(entry.new))", style: .value)
    }

    private static func fileWords(_ state: FileState, isNew: Bool) -> String {
        switch state {
        case .absent: isNew ? "removed" : "not present"
        case let .file(bytes, sha256): "\(bytes) \(bytes == 1 ? "byte" : "bytes") (\(sha256.prefix(8))…)"
        }
    }

    private static func launchWords(_ launch: Launch?) -> String {
        guard let launch else { return "not set" }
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
