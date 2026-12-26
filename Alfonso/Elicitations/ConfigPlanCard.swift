import Foundation

/// A `config_plan` card: the computer asks the person to approve a change to
/// its settings. Callosum files it through Cingulate, and only a paired
/// release-build iPhone can approve it, with a fresh Face ID or passcode for
/// that one change (see `ConfigPlanCardModel`).
///
/// The phone can approve only when it can show the entire card: every value,
/// source and apply mode must be readable, with no unknown sections.
enum ConfigPlanCard {
    static let kind = "config_plan"
    /// The card feature this build declares so Cingulate serves these cards.
    static let feature = "config-plan"
    /// The phone shows settings files, the safety level and unreadable
    /// settings that a plan replaces. Without this feature Cingulate leaves
    /// the three out of the card and takes only Decline for such a plan.
    static let filesFeature = "config-plan-files"
    /// Cingulate's fixed options on this kind of card.
    static let approveChoice = "approve"
    static let declineChoice = "decline"

    /// What the person approved, read from the card: the members of the
    /// signed statement that come from the card, and the round they were
    /// shown in.
    struct Binding: Equatable, Sendable {
        let elicitationID: String
        let round: UInt64
        let planDigest: String
        let baseRevision: String
    }

    struct Plan: Equatable, Sendable {
        let planDigest: String
        let baseRevision: String
        let changes: [Change]
        /// Whether the plan carries any `other_sections` (changes that aren't
        /// setting values, such as policy). The phone can't show those.
        let hasOtherSections: Bool
        /// Whether the plan or one of its changes carries a member this build
        /// doesn't know. It might change what the plan does, so such a plan
        /// can only be declined.
        let hasUnknownMembers: Bool
        /// The typed sections besides the setting changes.
        let sections: Sections
        /// The plan's members exactly as served, with keys sorted, so two
        /// reads of the card compare by everything they carry, not only by
        /// what is drawn.
        let canonical: Data
    }

    struct Change: Equatable, Sendable {
        let moduleID: String
        let projectID: String?
        let path: String
        let old: Value
        let new: Value
        let oldSource: String
        let newSource: String
        let apply: String
    }

    /// A setting's value as the phone can show it.
    enum Value: Equatable, Sendable {
        /// A short scalar, as it reads on the card.
        case shown(String)
        /// An object, array, or string shown as JSON in its own box.
        case json(String)
        /// A value the phone can't show exactly or safely.
        case notShown

        var isBoxed: Bool {
            if case .json = self { return true }
            return false
        }
    }

    /// Text longer than this goes in a box rather than in the inline row.
    static let shortTextLimit = 64
    private static let valueByteCap = 4_096
    private static let displayByteCap = 16 * 1_024
    private static let nestingLimit = 32
    /// The longest module or project id shown, in Unicode scalars.
    static let idLimit = 128
    /// The longest setting path shown, in Unicode scalars.
    static let pathLimit = 256
    /// The largest integer Callosum accepts when computing the plan digest.
    static let largestExactInteger: Int64 = (1 << 53) - 1

    private static let planMembers: Set<String> = [
        "plan_digest", "base_revision", "changes", "apply", "affected_projects", "policy_changes",
        "launch_manifests", "files", "safety_level", "replaces_unreadable_settings", "other_sections",
    ]
    private static let changeMembers: Set<String> = [
        "module_id", "project_id", "path", "old", "new", "old_source", "new_source", "apply",
    ]

