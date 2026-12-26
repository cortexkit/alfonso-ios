import Foundation
import SubcFed

enum ConfigurationWords {
    static let notAPermission = "These choices don’t grant permission or change the tools workers can use."
    static func unavailableHere(_ computer: String) -> String { "Not available on \(computer)." }
    static let toolListUnavailable = "Couldn’t list these tools right now."
    static let changed = "What it is made of changed while you were changing it. Check your changes and save again."
    static let moving = "It is moving to another computer. Make the change after the move."
    static let runsElsewhere = "It runs on another computer now. Go back and open this page again to make the change."
    static let checking = "Checking whether it saved…"
    static let checkAgain = "Check again"
    static let leaveTitle = "Leave this page?"
    static let leave = "Leave"
    static let stay = "Stay"
    static func leaveMessage(_ computer: String, dropsChanges: Bool) -> String {
        "\(computer) hasn't confirmed the last change, so it may still arrive."
            + (dropsChanges ? " Changes that weren't sent are dropped." : "")
    }
    static let notSaved = "Not saved. Your changes are still here."
    static func tooOld(_ computer: String) -> String { "This needs a newer CortexKit on \(computer)." }
    /// For a change that was possible when it was made and isn't any more.
    static func notOffered(_ title: String) -> String { "\(title) isn't offered anymore. Take the change back, or choose something else." }
    static func busy(_ computer: String) -> String { "A service on \(computer) is starting or busy. Try again in a moment." }
    static let flowUnconfirmed = "Turning this flow on is still waiting for setup. Press Save again to check."
    static let abilityWithdrawalUnconfirmed = "Access is off. Work that was already started may still finish."
    /// A refused check covers every ability in the request, so it is said once and names none of them.
    static let checkIncomplete = "\(notSaved) \(VerificationWords.incomplete)"

    static func abilityGrantLimit(_ limit: Int) -> String { "Turn on or update at most \(limit) abilities in one save." }
    static let skillsChanged = "Skills changed. Review your choices again."
    static let skillsUnavailable = "Skills aren’t available right now."
    static let noSkills = "No skills are available."
    /// What the three choices do, each under its own name.
    static func skillsHelp(_ name: String) -> [(choice: ConfigurationWire.SkillDelivery, does: String)] {
        [(.off, "hides a skill."), (.search, "lets \(name) find it when needed."), (.pinned, "also puts a shortcut in the prompt.")]
    }

    static let sourceUnavailable = "The source is unavailable."

    /// `otherwise` is what to say when the computer names no reason, or one this build doesn't know.
    static func skillReason(_ code: String?, otherwise: String = "This choice can’t be changed now.") -> String {
        switch code {
        case "persona_required": "Required by this persona."
        case "pin_limit": "The limit of pinned skills is reached."
        case "conflicting_choices": "Older saved choices disagree. Choose again."
        case "source_unavailable": sourceUnavailable
        case "not_installed": "This skill isn’t installed."
        case "permission_required": "Permission is required."
        default: otherwise
        }
    }

    static func skillSource(_ kind: String) -> String {
        switch kind {
        case "shared": "Shared folder"
        case "project": "Project folder"
        case "package": "Package"
        case "plugin_package": "Plugin package"
        default: "Skill source"
        }
    }

    /// Where a skill's shortcut in the running prompt stands, while that isn't settled.
    static func shortcut(_ state: ConfigurationWire.Skill.PinState) -> String? {
        switch state {
        case .absent, .present: nil
        case .pending_add: "Waiting to add the shortcut to the prompt."
        case .pending_remove: "Waiting to remove the shortcut from the prompt."
        case .unknown: "Couldn’t check whether the prompt has its shortcut."
        }
    }

