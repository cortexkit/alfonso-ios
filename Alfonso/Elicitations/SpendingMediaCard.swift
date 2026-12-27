import Foundation

/// The typed facts of a Spending Tracker card that asks to spend on generated
/// media (images, video, speech, transcription or music), read from the card's
/// served `scope` exactly as the tracker filed it.
///
/// Only a `consent` card from `reserved:astrocyte`, with target kind `spend`
/// and `scope.spend_kind: "media"`, can carry these facts. The card's English
/// prompt, fact labels and option labels are never read as fields.
///
/// Reading is strict. A key this build doesn't know in the typed scope, a
/// number that isn't a whole non-negative amount, a reason whose fields
/// disagree, or choices other than exactly the `allow_once` grant and the
/// `deny` decline leave the facts nil. Such a card keeps its served words and
/// facts and offers at most its exact decline. Nothing is dropped to make a
/// card fit.
struct SpendingMediaCard: Equatable, Sendable {
    /// Why the tracker asked.
    enum Reason: String, Sendable {
        /// No allowance matches the request.
        case defaultAsk = "default_ask"
        /// The deciding rule asks every time.
        case ruleAsk = "rule_ask"
        /// The deciding allowance would be exceeded.
        case allowance
        /// Only an ordinary spending limit would be exceeded.
        case limit
    }

    /// A media rule as filed: the deciding rule, or one crossed allowance.
    struct Rule: Equatable, Sendable {
        let ruleID: String?
        let scope: String
        let id: String?
        let covers: String
        let mode: String
        let period: String?
        let limitNanos: UInt64?
        let spentNanos: UInt64?
        let remainingNanos: UInt64?
    }

    /// An ordinary spending limit the request would cross, as filed.
    struct Limit: Equatable, Sendable {
        let scope: String
        /// Whose limit it is: the card's Alfonso, its project, or a sign-in;
        /// absent only for the overall limit. A sign-in's id is never shown.
        let id: String?
        let period: String
        let limitNanos: UInt64
        let spentNanos: UInt64?
        let remainingNanos: UInt64
        let resetsAtMs: UInt64?
        /// Fields a newer tracker adds to a limit, kept as canonical JSON so a
        /// change to any of them still changes the card. Never shown.
        var extensions: String? = nil
    }

    static let requester = "reserved:astrocyte"
    static let grantID = "allow_once"
    static let declineID = "deny"
    static let kinds: Set<String> = ["image", "video", "speech", "transcription", "music"]

    let agentID: String
    let projectID: String?
    let workspaceID: String?
    let requestID: String?
    let kind: String
    let output: String
    let provider: String
    let model: String
    let estimateNanos: UInt64
    /// When absent, the tracker reserves the estimate. This isn't a billing cap.
    let maximumNanos: UInt64?
    let reason: Reason
    /// The rule that decided to ask, for `rule_ask` and `allowance`.
    let rule: Rule?
    let allowances: [Rule]
    let limits: [Limit]

    var reservationNanos: UInt64 { maximumNanos ?? estimateNanos }

    /// Whether the Spending Tracker marked the card as a media request. A
    /// marked card that can't be read exactly may only be declined: it is
    /// never drawn as an ordinary card with an approvable grant. The marker is
    /// also recognised under another spelling of `spend_kind`, so a misspelled
    /// scope can't turn the request into an ordinary card.
    static func isMarked(requesterLabel: Any?, scope: Any?) -> Bool {
        guard requesterLabel as? String == requester, let scope = scope as? [String: Any] else { return false }
        return scope.contains { key, value in
            key.lowercased().filter { $0.isLetter } == "spendkind" && (value as? String)?.lowercased() == "media"
        }
    }

    /// The facts of a marked `record`, or nil when the card isn't a media
    /// spending card this build can show exactly. `served` is the card object
    /// as served, checked as well as the decoded record, because the generic
    /// consent decoder drops parts it doesn't draw for consent cards (such as
    /// `warnings`) and reads a deadline it can't parse as no deadline.
    static func read(_ record: ElicitationRecord, served: [String: Any]) -> SpendingMediaCard? {
        guard record.kind == "consent", record.target?.kind == "spend",
              let scope = served["scope"] as? [String: Any], scope["spend_kind"] as? String == "media",
              hasOnlyOrdinaryParts(record), hasOnlyOrdinaryServedParts(served, of: record) else { return nil }
        return SpendingMediaCard(scope: scope)
    }