    /// The card's `configPlan`, or nil when it is missing or malformed. A
    /// change with a missing member makes the whole plan unreadable rather
    /// than leaving that change out.
    static func plan(wire: Any?) -> Plan? {
        guard let body = wire as? [String: Any],
              let digest = body["plan_digest"] as? String, !digest.isEmpty,
              let revision = body["base_revision"] as? String, !revision.isEmpty,
              let rows = body["changes"] as? [Any], rows.count <= listCap,
              let canonical = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        else { return nil }
        var unknown = !Set(body.keys).isSubset(of: planMembers)
        var changes: [Change] = []
        for raw in rows {
            guard let row = raw as? [String: Any],
                  let module = row["module_id"] as? String, !module.isEmpty,
                  let path = row["path"] as? String, !path.isEmpty,
                  row.keys.contains("old"), row.keys.contains("new"),
                  let oldSource = row["old_source"] as? String,
                  let newSource = row["new_source"] as? String,
                  let apply = row["apply"] as? String else { return nil }
            if !Set(row.keys).isSubset(of: changeMembers) { unknown = true }
            let project: String?
            switch row["project_id"] {
            case nil, is NSNull: project = nil
            case let text as String where !text.isEmpty: project = text
            default: return nil
            }
            let (old, new) = values(old: row["old"], new: row["new"], read: value)
            changes.append(Change(moduleID: module, projectID: project, path: path, old: old, new: new,
                                  oldSource: oldSource, newSource: newSource, apply: apply))
        }
        let others: Bool
        switch body["other_sections"] {
        case nil, is NSNull: others = false
        case let sections as [String: Any]: others = !sections.isEmpty
        default: others = true
        }
        return Plan(planDigest: digest, baseRevision: revision, changes: changes,
                    hasOtherSections: others, hasUnknownMembers: unknown, sections: sections(of: body),
                    canonical: canonical)
    }

    static func value(_ raw: Any?) -> Value {
        switch raw {
        case is NSNull:
            return .shown("not set")
        case let number as NSNumber:
            return numberText(number).map { .shown($0) } ?? .notShown
        case let text as String where isPlain(text, limit: shortTextLimit, allowsEmpty: true)
            && !text.unicodeScalars.contains(where: inlineDelimiters.contains):
            return .shown("\u{201C}\(text)\u{201D}")
        default:
            guard let raw else { return .notShown }
            if hiddenDigest(raw) != nil { return .shown("a hidden value") }
            var display = JSONDisplay()
            return display.append(raw, depth: 0) ? .json(display.text) : .notShown
        }
    }

    /// Both sides of a change. Two hidden values would read the same, so the
    /// new one says whether it differs.
    static func values(old: Any?, new: Any?, read: (Any?) -> Value) -> (old: Value, new: Value) {
        guard let old, let new, let before = hiddenDigest(old), let after = hiddenDigest(new) else { return (read(old), read(new)) }
        return (read(old), .shown(before == after ? "the same hidden value" : "a different hidden value"))
    }