    static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n == 1 ? singular : plural)"
    }

    /// What each way of giving an Alfonso its tools means, for the Tools tab's explanation.
    static func deliveryMeaning(_ delivery: ConfigurationWire.Delivery, name: String) -> String {
        switch delivery {
        case .direct: sentence("\(name) sees the tools in its tool list.")
        case .pinned: "A short note tells \(name) how to call the tools from code."
        case .search: sentence("\(name) looks up the tools when it needs them.")
        }
    }

    static func plugins(_ name: String) -> String {
        "Choose which services \(name) can use."
    }

    /// Below a plugin whose permission counts on more than this computer.
    static let onAllComputers = "On all your computers"
    /// In its place while the person is turning it off.
    static let turnsOffEverywhere = "Turns off on all your computers"
    /// Above Save, because the plugin's own row may be on another tab.
    static func alsoTurnsOffElsewhere(_ count: Int) -> String {
        let plugins = count == 1 ? "a plugin" : "\(count) plugins"
        return "This also turns off \(plugins) on your other computers."
    }
    static let tooManyPlugins = "Too many at once. Untick some, save, then turn on the rest."
    /// What was signed for a plugin doesn't count on its computer any more, for example because the plugin was updated.
    static let pluginAccessChanged = "This has changed in the meantime."
    /// For a plugin that the person has read about as counting on all computers.
    static func pluginOnlyHereNow(_ title: String, computer: String) -> String {
        "\(title) would only count on \(computer) now, so it stays off. Save again if you want that."
    }
    static func pluginOnlyHereSoFar(_ title: String, computer: String) -> String { "\(title) is on, but only on \(computer) so far." }
    /// On the sheet, before the person signs for the others.
    static func pluginLeftOut(_ title: String, why: String) -> String { "\(title) isn't part of this and stays off. \(why)" }
    /// Above the lines of a sheet that comes after the rest of a Save.
    static let restIsSaved = "Everything else is saved."
    static func pluginNotAllowed(_ title: String) -> String { "\(title) stays off, because this wasn't allowed." }
    /// The person has signed, and the computer doesn't have it yet.
    static let pluginOnlyToSend = "You've already allowed this. It only has to be sent."

    /// A Turn off was dropped because a fresh plugin list shows its row differently from the one reviewed.
    static let pluginChanged = "This permission changed. Review it again."

    /// A fresh plugin list and Approvals' own row show the grant still standing after a revoke stopped waiting.
    static func pluginStillOn(_ title: String) -> String { "\(title) is still on." }

    static func abilities(_ name: String) -> String {
        "Choose what \(name) can access. To turn an ability on, verify it’s you."
    }

    static func automaticFlows(_ name: String) -> String { "CortexKit sets these up for \(name)." }
    static func onDemandFlows(_ name: String) -> String { sentence("\(name) can use the same flow more than once.") }
    /// How many copies of a flow are running for the Alfonso, beside the flow's setting.
    static func active(_ count: Int) -> String { "\(count) active" }

    /// The lock's reason for an automation that comes with an ability and is switched there.
    static func comesWith(_ item: ConfigurationWire.Flow, abilities: [ConfigurationWire.Ability]?) -> String? {
        item.fromAbility.map { id in "Comes with \(abilities?.first { $0.ability == id }?.title ?? id)" }
    }

    /// Start a sentence with a capital when the name falls back to "the Fonso".
    static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    static func counts(_ snapshot: ConfigurationWire.Snapshot) -> String {
        var counts = [count(snapshot.capabilities.count, "capability", "capabilities"), count(snapshot.flows.count, "flow", "flows")]
        if let inventory = snapshot.skillInventory, inventory.unavailableSources.isEmpty {
            counts.append(count(inventory.items.count, "skill", "skills"))
        }
        return counts.joined(separator: ", ")
    }

    static func need(_ raw: String?) -> String {
        switch raw {
        case "mandatory": "Mandatory"
        case "recommended": "Recommended"
        case "optional": "Optional"
        case nil: "Not in the persona"
        case let value?: plain(value)
        }
    }

    static func plain(_ value: String) -> String {
        ModuleNames.name(for: value)
    }

    static func pluginState(_ value: String) -> String {
        ModuleNames.knownName(for: value) ?? "Status unknown"
    }

    static func moduleState(_ state: String, module: String?, computer: String) -> String? {
        switch ConfigurationWire.ItemState(rawValue: state) {
        case .provider_missing: module.map { "Needs \(ModuleNames.name(for: $0)), which \(computer) doesn’t run." }
        case .provider_down: "\(module.map { ModuleNames.name(for: $0) } ?? "The module") isn’t running right now."
        case .refused, nil: plain(state)
        default: nil
        }
    }

    static func configurationRefusal(_ code: String?, computer: String) -> String {
        switch code {
        case "configuration_changed": changed
        case "skill_inventory_stale": skillsChanged
        case "skill_source_unavailable": "The skill source is unavailable. Nothing was saved."
        case "agent_moving": moving
        case "agent_held_elsewhere": runsElsewhere
        case "delivery_not_allowed", "invalid": "One of the ways you picked isn’t allowed for its item. Nothing was saved."
        case "item_locked", "hire_in_progress": "One of the items you changed can’t be changed. Nothing was saved."
        case "served_by_unknown": "A module you picked doesn’t serve that on \(computer). Nothing was saved."
        case "tool_name_clash": "Two tools would have the same name. Nothing was saved."
        case "operator_carrier_required": "Only you can change this, from this app or a paired phone. Nothing was saved."
        case "flow_change_pending": "This flow is already waiting for setup."
        case "flow_change_must_be_alone": "Save this flow separately from other changes."
        case "flow_not_installed": "Install this flow in the Catalog first."
        case "flow_unavailable": "This flow isn’t available right now."
        case "flow_change_refused": "Automations refused to turn on this flow."
        default: "\(computer) refused the change. Nothing was saved."
        }
    }

    static func pluginRefusal(_ error: Error, title: String, on: Bool, computer: String) -> String {
        let stays = on ? "off" : "on"
        if error.storeBusyRetryDelay != nil { return busy(computer) }
        switch error.managementCode {
        case "operator_confirmation_declined": return "\(title) stays \(stays). \(VerificationWords.incomplete)"
        case "operator_confirmation_unavailable" where reason(error) == "route_closed":
            // A Turn off leaves the draft as it is sent, so Save alone wouldn't try again.
            return "\(title) stays \(stays). \(VerificationWords.incomplete)" + (on ? " Save again to try once more." : "")
        case "operator_confirmation_unavailable":
            return "\(title) stays \(stays). \(VerificationWords.incomplete)"
        case "plugin_not_installed": return "\(title) isn’t installed on \(computer) any more, so it stays \(stays)."
        case "plugin_install_changed":
            return "\(title) changed while you confirmed, so it stays \(stays). Save again to confirm it as it is now."
        case "unknown_agent": return "Service Connections doesn’t know this Fonso yet, so \(title) stays \(stays)."
        case "fleet_unavailable":
            return "Service Connections couldn’t read your Fonsos just now, so \(title) stays \(stays). Save again to try once more."
        case "store_failure": return "Service Connections couldn’t save the change, so \(title) stays \(stays)."
        case "operator_authority_required", "plugin_access_service_required", "not_exposed":
            return "\(computer) didn’t let this app switch plugins, so \(title) stays \(stays)."
        default: return "Service Connections refused, so \(title) stays \(stays)."
        }
    }

    static func abilityRefusal(_ error: Error, title: String, computer: String?, on: Bool, noun: String?,
                               currentAbility: ConfigurationWire.Ability?) -> String {
        let here = computer ?? HiringWords.unnamedComputer
        let stays = on ? "off" : "on"
        let start = "\(title) stays \(stays):"
        let module = "Browser and Computer Use"
        if error.storeBusyRetryDelay != nil { return busy(here) }
        if let reader = readerRefusal(error, title: title, computer: here,
                                      currentAbility: currentAbility) { return reader }
        switch (error.managementCode, reason(error)) {
        case ("operator_confirmation_declined", _): return "\(title) stays \(stays). \(VerificationWords.incomplete)"
        case ("operator_confirmation_unavailable", _): return "\(title) stays \(stays). \(VerificationWords.incomplete) Try again."
        case ("ability_changed", _): return "\(title)’s choices changed on \(here). The page shows the new list; choose again."
        case ("ability_store_unavailable", "setup_needed"):
            return "\(title) needs access on \(here) first. Allow it there, then try again."
        case ("ability_store_unavailable", _): return "\(start) what it reads isn’t on \(here)."
        case ("ability_setup_declined", _): return "\(title) access was declined on \(here)."
        case ("ability_nothing_to_pick", _):
            return noun.map { "\(start) \(here) has no \($0) to choose from." } ?? "\(start) \(here) has nothing to choose from."
        case ("ability_not_installed", _), ("ability_unknown", _):
            return "\(title) isn’t installed on \(here) any more, so it stays \(stays)."
        case ("ability_grants_unavailable", _): return "\(start) \(module) couldn’t save the change. Try again."
        case ("operator_authority_required", _), ("not_exposed", _):
            return "\(start) \(here) didn’t let this app change abilities."
        case ("invalid_request", "not_offered"), ("invalid_request", "too_many_picks"), ("invalid_request", "no_picks"):
            return "\(start) what you chose isn’t on offer any more. Choose again."
        case ("invalid_request", _): return "\(start) \(module) didn’t take the request."
        case ("cancelled", _): return "\(start) the request was cancelled. Try again."
        case ("unknown_method", _): return "\(start) \(module) on \(here) can’t change abilities yet."
        default: return "\(start) \(module) refused."
        }
    }

    private static func readerRefusal(_ error: Error, title: String, computer: String,
                                      currentAbility: ConfigurationWire.Ability?) -> String? {
        guard error.managementCode == "ability_store_unavailable", case let .object(detail) = error.managementDetail,
              case let .string(reason) = detail["reason"] else { return nil }
        let reader: (id: String, name: String)?
        switch detail["token"] {
        case .string("cap/calendar.read@1"): reader = ("@cortexkit/ability-calendar", "Calendar")
        case .string("cap/contacts.read@1"): reader = ("@cortexkit/ability-contacts", "Contacts")
        case .string("cap/reminders.read@1"): reader = ("@cortexkit/ability-reminders", "Reminders")
        case .string("cap/mail.read@1"): reader = ("@cortexkit/ability-mail", "Mail")
        case .string("cap/messages.read@1"): reader = ("@cortexkit/ability-messages", "Messages")
        default: reader = nil
        }
        let matching = reader.flatMap { reader in
            currentAbility?.ability.utf8.elementsEqual(reader.id.utf8) == true ? currentAbility : nil
        }
        let feature = matching?.title ?? reader?.name ?? title
        let message: String
        switch reason {
        case "helper_unverified":
            message = "Alfonso couldn’t verify the \(feature) reader on \(computer). Update Browser and Computer Use there."
        case "helper_revision_mismatch":
            message = "The \(feature) reader and Browser and Computer Use are different versions on \(computer). Update Browser and Computer Use there."
        default: return nil
        }
        // The refusal doesn't say whether access was already on before the request.
        guard let matching, let state = ConfigurationWire.AccessState(rawValue: matching.state) else { return message }
        return "\(feature) stays \(state == .granted ? "on" : "off"). \(message)"
    }

    private static func reason(_ error: Error) -> String? {
        guard case let .object(detail) = error.managementDetail, case let .string(value) = detail["reason"] else { return nil }
        return value
    }
}