    /// Parts of a served card the media card never draws. Present in any
    /// form, even empty, unreadable or null, they make the card unreadable,
    /// so nothing the requester filed is hidden behind an approvable card.
    private static let undrawnParts: [String] = [
        ElicitationWireKeys.preview, ElicitationWireKeys.transientPreview, ElicitationWireKeys.explanation,
        ElicitationWireKeys.changes, "warnings", "comparison", "capabilities", ElicitationWireKeys.sourceCode, ElicitationWireKeys.dryRunText,
        ElicitationWireKeys.cardPicks, ElicitationWireKeys.picksDigest, "package", ElicitationWireKeys.secretUse,
        ElicitationWireKeys.flowInstall,
    ]

    /// The served card carries nothing the media card doesn't draw, and its
    /// deadline, when it has one, is a whole number of milliseconds. A card
    /// with no `expiresAtMs` has no deadline; one whose `expiresAtMs` is text,
    /// a fraction, a boolean, negative or null has a deadline this build
    /// can't read, and may never be approved.
    private static func hasOnlyOrdinaryServedParts(_ served: [String: Any], of record: ElicitationRecord) -> Bool {
        guard undrawnParts.allSatisfy({ served[$0] == nil }) else { return false }
        // An empty `inputs` list is the ordinary card with no field, and
        // `input_supplied` is only ever false before an answer.
        if let inputs = served["inputs"] {
            guard let list = inputs as? [Any], list.isEmpty else { return false }
        }
        if let supplied = served["input_supplied"] {
            guard let flag = supplied as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), !flag.boolValue
            else { return false }
        }
        // An option's detail the decoder couldn't read would be dropped.
        guard let options = served[ElicitationWireKeys.options] as? [Any],
              options.allSatisfy({ ($0 as? [String: Any])?[ElicitationWireKeys.optionDetail] == nil }),
              // Nor does the media card say that a lasting permission stands behind a choice.
              !record.options.contains(where: \.carriesPermission)
        else { return false }
        if let raw = served[ElicitationWireKeys.expiresAtMs] {
            guard let deadline = nanos(raw), deadline <= UInt64(Int64.max) else { return false }
        }
        return true
    }

    /// The card offers exactly the grant and the decline the tracker files,
    /// and nothing the media card doesn't draw: no typed input, no picks, no
    /// preview, explanation, changes, warnings, source or trial run.
    private static func hasOnlyOrdinaryParts(_ record: ElicitationRecord) -> Bool {
        guard !record.optionsIncomplete, record.options.count == 2,
              record.options.allSatisfy(\.isOrdinary), record.options.allSatisfy({ $0.detail == nil }),
              record.options.first(where: { $0.id == grantID })?.effect == .grant,
              record.options.first(where: { $0.id == declineID })?.effect == .decline,
              record.sealedTextInput == nil, !record.inputsUnreadable, !record.inputSupplied,
              !record.asksForPicks, record.preview == nil, record.explanation == nil, record.changes == nil,
              !record.hasStructuredSections, record.sourceCode == nil, record.dryRun == nil,
              record.flowSecrets == nil, record.secretUseItems == nil, record.package == nil
        else { return false }
        return true
    }

    private init?(scope: [String: Any]) {
        guard Self.keys(scope, required: ["agent_id", "media", "spend_kind"],
                        optional: ["project_id", "workspace_id", "request_id"]),
              let agentID = Self.text(scope["agent_id"]),
              let media = scope["media"] as? [String: Any],
              Self.keys(media, required: ["allowances", "currency", "est_cost_nanos", "kind", "limits", "model",
                                          "output", "provider", "reason", "use"],
                        optional: ["max_cost_nanos", "rule", "rule_id"]),
              media["currency"] as? String == "USD", media["use"] as? String == "alfonso",
              let kind = Self.text(media["kind"]), Self.kinds.contains(kind),
              let output = Self.text(media["output"]), let provider = Self.text(media["provider"]),
              let model = Self.text(media["model"]),
              let estimate = Self.nanos(media["est_cost_nanos"]),
              let reasonWord = Self.text(media["reason"]), let reason = Reason(rawValue: reasonWord),
              let allowanceList = media["allowances"] as? [Any], let limitList = media["limits"] as? [Any]
        else { return nil }
        // Optional ids are either readable text or absent.
        for key in ["project_id", "workspace_id", "request_id"] where scope[key] != nil {
            guard Self.text(scope[key]) != nil else { return nil }
        }
        var maximum: UInt64?
        if let raw = media["max_cost_nanos"] {
            guard let value = Self.nanos(raw), value >= estimate else { return nil }
            maximum = value
        }
        // The summary must account for every crossing, even if only one row is unreadable.
        let allowances = allowanceList.compactMap(Self.allowance)
        let limits = limitList.compactMap(Self.limit)
        guard allowances.count == allowanceList.count, limits.count == limitList.count else { return nil }
        var rule: Rule?
        if let raw = media["rule"] {
            guard let filed = Self.decidingRule(raw) else { return nil }
            rule = filed
        }
        let ruleID: String?
        if let raw = media["rule_id"] {
            guard let id = Self.text(raw) else { return nil }
            ruleID = id
        } else {
            ruleID = nil
        }
        // Each reason names exactly the fields that explain it.
        switch reason {
        case .defaultAsk:
            guard rule == nil, ruleID == nil, allowanceList.isEmpty else { return nil }
        case .limit:
            guard rule == nil, ruleID == nil, allowanceList.isEmpty, !limitList.isEmpty else { return nil }
        case .ruleAsk:
            guard rule?.mode == "ask", ruleID != nil else { return nil }
        case .allowance:
            // The deciding allowance is the first one crossed, filed twice: as
            // the rule with what it had spent, and as the first allowance.
            guard let rule, rule.mode == "limit", let amount = rule.limitNanos, let spent = rule.spentNanos, let ruleID,
                  let first = allowances.first, first.ruleID == ruleID, first.id == rule.id,
                  first.scope == rule.scope, first.covers == rule.covers, first.period == rule.period,
                  first.limitNanos == amount, first.remainingNanos == Self.left(amount, spent)
            else { return nil }
        }
        let projectID = Self.text(scope["project_id"])
        let workspaceID = Self.text(scope["workspace_id"])
        // Every rule and limit must cover this kind of media and belong to
        // this request's own Alfonso, project or workspace.
        func ours(_ scope: String, _ id: String?) -> Bool {
            switch scope {
            case "overall": id == nil
            case "alfonso": id == agentID
            case "project": projectID != nil && id == projectID
            case "workspace": projectID != nil && workspaceID != nil && id == workspaceID
            case "sign_in": id != nil
            default: false
            }
        }
        func covers(_ rule: Rule) -> Bool { rule.covers == kind || rule.covers == "media" }
        let rules = [rule].compactMap { $0 } + allowances
        guard rules.allSatisfy({ covers($0) && ours($0.scope, $0.id) }),
              limits.allSatisfy({ ours($0.scope, $0.id) }),
              // What is left is the limit less what was spent, never below zero,
              // wherever both are filed.
              rules.allSatisfy({ Self.balanced($0.limitNanos, $0.spentNanos, $0.remainingNanos) }),
              limits.allSatisfy({ Self.balanced($0.limitNanos, $0.spentNanos, $0.remainingNanos) })
        else { return nil }
        self.agentID = agentID
        self.projectID = projectID
        self.workspaceID = workspaceID
        requestID = Self.text(scope["request_id"])
        self.kind = kind
        self.output = output
        self.provider = provider
        self.model = model
        estimateNanos = estimate
        maximumNanos = maximum
        self.reason = reason
        self.rule = rule.map {
            Rule(ruleID: ruleID, scope: $0.scope, id: $0.id, covers: $0.covers, mode: $0.mode, period: $0.period,
                 limitNanos: $0.limitNanos, spentNanos: $0.spentNanos, remainingNanos: $0.remainingNanos)
        }
        self.allowances = allowances
        self.limits = limits
    }

    private static let ruleScopes: Set<String> = ["alfonso", "project", "workspace", "overall"]
    private static let limitScopes: Set<String> = ["alfonso", "project", "sign_in", "overall"]
    private static let covered: Set<String> = kinds.union(["media"])

    /// The deciding rule: an ask rule, or an allowance with its amount.
    private static func decidingRule(_ raw: Any) -> Rule? {
        guard let fields = raw as? [String: Any],
              keys(fields, required: ["covers", "mode", "scope"],
                   optional: ["id", "period", "limit_nanos", "spent_nanos", "remaining_nanos"]),
              let scope = text(fields["scope"]), ruleScopes.contains(scope),
              let covers = text(fields["covers"]), covered.contains(covers),
              let mode = text(fields["mode"]),
              let id = ruleID(fields, scope: scope) else { return nil }
        switch mode {
        case "ask":
            guard ["period", "limit_nanos", "spent_nanos", "remaining_nanos"].allSatisfy({ fields[$0] == nil })
            else { return nil }
            return Rule(ruleID: nil, scope: scope, id: id, covers: covers, mode: mode, period: nil,
                        limitNanos: nil, spentNanos: nil, remainingNanos: nil)
        case "limit":
            guard let period = text(fields["period"]), ["day", "month", "once"].contains(period),
                  let limit = nanos(fields["limit_nanos"]),
                  let spent = optionalNanos(fields, "spent_nanos"),
                  let remaining = optionalNanos(fields, "remaining_nanos") else { return nil }
            return Rule(ruleID: nil, scope: scope, id: id, covers: covers, mode: mode, period: period,
                        limitNanos: limit, spentNanos: spent, remainingNanos: remaining)
        default:
            return nil
        }
    }

    /// A crossed allowance, with the balance the tracker filed.
    private static func allowance(_ raw: Any) -> Rule? {
        guard let fields = raw as? [String: Any],
              keys(fields, required: ["covers", "limit_nanos", "period", "remaining_nanos", "rule_id", "scope"],
                   optional: ["id", "spent_nanos"]),
              let scope = text(fields["scope"]), ruleScopes.contains(scope),
              let covers = text(fields["covers"]), covered.contains(covers),
              let period = text(fields["period"]), ["day", "month", "once"].contains(period),
              let ruleID = text(fields["rule_id"]),
              let limit = nanos(fields["limit_nanos"]), let remaining = nanos(fields["remaining_nanos"]),
              let spent = optionalNanos(fields, "spent_nanos"),
              let id = Self.ruleID(fields, scope: scope) else { return nil }
        return Rule(ruleID: ruleID, scope: scope, id: id, covers: covers, mode: "limit", period: period,
                    limitNanos: limit, spentNanos: spent, remainingNanos: remaining)
    }

    /// The limit less what was spent, never below zero.
    private static func left(_ limit: UInt64, _ spent: UInt64) -> UInt64 {
        limit > spent ? limit - spent : 0
    }

    /// False only when a limit, what was spent and what is left are all
    /// filed and disagree.
    private static func balanced(_ limit: UInt64?, _ spent: UInt64?, _ remaining: UInt64?) -> Bool {
        guard let limit, let spent, let remaining else { return true }
        return remaining == left(limit, spent)
    }

    /// A crossed ordinary spending limit, with the balance the tracker filed.
    /// A field this build doesn't know is kept, unless it is another spelling
    /// of a field it reads.
    private static func limit(_ raw: Any) -> Limit? {
        let known: Set<String> = ["id", "limit_nanos", "period", "remaining_nanos", "scope", "spent_nanos", "resets_at_ms"]
        guard let fields = raw as? [String: Any],
              ["limit_nanos", "period", "remaining_nanos", "scope"].allSatisfy({ fields[$0] != nil }),
              let scope = text(fields["scope"]), limitScopes.contains(scope),
              let period = text(fields["period"]), ["day", "month"].contains(period),
              let limit = nanos(fields["limit_nanos"]), let remaining = nanos(fields["remaining_nanos"]),
              let spent = optionalNanos(fields, "spent_nanos"),
              let resets = optionalNanos(fields, "resets_at_ms"),
              let id = ruleID(fields, scope: scope) else { return nil }
        let extra = fields.filter { !known.contains($0.key) }
        let spellings = Set(known.map(folded))
        guard extra.keys.allSatisfy({ !spellings.contains(folded($0)) }) else { return nil }
        var extensions: String?
        if !extra.isEmpty {
            guard JSONSerialization.isValidJSONObject(extra),
                  let data = try? JSONSerialization.data(withJSONObject: extra, options: [.sortedKeys]) else { return nil }
            extensions = String(decoding: data, as: UTF8.self)
        }
        return Limit(scope: scope, id: id, period: period, limitNanos: limit, spentNanos: spent,
                     remainingNanos: remaining, resetsAtMs: resets, extensions: extensions)
    }

    /// A key with case, underscores and other separators removed, so
    /// `limitNanos` and `limit_nanos` read as one field.
    private static func folded(_ key: String) -> String {
        String(key.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// A rule or limit names whom it covers, except one for everyone.
    /// Absent for an `overall` rule reads as `.some(nil)`; missing elsewhere,
    /// or present but unreadable, reads as nil.
    private static func ruleID(_ fields: [String: Any], scope: String) -> String?? {
        guard let raw = fields["id"] else { return scope == "overall" ? .some(nil) : nil }
        guard let id = text(raw) else { return nil }
        return .some(id)
    }

    /// True when `fields` has every required key and no key outside the two
    /// lists. A key spelled another way (`agentId` beside `agent_id`) is a key
    /// this build doesn't know, so it can't hide behind the one it reads.
    private static func keys(_ fields: [String: Any], required: Set<String>, optional: Set<String>) -> Bool {
        let present = Set(fields.keys)
        return required.isSubset(of: present) && present.isSubset(of: required.union(optional))
    }

    private static func text(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// A whole, non-negative JSON number. A boolean, a fraction, a negative
    /// number or a number past `UInt64` is not an amount.
    static func nanos(_ raw: Any?) -> UInt64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number), number.compare(NSNumber(value: 0)) != .orderedAscending
        else { return nil }
        let value = number.uint64Value
        guard NSNumber(value: value) == number else { return nil }
        return value
    }

    /// Absent reads as `.some(nil)`; present but unreadable reads as nil.
    private static func optionalNanos(_ fields: [String: Any], _ key: String) -> UInt64?? {
        guard let raw = fields[key] else { return .some(nil) }
        guard let value = nanos(raw) else { return nil }
        return .some(value)
    }
}