    /// The digest of a value the computer hides, such as where a credential is
    /// kept. Two digests show whether the hidden value changed.
    private static func hiddenDigest(_ raw: Any) -> String? {
        guard let object = raw as? [String: Any], Set(object.keys) == ["kind", "digest", "redacted"],
              object["kind"] as? String == "redacted", let redacted = object["redacted"] as? NSNumber,
              CFGetTypeID(redacted) == CFBooleanGetTypeID(), redacted.boolValue,
              let digest = object["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        let hex = String(digest.dropFirst("sha256:".count))
        return Hex.data(hex, length: 64) == nil ? nil : hex
    }

    /// Whether any part is hidden without a digest, so nobody can tell from the
    /// card whether that part changed.
    static func hidesContent(_ raw: Any) -> Bool {
        if let object = raw as? NSDictionary {
            if object["redacted"] != nil { return hiddenDigest(object) == nil }
            return object.allValues.contains(where: hidesContent)
        }
        return (raw as? [Any])?.contains(where: hidesContent) ?? false
    }

    // A short value shows inline between curly quotes, with an arrow from the
    // old value to the new one. A value holding one of these characters would
    // make that line ambiguous, so it shows in a box instead.
    private static let inlineDelimiters: Set<Unicode.Scalar> = ["“", "”", "\"", "→"]

    private static func numberText(_ number: NSNumber) -> String? {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        let value = number.doubleValue
        guard value.isFinite else { return nil }
        if value.rounded(.towardZero) == value {
            // Reject any mismatch between the parsed number and the displayed integer.
            guard abs(value) <= Double(largestExactInteger),
                  number.compare(NSNumber(value: Int64(value))) == .orderedSame else { return nil }
        }
        return jcsNumber(value)
    }

    /// The JSON Canonicalization Scheme (JCS, RFC 8785) writes numbers in
    /// ECMAScript's decimal and exponent layout. Keep
    /// Swift's shortest round-trip digits, but format them in that layout.
    static func jcsNumber(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        if value == 0 { return "0" }
        let parts = String(abs(value)).split(separator: "e")
        let mantissa = parts[0].split(separator: ".")
        guard let exponent = parts.count == 2 ? Int(parts[1]) : 0 else { return nil }
        var point = mantissa[0].count + exponent
        var digits = Array(mantissa.joined())
        while digits.first == "0" { digits.removeFirst(); point -= 1 }
        while digits.last == "0" { digits.removeLast() }

        let sign = value < 0 ? "-" : ""
        if (1...21).contains(point) {
            if point >= digits.count {
                return sign + String(digits) + String(repeating: "0", count: point - digits.count)
            }
            return sign + String(digits.prefix(point)) + "." + String(digits.dropFirst(point))
        }
        if (-5...0).contains(point) {
            return sign + "0." + String(repeating: "0", count: -point) + String(digits)
        }
        let fraction = digits.count == 1 ? "" : "." + String(digits.dropFirst())
        let power = point - 1
        return sign + String(digits[0]) + fraction + "e" + (power >= 0 ? "+" : "") + String(power)
    }

    static func objectEntries(_ object: NSDictionary) -> [(key: String, value: Any)]? {
        // Bridging to [String: Any] merges canonically equivalent keys before
        // the reader can check whether they can be told apart on the card.
        var entries: [(key: String, value: Any)] = []
        for (rawKey, value) in object {
            guard let key = rawKey as? String else { return nil }
            entries.append((key, value))
        }
        return entries
    }

    private struct JSONDisplay {
        var text = ""
        // Count compact JSON bytes; indentation and line breaks are display only.
        private var remaining = ConfigPlanCard.valueByteCap
        private var displayRemaining = ConfigPlanCard.displayByteCap

        mutating func append(_ raw: Any, depth: Int) -> Bool {
            switch raw {
            case is NSNull:
                return token("null")
            case let number as NSNumber:
                guard let formatted = ConfigPlanCard.numberText(number) else { return false }
                return token(formatted)
            case let string as String:
                return quoted(string)
            case let array as [Any]:
                return collection(array, open: "[", close: "]", depth: depth) {
                    $0.append($1, depth: depth + 1)
                }
            case let object as NSDictionary:
                guard object.count <= remaining, var entries = ConfigPlanCard.objectEntries(object),
                      Set(entries.map { $0.key }).count == entries.count else { return false }
                entries.sort { $0.key.utf16.lexicographicallyPrecedes($1.key.utf16) }
                return collection(entries, open: "{", close: "}", depth: depth) { display, entry in
                    guard display.quoted(entry.key), display.token(":"), display.draw(" ") else { return false }
                    return display.append(entry.value, depth: depth + 1)
                }
            default:
                return false
            }
        }

        private mutating func collection<Element>(_ elements: [Element], open: String, close: String, depth: Int,
                                                  appendElement: (inout Self, Element) -> Bool) -> Bool {
            guard depth < ConfigPlanCard.nestingLimit, elements.count <= remaining, token(open) else { return false }
            if !elements.isEmpty {
                let indent = "\n" + String(repeating: " ", count: depth * 2)
                for (index, element) in elements.enumerated() {
                    if index > 0 && !token(",") { return false }
                    guard draw(indent + "  "), appendElement(&self, element) else { return false }
                }
                guard draw(indent) else { return false }
            }
            return token(close)
        }

        private mutating func quoted(_ string: String) -> Bool {
            guard string.utf8.count + 2 <= remaining,
                  ConfigPlanCard.isPlain(string, limit: remaining, allowsEmpty: true) else { return false }
            // With controls excluded, JSON only escapes quotes and backslashes.
            return token("\"" + string.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\"")
        }

        private mutating func token(_ string: String) -> Bool {
            remaining -= string.utf8.count
            return remaining >= 0 && draw(string)
        }

        private mutating func draw(_ string: String) -> Bool {
            displayRemaining -= string.utf8.count
            guard displayRemaining >= 0 else { return false }
            text += string
            return true
        }
    }

    /// Whether `text` can be shown exactly as it reads: at most `limit`
    /// Unicode scalars, in Normalization Form C (NFC), with no invisible or formatting characters.
    static func isPlain(_ text: String, limit: Int, allowsEmpty: Bool = false) -> Bool {
        // Swift String equality treats different canonical spellings as equal.
        guard allowsEmpty || !text.isEmpty, text.unicodeScalars.count <= limit,
              text.utf8.elementsEqual(text.precomposedStringWithCanonicalMapping.utf8) else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return false }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                return false
            case .spaceSeparator:
                return scalar == " "
            default:
                return !CharacterSet.newlines.contains(scalar)
            }
        }
    }

    /// Whether every part of the plan can be shown in plain words. Only such
    /// a plan can be approved on this phone.
    static func isFullyShown(_ plan: Plan) -> Bool {
        !plan.hasOtherSections && !plan.hasUnknownMembers && hasRows(plan)
            && plan.changes.allSatisfy(isFullyShown) && isFullyShown(plan.sections)
    }

    static func isFullyShown(_ change: Change) -> Bool {
        change.old != .notShown && change.new != .notShown
            && isPlain(change.moduleID, limit: idLimit) && isPlain(change.path, limit: pathLimit)
            && (change.projectID.map { isPlain($0, limit: idLimit) } ?? true)
            && sourceWords(change.oldSource) != nil && sourceWords(change.newSource) != nil
            && applyWords(change.apply, computer: "the computer") != nil
    }

    /// The card's binding, when it is a readable `config_plan` card.
    static func binding(_ record: ElicitationRecord) -> Binding? {
        guard record.isConfigPlan, let plan = record.configPlan else { return nil }
        return Binding(elicitationID: record.elicitationID, round: record.round,
                       planDigest: plan.planDigest, baseRevision: plan.baseRevision)
    }

    /// Where a value comes from, in plain words.
    static func sourceWords(_ source: String) -> String? {
        switch source {
        case "default": "Default"
        case "user": "Your setting"
        case "workspace": "Workspace setting"
        case "project": "Project setting"
        default: nil
        }
    }

    /// When one change takes effect. A setting that could apply at once
    /// (`live`) waits when its module holds it for the module's own transition,
    /// such as a restart the same plan causes. The line then names that
    /// transition, so it agrees with "How it applies" further down.
    static func applyWords(for change: Change, in apply: Apply?, computer: String) -> String? {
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
    static func applyWords(_ apply: String, computer: String) -> String? {
        switch apply {
        case "live": "Applies right away"
        case "module_restart": "Applies when the module restarts"
        case "daemon_restart": "Applies when CortexKit restarts on \(computer)"
        case "next_supervision": "Applies the next time the module starts"
        case "route_rebind": "Applies when the module reconnects"
        // A setting that chats already open keep, and chats started after
        // the change pick up.
        case "new_sessions": "Applies to new chats"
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

    /// What the card calls the computer when the app doesn't know its name.
    static let unnamedComputer = "the computer"

    /// The line above the card, naming the computer it came from.
    static func fromLine(computer: String?) -> String { "From \(computer ?? unnamedComputer)" }
    static func heading(computer: String?) -> String { "Settings on \(computer ?? unnamedComputer)" }

    /// The line a card that can't be approved here shows instead of
    /// Approve.
    static let declineOnlyLine = "This change can't be shown in full on this phone, so it can only be declined here."
    static func noKeyLine(computer: String) -> String {
        "This phone isn't set up to approve settings changes on \(computer) yet. You can still decline."
    }
    static let unreadable = "This request can't be read here, so it can only be declined."
    /// The fixed sentence the system shows in the Face ID or passcode prompt.
    static let faceIDReason = "Approve this settings change"
    static let changed = "The request changed before it was approved. Check it and approve again."
    static let expired = "This request has expired."
    /// The end of a card without an end of its own. It says nothing about the
    /// change, which the computer asks about again.
    static let endedUnanswered = "This request ended without an answer. The changes still wait, and a new request comes for them."
    static let cancelled = "Nothing was approved. \(VerificationWords.incomplete)"
    static let keyFailed = "This phone couldn't use its approval key. Nothing was approved."
    static let notAccepted = "The computer didn't accept the answer. The request wasn't answered."
    /// A `statement_reused` refusal: the computer had already seen this
    /// signed approval, so nothing was recorded; a new approval signs again.
    static let statementReused = "This approval was already used, so it wasn't accepted again. Check the request and approve again."
    /// Shown in place of an id or path the phone can't show exactly.
    static let hiddenText = "(can't be shown here)"
    static let notShownValue = "a value that can't be shown here"
    static let approved = "Approved. The computer checks the approval before it changes anything."
    static let declined = "Declined. Nothing changed."
    static let withdrawn = "This request was withdrawn."
    static let noLongerPending = "This request is no longer pending."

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
}
