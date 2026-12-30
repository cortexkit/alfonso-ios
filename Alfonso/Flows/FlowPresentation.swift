import Foundation

/// The Flows screens' wording and order, kept pure so it's checked without
/// drawing anything.
enum FlowPresentation {
    static func currentVersion(_ flow: FlowSummary) -> Int? {
        guard flow.state != FlowState.pendingApproval, flow.state != FlowState.removed else { return nil }
        return flow.version
    }

    static func statusWithVersion(_ status: String, for flow: FlowSummary) -> String {
        guard let version = currentVersion(flow) else { return status }
        return "\(status) · \(String(localized: .Flows.flowVersion(version: String(version))))"
    }

    struct UpdateNotice: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case warning, failure }
        let text: String
        let tone: Tone
    }

    static func updateNotice(_ flow: FlowSummary) -> UpdateNotice? {
        guard flow.state != FlowState.pendingApproval, flow.state != FlowState.removed else { return nil }
        if let reason = flow.installDeclineReason {
            return UpdateNotice(text: updateDeclined(reason), tone: .failure)
        }
        guard let update = flow.updatePending, update.version > 0 else { return nil }
        let version = String(update.version)
        if update.waitingOn == "keys" {
            return UpdateNotice(text: String(localized: .Flows.flowUpdateWaitsKey(version: version)), tone: .warning)
        }
        if let cardID = update.cardID {
            // The BASAL card ID confirms filing but cannot open an approval on the phone.
            guard trimmed(cardID) != nil else { return nil }
            return UpdateNotice(text: String(localized: .Flows.flowUpdateWaitsApproval(version: version)), tone: .warning)
        }
        guard let code = trimmed(update.code) else { return nil }
        return UpdateNotice(text: code == "secret_vault_choice_required" ? String(localized: .Flows.flowUpdateNeedsKey(version: version))
            : String(localized: .Flows.flowUpdateNotAsked(version: version)), tone: .failure)
    }

    private static func updateDeclined(_ reason: String) -> String {
        switch reason {
        case "keys_ended": String(localized: .Flows.flowUpdateNotInstalledKey)
        case "keys_deadline_elapsed": String(localized: .Flows.flowUpdateNotInstalledLate)
        default: String(localized: .Flows.flowUpdateNotInstalled)
        }
    }

    private static func installDeclined(_ reason: String) -> String {
        switch reason {
        case "keys_ended": String(localized: .Flows.flowNotInstalledKey)
        case "keys_deadline_elapsed": String(localized: .Flows.flowNotInstalledLate)
        default: String(localized: .Flows.flowNotInstalledPlain)
        }
    }

    static func holdLine(_ hold: FlowInstallHold, computerName: String?) -> String {
        guard hold.reason == "catalog_status_stale" else { return String(localized: .Flows.flowHoldOther) }
        return String(localized: .Flows.flowHold(computer: trimmed(computerName)))
    }

    /// Whether a flow that came here with its Fonso from another computer doesn't run and has no approval card that could change it.
    static func stayedStoppedAfterMove(_ flow: FlowSummary) -> Bool {
        guard let disabled = flow.disabled, disabled.by == "move" else { return false }
        return !["waits_for_card", "waits_for_key"].contains(disabled.code)
    }

    static func movedDetail(_ flow: FlowSummary, computerName: String?, agentName: (String) -> String?) -> String? {
        guard flow.disabled?.by == "move", flow.state != FlowState.removed else { return nil }
        let owner = flow.owner.map { agentName($0) ?? $0 }, computer = trimmed(computerName)
        guard stayedStoppedAfterMove(flow) else {
            return switch (owner, computer) {
            case let (owner?, computer?): String(localized: .Flows.flowMoved(name: owner, computer: computer))
            case let (owner?, nil): String(localized: .Flows.flowMovedThisComputer(name: owner))
            case let (nil, computer?): String(localized: .Flows.flowMovedItsFonso(computer: computer))
            case (nil, nil): String(localized: .Flows.flowMovedItsFonsoThisComputer)
            }
        }
        if let reason = trimmed(flow.disabled?.reason) { return reason }
        let came = switch (owner, computer) {
        case let (owner?, computer?): String(localized: .Flows.flowMovedStopped(name: owner, computer: computer))
        case let (owner?, nil): String(localized: .Flows.flowMovedStoppedThisComputer(name: owner))
        case let (nil, computer?): String(localized: .Flows.flowMovedStoppedItsFonso(computer: computer))
        case (nil, nil): String(localized: .Flows.flowMovedStoppedItsFonsoThisComputer)
        }
        return "\(came) \(String(localized: .Flows.flowMovedAsk(name: owner)))"
    }

    static func holdDetail(_ hold: FlowInstallHold, computerName: String?) -> String {
        let why = hold.reason == "catalog_status_stale" ? String(localized: .Flows.flowHoldDetail(computer: trimmed(computerName)))
            : String(localized: .Flows.flowHoldOtherDetail)
        let since = hold.sinceMs.map { SentenceValues().dayAndTime(Date(timeIntervalSince1970: Double($0) / 1_000), year: .always) }
        return [why, since.map { String(localized: .Flows.flowHoldSince(time: $0)) }].compactMap(\.self).joined(separator: " ")
    }

    /// What a list of several computers' flows lacks from this one, or nil if it's complete.
    /// - Parameter showComputer: Whether a reason needs the computer's name before it, because there are several.
    static func gap(_ served: FlowsModel.Served, computerName: String, showComputer: Bool, now: Date) -> ListNote? {
        if served.unavailable { return ListNote(text: String(localized: .Flows.flowNoteClosed(computer: computerName))) }
        guard served.lastReadFailed else { return nil }
        let time = served.overview.map { overview in
            let date = Date(timeIntervalSince1970: Double(overview.asOfMs) / 1_000)
            return [CheckedTime.otherDay(date, now: now), CheckedTime.clock(date)].compactMap(\.self).joined(separator: ", ")
        }
        // A computer that says why has answered, so the sentences about one that didn't would be wrong.
        if let trouble = Trouble(automations: served.causes, on: computerName) {
            let line = TroubleLine(trouble, after: showComputer ? computerName : nil, text: CauseText(now: now))
            let fact = time.map { String(localized: .Flows.flowListFrom(time: $0)) } ?? String(localized: .Flows.flowListLacks)
            return ListNote(text: "\(line.text) \(fact)", reason: trouble.short)
        }
        guard let time else { return ListNote(text: String(localized: .Flows.flowNoteNoAnswer(computer: computerName))) }
        return ListNote(text: String(localized: .Flows.flowNoteOld(computer: computerName, time: time)))
    }

    /// What stands below a list that lacks rows this build can't read.
    static func unreadable(_ count: Int, computerName: String) -> String { String(localized: .Flows.flowRowsUnread(count: count, computer: computerName)) }

    /// How a flow's state is drawn.
    enum Tone: Equatable, Sendable {
        /// Enabled and running as written.
        case working
        /// Waiting on the person, as for an approval.
        case attention
        /// Stopped on something the person must look at.
        case problem
        /// Paused by someone.
        case paused
        /// Uninstalled.
        case removed
        /// A state this build doesn't know.
        case other
    }

    static func stateLabel(_ state: String) -> String {
        switch state {
        case FlowState.removed: String(localized: .Flows.flowRemoved)
        case FlowState.pendingApproval: String(localized: .Flows.flowWaitsApproval)
        case FlowState.disabled: String(localized: .Flows.flowStateDisabled)
        case FlowState.needsReconcile: String(localized: .Flows.flowReconcile)
        case FlowState.enabled: String(localized: .Flows.flowStateEnabled)
        default: humanized(state)
        }
    }

    static func stateLabel(_ flow: FlowSummary) -> String {
        if flow.state == FlowState.pendingApproval {
            // A declined first install keeps the pending state on its overview row.
            if let reason = flow.installDeclineReason { return installDeclined(reason) }
            if flow.waitingOn == "keys" { return String(localized: .Flows.flowWaitsKey) }
            if stayedStoppedAfterMove(flow) { return String(localized: .Flows.flowStateNotRunning) }
        }
        return stateLabel(flow.state)
    }

    static func tone(_ state: String) -> Tone {
        switch state {
        case FlowState.removed: .removed
        case FlowState.pendingApproval: .attention
        case FlowState.disabled: .paused
        case FlowState.needsReconcile: .problem
        case FlowState.enabled: .working
        default: .other
        }
    }

    static func tone(_ flow: FlowSummary) -> Tone {
        if flow.state == FlowState.pendingApproval, flow.installDeclineReason != nil || stayedStoppedAfterMove(flow) { return .problem }
        return tone(flow.state)
    }

    /// Whom the flow serves. `agentName` turns an agent id into the name the
    /// app shows for it; an agent it doesn't know reads as its id. A flow
    /// without an audience serves its owner, when it has one.
    static func audienceLabel(of flow: FlowSummary, agentName: (String) -> String?) -> String {
        audience(of: flow, agentName: agentName).title
    }

    /// An audience, by its name or by what stands for a missing one.
    enum Audience: Equatable {
        case named(String)
        case everyFonso, aWorkspace, aFonso, nobody

        /// On its own, such as behind the label "Reaches".
        var title: String {
            switch self {
            case let .named(name): name
            case .everyFonso: String(localized: .Flows.flowEveryFonso)
            case .aWorkspace: String(localized: .Flows.flowAWorkspace)
            case .aFonso: String(localized: .Flows.aFonsoFirst)
            case .nobody: String(localized: .Flows.flowNobody)
            }
        }

        /// In the line below a flow's name.
        var reaches: String {
            switch self {
            case let .named(name): String(localized: .Flows.flowReachesWho(name: name))
            case .everyFonso: String(localized: .Flows.flowReachesWhoEveryFonso)
            case .aWorkspace: String(localized: .Flows.flowReachesWhoAWorkspace)
            case .aFonso: String(localized: .Flows.flowReachesWhoAFonso)
            case .nobody: String(localized: .Flows.flowReachesWhoNobody)
            }
        }
    }

    static func audience(of flow: FlowSummary, agentName: (String) -> String?) -> Audience {
        guard let audience = flow.audience else {
            guard let owner = flow.owner else { return .nobody }
            return .named(agentName(owner) ?? owner)
        }
        switch audience.kind {
        case FlowAudience.global:
            return .everyFonso
        case FlowAudience.workspace:
            // basal sends a null name when it couldn't read the workspace's.
            let name = audience.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? .aWorkspace : .named(name)
        case FlowAudience.agent:
            guard let id = audience.id else { return .aFonso }
            return .named(agentName(id) ?? id)
        default:
            return .named(humanized(audience.kind))
        }
    }

    /// What an agent's own details page says for its audience instead of the agent's name.
    static let thisAgent = String(localized: .Flows.flowThisFonso)

    /// An agent's own details page need not repeat the agent's name.
    static func agentAudience(of flow: FlowSummary, agentID: String, agentName: (String) -> String?) -> String {
        if let audience = flow.audience {
            if audience.kind == FlowAudience.agent, audience.id == agentID { return thisAgent }
        } else if flow.owner == agentID {
            return thisAgent
        }
        return audienceLabel(of: flow, agentName: agentName)
    }

    /// The flow's latest finished run in one line: "Failed · 5m ago",
    /// "Succeeded · 2h ago", or "No runs yet".
    static func lastRunLine(_ lastRun: FlowLastRun?, now: Date = Date()) -> String {
        guard let lastRun else { return String(localized: .Flows.flowRunNone) }
        return "\(runOutcomeLabel(lastRun.outcome)) · \(age(of: lastRun.atMs, now: now))"
    }

    /// basal's stored run states, in words.
    static func runOutcomeLabel(_ outcome: String) -> String {
        switch outcome {
        case "succeeded": String(localized: .Flows.flowRunSucceeded)
        case "failed": String(localized: .Flows.flowRunFailed)
        case "cancelled": String(localized: .Flows.flowRunCancelled)
        case "needs_reconcile": String(localized: .Flows.flowRunReconcile)
        case "pending": String(localized: .Flows.flowRunPending)
        default: humanized(outcome)
        }
    }

    /// How long ago `epochMs` was, shortly: "just now", "5m ago", "2h ago",
    /// "3d ago". A time ahead of the phone's clock reads as just now.
    static func age(of epochMs: Int64, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - Double(epochMs) / 1_000)
        if seconds < 60 { return String(localized: .Flows.ageJustNow) }
        if seconds < 3_600 { return String(localized: .Flows.flowAgoMinutes(minutes: Int(seconds / 60))) }
        if seconds < 86_400 { return String(localized: .Flows.flowAgoHours(hours: Int(seconds / 3_600))) }
        return String(localized: .Flows.flowAgoDays(days: String(Int(seconds / 86_400))))
    }

    /// A run's failure as one line of at most 200 UTF-8 bytes. basal already
    /// renders it so; this holds the page's layout to that even if a reply
    /// doesn't.
    static func runError(_ error: String?) -> String? {
        guard let line = error?.split(whereSeparator: \.isNewline).first else { return nil }
        var kept = ""
        var bytes = 0
        for character in line where !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            let size = character.utf8.count
            guard bytes + size <= 200 else { break }
            kept.append(character)
            bytes += size
        }
        let trimmed = kept.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the persona runs the flow by itself. A Fonso can also make its
    /// own copy of a template its persona brings, such as a reminder; that copy
    /// names the persona, too, but it's the Fonso's.
    static func isKeptByPersona(_ flow: FlowSummary) -> Bool {
        flow.persona != nil && (flow.template == nil || flow.managedBy?.kind == "persona")
    }

    /// The buttons of a flow's page, in their order. The computer's own word
    /// (`allowed_actions`) decides. A row without it comes from an older basal,
    /// which can't pause a flow for a phone. `served` holds the actions whose
    /// operation the computer's catalog has.
    static func offered(_ flow: FlowSummary, served: Set<FlowAction>) -> [FlowAction] {
        guard let allowed = flow.allowedActions else {
            return offersUninstall(flow, computerServesUninstall: served.contains(.uninstall)) ? [.uninstall] : []
        }
        // The computer refuses to resume a flow that a review holds back. That review's card is the way.
        return FlowAction.allCases.filter { allowed.contains($0) && served.contains($0) && !($0 == .resume && flow.restore != nil) }
    }

    /// Whether the page offers Uninstall for a row without `allowed_actions`.
    /// A flow scoped to one agent is offered: one whose audience is that agent, or one with no
    /// audience that an agent owns. A flow for every Alfonso, such as
    /// board-hygiene, is offered too, so the person can stop it from the
    /// phone. A workspace flow reaches many agents at once through a
    /// membership the phone can't see, so the phone leaves it to the
    /// computer. A removed flow has nothing left to uninstall, a persona
    /// flow belongs to its persona, a managed copy would be put back by the
    /// persona or module that keeps it, and a computer that doesn't serve
    /// `flow.uninstall` can't do it.
    static func offersUninstall(_ flow: FlowSummary, computerServesUninstall: Bool) -> Bool {
        guard computerServesUninstall, flow.projected != true, flow.state != FlowState.removed,
            !isKeptByPersona(flow), flow.managedBy == nil
        else { return false }
        if let audience = flow.audience {
            return audience.kind == FlowAudience.agent || audience.kind == FlowAudience.global
        }
        return flow.owner != nil
    }

    /// Flows needing the person's attention first: those needing
    /// reconciliation, then those waiting for approval, then disabled ones,
    /// then those whose last run failed. The rest follow, and removed flows
    /// go last, since there is nothing left to do about them. Within each
    /// group, by title, then by flow id so equal titles keep one order.
    static func sorted(_ flows: [FlowSummary]) -> [FlowSummary] {
        flows.sorted { left, right in
            let (leftRank, rightRank) = (attentionRank(left), attentionRank(right))
            if leftRank != rightRank { return leftRank < rightRank }
            switch left.title.localizedStandardCompare(right.title) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return left.flowId < right.flowId
            }
        }
    }

    static func attentionRank(_ flow: FlowSummary) -> Int {
        switch flow.state {
        case FlowState.needsReconcile: return 0
        case FlowState.pendingApproval: return 1
        case FlowState.disabled: return 2
        case FlowState.removed: return 5
        default: return flow.lastRun?.outcome == "failed" ? 3 : 4
        }
    }

    enum Requester: Equatable {
        case named(String)
        /// The person.
        case you
        case unnamedFonso
    }

    /// Who asked for an install, from basal's `requested_by`: an agent by its
    /// name, the person, and nobody for any other value, since the raw ids
    /// (`operator`, `local`, an agent this phone doesn't know) mean nothing to
    /// a reader.
    static func requester(_ raw: String?, agentName: (String) -> String?) -> Requester? {
        guard let raw = trimmed(raw) else { return nil }
        if let name = agentName(raw) { return .named(name) }
        if raw == "operator" { return .you }
        if raw.hasPrefix("agent_") { return .unnamedFonso }
        return nil
    }

    static func installStateLabel(_ install: FlowInstall) -> String {
        // Key access can stop an install without the person declining the flow.
        if ["keys_ended", "keys_deadline_elapsed"].contains(install.reason) { return String(localized: .Flows.flowNotInstalledState) }
        return switch install.state {
        case "approved": String(localized: .Flows.flowInstallApproved)
        case "declined": String(localized: .Flows.flowInstallDeclined)
        default: humanized(install.state)
        }
    }

    /// Who asked for the install and how it was approved, in one line:
    /// "Asked by ANTAUTH · on an approval card". When the computer didn't
    /// record how the install was approved (`unknown`), the line says nothing
    /// more than the install's state already does.
    static func installLine(_ install: FlowInstall, requestedBy: Requester?) -> String? {
        var parts: [String] = []
        switch requestedBy {
        case let .named(name)?:
            if let name = trimmed(name) { parts.append(String(localized: .Flows.flowAskedBy(name: name))) }
        case .you?: parts.append(String(localized: .Flows.flowAskedByYou))
        case .unnamedFonso?: parts.append(String(localized: .Flows.flowAskedByAFonso))
        case nil: break
        }
        if let approval = install.approval {
            switch approval.kind {
            case "card": parts.append(String(localized: .Flows.flowOnCard))
            case "policy": parts.append(trimmed(approval.rule).map { String(localized: .Flows.flowByRuleNamed(rule: $0)) } ?? String(localized: .Flows.flowByARule))
            case "unknown": break
            default: parts.append(FlowPresentation.humanized(approval.kind).lowercased())
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// A wire value in words: `engine_mismatch` reads "Engine mismatch".
    static func humanized(_ value: String) -> String {
        let words = value.replacingOccurrences(of: "_", with: " ")
        guard let first = words.first else { return String(localized: .Flows.flowWordUnknown) }
        return first.uppercased() + words.dropFirst()
    }
}
