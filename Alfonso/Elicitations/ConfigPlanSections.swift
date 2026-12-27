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
                raw.map { indistinguishable ? .notShown : entryValue($0) } ?? notSet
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
                let shown = values(old: old, new: new) { raw in raw.map(entryValue) ?? notSet }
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