extension ElicitationRecord {
    /// The words a card shows for one of its options: a media spending card
    /// names its two exact choices in its own words, and every other option
    /// keeps its served label.
    func shownLabel(_ option: Option) -> String {
        spendingMedia == nil ? option.label : SpendingMediaCard.label(for: option) ?? option.label
    }

    /// The one decline a marked media card that can't be read exactly may
    /// still offer: the ordinary `deny`, when no other choice shares its id
    /// or its effect. The store applies the same rule before sending it.
    var spendingMediaSafeDecline: Option? {
        guard spendingMediaMarked, spendingMedia == nil,
              let option = soleOrdinaryOption(effect: .decline), option.id == SpendingMediaCard.declineID
        else { return nil }
        return option
    }

    /// A marked media card that can't be read exactly and has no safe
    /// decline: nothing about it can be answered on this phone.
    var spendingMediaUnanswerable: Bool {
        spendingMediaMarked && spendingMedia == nil && spendingMediaSafeDecline == nil
    }

    /// The labels of the choices the card offers here: a readable media
    /// card's two choices in its own words, only the safe decline of a marked
    /// card that can't be read, and every served label on any other card.
    var offeredLabels: [String] {
        guard spendingMediaMarked else { return options.map(\.label) }
        if spendingMedia != nil { return options.map(shownLabel) }
        return spendingMediaSafeDecline.map { [$0.label] } ?? []
    }
}

extension SpendingMediaCard {
    static let approveLabel = "Approve once"
    static let denyLabel = "Deny"

    /// The words the media card uses for one of its two exact choices, which
    /// keep their ids and effects; nil for any other option.
    static func label(for option: ElicitationRecord.Option) -> String? {
        switch (option.id, option.effect) {
        case (grantID, .grant): approveLabel
        case (declineID, .decline): denyLabel
        default: nil
        }
    }

    /// An exact US dollar amount from nanodollars: at least two decimal
    /// places and up to nine, so a sub-cent cost or balance is never rounded,
    /// and a ceiling never reads lower than it is. "$1.12", "$0.000125",
    /// "$1,234.50".
    static func dollars(_ nanos: UInt64) -> String {
        let whole = nanos / 1_000_000_000
        var fraction = String(nanos % 1_000_000_000)
        fraction = String(repeating: "0", count: 9 - fraction.count) + fraction
        while fraction.count > 2, fraction.hasSuffix("0") { fraction.removeLast() }
        let grouped = whole.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
        return "$\(grouped).\(fraction)"
    }
}
